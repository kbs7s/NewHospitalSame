import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';
import '../models/user.dart';
import 'server_log.dart';
import 'error_log.dart';

/// Session store backed by the `sessions` table: token -> user id.
///
/// Sessions live in the database (not in memory), so:
///  - restarting the server no longer logs every device out;
///  - the user is re-read from `users` on every request, so a role
///    change takes effect immediately and a deleted account's token
///    stops working straight away.
///
/// Tokens expire after [idleTimeout] (12 hours) without use, so a
/// device left signed in overnight has to sign in again. Background
/// auto-refresh requests (header `X-Background-Refresh: 1`) are still
/// answered but don't count as activity, so a screen left open on a
/// board doesn't keep the session alive forever.
///
/// This is intentionally lightweight because the server only runs on
/// the hospital's own trusted local network. If it is ever exposed to
/// the public internet, add HTTPS and a stronger token scheme.
class SessionStore {
  final Database db;
  final Duration idleTimeout;
  final _uuid = const Uuid();

  String get _cutoff => '-${idleTimeout.inSeconds} seconds';

  SessionStore(this.db, {this.idleTimeout = const Duration(hours: 12)}) {
    _ensureTable();
    purgeExpired();
  }

  /// Signs everyone out — used after a database restore, which brings
  /// back whatever sessions existed when that backup was taken (and an
  /// old enough backup has no sessions table at all).
  void resetAll() {
    _ensureTable();
    db.execute('DELETE FROM sessions;');
  }

  void _ensureTable() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS sessions (
        token TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        last_seen TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    // 1.12.0: last_ping = any request (the Admin dashboard's "online
    // now"); preview_role = an Admin viewing the app as that role, read
    // only.
    final cols = {for (final c in db.select('PRAGMA table_info(sessions);')) c['name']};
    if (!cols.contains('last_ping')) db.execute('ALTER TABLE sessions ADD COLUMN last_ping TEXT;');
    if (!cols.contains('preview_role')) db.execute('ALTER TABLE sessions ADD COLUMN preview_role TEXT;');
  }

  String createSession(AppUser user, {String? previewRole}) {
    final token = _uuid.v4();
    db.execute('INSERT INTO sessions (token, user_id, preview_role, last_ping) VALUES (?, ?, ?, datetime(\'now\'));',
        [token, user.id, previewRole]);
    return token;
  }

  /// The user for [token], or null if it is unknown or idle too long.
  /// [touch] = false checks the token without counting as activity.
  AppUser? userFor(String token, {bool touch = true}) {
    final rows = db.select('''
      SELECT u.id, u.username, u.role, u.must_change_password, s.preview_role,
        s.last_seen < datetime('now', '-30 seconds') AS seen_old,
        COALESCE(s.last_ping, '') < datetime('now', '-30 seconds') AS ping_old
      FROM sessions s
      JOIN users u ON u.id = s.user_id
      WHERE s.token = ? AND s.last_seen >= datetime('now', ?) AND COALESCE(u.disabled, 0) = 0;
    ''', [token, _cutoff]);
    if (rows.isEmpty) return null;
    // 1.24.1: written at most every 30 seconds per device. Every request
    // used to save here, and with 40 phones and PCs refreshing, those
    // saves alone made each refresh wait up to a second. "Online"
    // (5 minutes) and the 12-hour sign-out don't need it finer.
    final seenOld = rows.first['seen_old'] == 1, pingOld = rows.first['ping_old'] == 1;
    if (touch ? (seenOld || pingOld) : pingOld) {
      db.execute(
          touch
              ? "UPDATE sessions SET last_seen = datetime('now'), last_ping = datetime('now') WHERE token = ?;"
              : "UPDATE sessions SET last_ping = datetime('now') WHERE token = ?;",
          [token]);
    }
    final r = rows.first;
    final preview = r['preview_role'] as String?;
    // A preview session is an Admin seeing another role's screens.
    if (preview != null && r['role'] == 'Admin') {
      return AppUser(id: r['id'] as int, username: r['username'] as String, role: preview, preview: true);
    }
    return AppUser.fromRow(r);
  }

  void revoke(String token) => db.execute('DELETE FROM sessions WHERE token = ?;', [token]);

  /// Logs a user out everywhere (used when their password is reset by
  /// Admin or their account is deleted).
  void revokeAllFor(int userId, {String? exceptToken}) => db.execute(
        'DELETE FROM sessions WHERE user_id = ? AND token != ?;',
        [userId, exceptToken ?? ''],
      );

  void purgeExpired() => db.execute(
      "DELETE FROM sessions WHERE last_seen < datetime('now', ?);", [_cutoff]);
}

/// Shelf middleware: reads `Authorization: Bearer <token>`, looks up
/// the user, and stashes it on the request context as 'user'.
/// Routes that require a logged-in user should read
/// `request.context['user']` and return 401 if it's null.
Middleware authMiddleware(SessionStore sessions) {
  return (Handler innerHandler) {
    return (Request request) {
      final token = bearerToken(request);
      final background = request.headers['x-background-refresh'] == '1';
      final user = token == null ? null : sessions.userFor(token, touch: !background);
      final updatedRequest = request.change(context: {'user': user});
      return innerHandler(updatedRequest);
    };
  };
}

/// While a user must change their password (default admin, or after an
/// Admin reset), only these endpoints work; everything else gets 403
/// with code `password_change_required` so the app can route them to
/// the Change password screen.
const _allowedDuringPasswordChange = {
  'api/errors/report',
  'api/me',
  'api/logout',
  'api/users/me/password',
  'api/settings/branding',
  'api/health',
};

Middleware passwordChangeGate() {
  return (Handler innerHandler) {
    return (Request request) {
      final user = request.context['user'] as AppUser?;
      if (user != null &&
          user.mustChangePassword &&
          !_allowedDuringPasswordChange.contains(request.url.path)) {
        return apiError(403, 'password_change_required',
            'You must change your password before continuing');
      }
      return innerHandler(request);
    };
  };
}

/// The Writer role (hospital correspondence) reaches only its own
/// screens: letters, a short patient lookup, and its own account. Every
/// other route — full patient records, billing, clinical data — answers
/// 403, including any route added later.
const _writerPaths = {
  // 1.17.0: every role reports the app's crashes.
  'api/errors/report',
  'api/me',
  'api/logout',
  'api/users/me/password',
  'api/settings/branding',
  'api/health',
  'api/patients/lookup',
  // The signature block, slogan and footer image printed on letters.
  'api/settings/letters',
  // Letters are printed and archived like everything else.
  'api/print/jobs',
  'api/print/settings',
  // Their own role's access switches (1.12.0) and home numbers (1.13.0).
  'api/access',
  'api/home-stats',
  // Their department's home (1.14.0).
  'api/dept/letters',
};

Middleware writerGate() {
  return (Handler innerHandler) {
    return (Request request) {
      final user = request.context['user'] as AppUser?;
      final path = request.url.path;
      if (user != null &&
          user.role == 'Writer' &&
          !_writerPaths.contains(path) &&
          path != 'api/letters' &&
          !path.startsWith('api/letters/') &&
          // 1.25.0: the hospital's licenses register.
          path != 'api/licenses' &&
          !path.startsWith('api/licenses/') &&
          // Their own notifications (1.10.0); not Admin's switches.
          !(path == 'api/notifications' ||
              (path.startsWith('api/notifications/') && path != 'api/notifications/settings'))) {
        return forbidden();
      }
      return innerHandler(request);
    };
  };
}

/// The Display role (1.16.0, a TV showing the patients in hospital)
/// reaches its board and its own sign-in only. Everything else — patient
/// records, money, any route added later — answers 403.
const _displayPaths = {
  'api/errors/report',
  'api/me',
  'api/logout',
  'api/users/me/password',
  'api/settings/branding',
  'api/health',
  'api/display/board',
  'api/display/settings',
};

Middleware displayGate() {
  return (Handler innerHandler) {
    return (Request request) {
      final user = request.context['user'] as AppUser?;
      if (user != null &&
          user.role == 'Display' &&
          (!_displayPaths.contains(request.url.path) ||
              (request.url.path == 'api/display/settings' && request.method != 'GET'))) {
        return forbidden();
      }
      return innerHandler(request);
    };
  };
}

/// The operating room (1.17.0) works in its own department only: the
/// patients it takes into surgery come from api/theatre/patients (name,
/// doctor, room), never the full patient records, money or anything
/// else, including any route added later.
const _theatrePaths = {
  'api/errors/report',
  'api/me',
  'api/logout',
  'api/users/me/password',
  'api/settings/branding',
  'api/health',
  'api/access',
  'api/home-stats',
  'api/print/jobs',
  'api/print/settings',
};

Middleware theatreGate() {
  return (Handler innerHandler) {
    return (Request request) {
      final user = request.context['user'] as AppUser?;
      final path = request.url.path;
      if (user != null &&
          user.role == 'Theatre' &&
          !_theatrePaths.contains(path) &&
          path != 'api/theatre' &&
          !path.startsWith('api/theatre/') &&
          !(path == 'api/notifications' ||
              (path.startsWith('api/notifications/') && path != 'api/notifications/settings'))) {
        return forbidden();
      }
      return innerHandler(request);
    };
  };
}

/// The pharmacy (1.18.0) works in its own department only, as the
/// operating room does: its patients come from api/pharmacy/lookup.
Middleware pharmacyGate() {
  return (Handler innerHandler) {
    return (Request request) {
      final user = request.context['user'] as AppUser?;
      final path = request.url.path;
      if (user != null &&
          user.role == 'Pharmacist' &&
          !_theatrePaths.contains(path) &&
          path != 'api/pharmacy' &&
          !path.startsWith('api/pharmacy/') &&
          !(path == 'api/notifications' ||
              (path.startsWith('api/notifications/') && path != 'api/notifications/settings'))) {
        return forbidden();
      }
      return innerHandler(request);
    };
  };
}

String? bearerToken(Request request) {
  final header = request.headers['authorization'];
  if (header != null && header.startsWith('Bearer ')) {
    return header.substring('Bearer '.length);
  }
  return null;
}

/// Turns bad input into a clean JSON error instead of an HTML 500 page:
/// malformed JSON or a missing/wrong-typed field -> 400, a database
/// constraint violation -> 409, anything else -> 500 (logged).
///
/// 1.17.0: a wrong-typed field (which can also be a mistake in the
/// server's own code), a database refusal and every unexpected error are
/// saved in the error log (utils/error_log.dart) with where it happened,
/// who was signed in and the stack trace; the answer carries its
/// reference (`params.ref`, e.g. E-123) for the user to quote.
Middleware errorMiddleware() {
  return (Handler innerHandler) {
    return (Request request) async {
      try {
        return await innerHandler(request);
      } on _WithUser catch (t) {
        return _errorResponse(request, t.error, t.stack, t.user);
      } catch (e, st) {
        return _errorResponse(request, e, st, null);
      }
    };
  };
}

/// Sits after sign-in: tags an error with who was signed in, for the log.
Middleware errorUserTag() {
  return (Handler innerHandler) {
    return (Request request) async {
      try {
        return await innerHandler(request);
      } catch (e, st) {
        throw _WithUser(e, st, request.context['user'] as AppUser?);
      }
    };
  };
}

class _WithUser implements Exception {
  final Object error;
  final StackTrace stack;
  final AppUser? user;
  _WithUser(this.error, this.stack, this.user);
}

Response _errorResponse(Request request, Object e, StackTrace st, AppUser? user) {
  // Path only: the query string can hold patient search text.
  final where = '${request.method} /${request.url.path}';
  String? record(int status, String message) => ErrorLog.record(
        source: 'server',
        method: request.method,
        path: '/${request.url.path}',
        status: status,
        message: message,
        detail: e,
        stack: st,
        username: user?.username,
        role: user?.role,
        appVersion: request.headers['x-app-version'],
        platform: request.headers['x-app-platform'],
      );
  Map<String, Object?>? refOf(String? ref) => ref == null ? null : {'ref': ref};
  if (e is FormatException) {
    return badRequest('Invalid request body: ${e.message}', code: 'invalid_body');
  }
  if (e is TypeError) {
    final ref = record(400, 'Missing or wrong-typed value: $e');
    ServerLog.warn('$where: missing or wrong-typed value ($e) [${ref ?? '-'}]');
    return badRequest('Missing or invalid field in request body', code: 'invalid_body', params: refOf(ref));
  }
  if (e is SqliteException) {
    final ref = record(409, 'Database refused the change: ${e.message}');
    ServerLog.warn('$where: database refused the change: ${e.message} [${ref ?? '-'}]');
    return apiError(409, 'db_constraint', 'Database constraint failed: ${e.message}', refOf(ref));
  }
  final ref = record(500, '$e'.split('\n').first);
  ServerLog.logOnly('$where failed [${ref ?? '-'}]', e, st);
  return apiError(500, 'internal_error', 'Internal server error', refOf(ref));
}

/// Every error the API returns has the same shape:
///   { "error": "English text", "code": "machine_code", "params": {...} }
/// The app shows its own English/Arabic text for [code] (filling in
/// [params]); `error` stays for older app versions and for logs.
/// Codes are listed in app/lib/l10n/server_errors.dart.
Response apiError(int status, String code, String message, [Map<String, Object?>? params]) =>
    Response(status,
        body: jsonEncode({'error': message, 'code': code, if (params != null) 'params': params}),
        headers: _json);

Response unauthorized() => apiError(401, 'unauthorized', 'Unauthorized');

Response forbidden() => apiError(403, 'forbidden', 'Forbidden - your role cannot do this');

Response badRequest(String message, {String code = 'invalid_input', Map<String, Object?>? params}) =>
    apiError(400, code, message, params);

Response notFound(String message, {String code = 'not_found'}) => apiError(404, code, message);

const _json = {'content-type': 'application/json'};
