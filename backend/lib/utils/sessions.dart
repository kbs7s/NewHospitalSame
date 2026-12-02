import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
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
/// 1.30.0 hardening:
///  - only a SHA-256 of each token is stored (`hashed = 1`), so the
///    database file or a backup no longer lets anyone sign in; tokens
///    from older versions are converted at startup without signing
///    anyone out;
///  - an absolute lifetime ([absoluteLifetime], default 72 h) on top of
///    the idle timeout;
///  - the device's address and browser are kept so a user (or Admin)
///    can see and sign out each device;
///  - per session: when the password was last re-entered (step-up) and
///    an active break-glass grant.
class SessionStore {
  final Database db;
  Duration idleTimeout;
  Duration absoluteLifetime;
  final _uuid = const Uuid();

  String get _cutoff => '-${idleTimeout.inSeconds} seconds';
  String get _absCutoff => '-${absoluteLifetime.inSeconds} seconds';

  SessionStore(this.db,
      {this.idleTimeout = const Duration(hours: 12), this.absoluteLifetime = const Duration(hours: 72)}) {
    _ensureTable();
    purgeExpired();
  }

  static String hashToken(String token) => sha256.convert(utf8.encode(token)).toString();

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
    for (final c in [
      ('last_ping', 'TEXT'), ('preview_role', 'TEXT'),
      // 1.30.0
      ('hashed', 'INTEGER NOT NULL DEFAULT 0'), ('ip', 'TEXT'), ('user_agent', 'TEXT'),
      ('step_up_at', 'TEXT'), ('break_glass_until', 'TEXT'), ('break_glass_reason', 'TEXT'),
    ]) {
      if (!cols.contains(c.$1)) db.execute('ALTER TABLE sessions ADD COLUMN ${c.$1} ${c.$2};');
    }
    // Tokens kept in plain text by older versions: store their hash
    // instead (the devices keep working, they send the same token).
    final plain = db.select('SELECT token FROM sessions WHERE hashed = 0;');
    if (plain.isNotEmpty) {
      db.execute('BEGIN;');
      try {
        for (final r in plain) {
          db.execute('UPDATE sessions SET token = ?, hashed = 1 WHERE token = ?;', [hashToken(r['token'] as String), r['token']]);
        }
        db.execute('COMMIT;');
      } catch (_) {
        db.execute('ROLLBACK;');
        rethrow;
      }
    }
  }

  /// Sessions whose token is still stored in plain text (0 after 1.30.0).
  int get plainTokenCount => db.select('SELECT COUNT(*) AS n FROM sessions WHERE hashed = 0;').first['n'] as int;

  String createSession(AppUser user, {String? previewRole, String? ip, String? userAgent}) {
    final token = _uuid.v4();
    db.execute(
        'INSERT INTO sessions (token, user_id, preview_role, last_ping, hashed, ip, user_agent) '
        "VALUES (?, ?, ?, datetime('now'), 1, ?, ?);",
        [hashToken(token), user.id, previewRole, ip, userAgent == null || userAgent.length <= 300 ? userAgent : userAgent.substring(0, 300)]);
    return token;
  }

  /// The user for [token], or null if it is unknown or idle too long.
  /// [touch] = false checks the token without counting as activity.
  AppUser? userFor(String token, {bool touch = true}) => lookup(token, touch: touch)?.user;

  /// The session for [token] with its user, or null.
  SessionInfo? lookup(String token, {bool touch = true}) {
    final key = hashToken(token);
    final rows = db.select('''
      SELECT s.rowid AS sid, u.id, u.username, u.role, u.must_change_password, s.preview_role,
        s.step_up_at, s.break_glass_until, s.break_glass_reason, s.created_at,
        s.last_seen < datetime('now', '-30 seconds') AS seen_old,
        COALESCE(s.last_ping, '') < datetime('now', '-30 seconds') AS ping_old
      FROM sessions s
      JOIN users u ON u.id = s.user_id
      WHERE s.token = ? AND s.last_seen >= datetime('now', ?) AND s.created_at >= datetime('now', ?)
        AND COALESCE(u.disabled, 0) = 0;
    ''', [key, _cutoff, _absCutoff]);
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
          [key]);
    }
    final r = rows.first;
    final preview = r['preview_role'] as String?;
    // A preview session is an Admin seeing another role's screens.
    final user = preview != null && r['role'] == 'Admin'
        ? AppUser(id: r['id'] as int, username: r['username'] as String, role: preview, preview: true)
        : AppUser.fromRow(r);
    return SessionInfo(
      id: r['sid'] as int,
      user: user,
      stepUpAt: _utc(r['step_up_at']),
      breakGlassUntil: _utc(r['break_glass_until']),
      breakGlassReason: r['break_glass_reason'] as String?,
    );
  }

  static DateTime? _utc(Object? v) => v == null ? null : DateTime.tryParse('${v}Z');

  void revoke(String token) => db.execute('DELETE FROM sessions WHERE token = ?;', [hashToken(token)]);

  /// Logs a user out everywhere (used when their password is reset by
  /// Admin or their account is deleted).
  void revokeAllFor(int userId, {String? exceptToken}) => db.execute(
        'DELETE FROM sessions WHERE user_id = ? AND token != ?;',
        [userId, exceptToken == null ? '' : hashToken(exceptToken)],
      );

  /// Signs out one device by its session number. [userId] limits it to
  /// that user's own sessions. Returns whether one was removed.
  bool revokeById(int sessionId, {int? userId}) {
    db.execute('DELETE FROM sessions WHERE rowid = ?${userId == null ? '' : ' AND user_id = ?'};',
        [sessionId, if (userId != null) userId]);
    return db.updatedRows > 0;
  }

  /// Signs out everyone except [exceptToken] (emergency lockdown).
  int revokeEveryone({String? exceptToken}) {
    db.execute('DELETE FROM sessions WHERE token != ?;', [exceptToken == null ? '' : hashToken(exceptToken)]);
    return db.updatedRows;
  }

  /// Active sessions (devices), newest first; [userId] = one user's.
  List<Map<String, Object?>> list({int? userId, String? currentToken}) {
    final cur = currentToken == null ? null : hashToken(currentToken);
    return [
      for (final r in db.select('''
        SELECT s.rowid AS sid, s.token, u.username, u.role, s.preview_role, s.ip, s.user_agent, s.created_at,
          COALESCE(s.last_ping, s.last_seen) AS last_seen, s.break_glass_until
        FROM sessions s JOIN users u ON u.id = s.user_id
        WHERE s.last_seen >= datetime('now', ?) AND s.created_at >= datetime('now', ?) ${userId == null ? '' : 'AND s.user_id = ?'}
        ORDER BY COALESCE(s.last_ping, s.last_seen) DESC;
      ''', [_cutoff, _absCutoff, if (userId != null) userId]))
        {
          'id': r['sid'], 'username': r['username'], 'role': r['role'], 'preview': r['preview_role'] != null,
          'ip': r['ip'], 'userAgent': r['user_agent'], 'createdAt': r['created_at'], 'lastSeen': r['last_seen'],
          'breakGlassUntil': r['break_glass_until'],
          'current': r['token'] == cur,
        }
    ];
  }

  void markStepUp(String token) =>
      db.execute("UPDATE sessions SET step_up_at = datetime('now') WHERE token = ?;", [hashToken(token)]);

  void setBreakGlass(String token, Duration? length, String? reason) => db.execute(
      'UPDATE sessions SET break_glass_until = ${length == null ? 'NULL' : "datetime('now', ?)"}, break_glass_reason = ? WHERE token = ?;',
      [if (length != null) '+${length.inSeconds} seconds', reason, hashToken(token)]);

  void purgeExpired() => db.execute(
      "DELETE FROM sessions WHERE last_seen < datetime('now', ?) OR created_at < datetime('now', ?);", [_cutoff, _absCutoff]);
}

/// One signed-in device, as found by [SessionStore.lookup].
class SessionInfo {
  final int id;
  final AppUser user;
  final DateTime? stepUpAt;
  final DateTime? breakGlassUntil;
  final String? breakGlassReason;
  SessionInfo({required this.id, required this.user, this.stepUpAt, this.breakGlassUntil, this.breakGlassReason});

  bool get breakGlassActive => breakGlassUntil != null && breakGlassUntil!.isAfter(DateTime.now().toUtc());
}

/// The device's address as the server sees it (no proxy on a LAN).
String? clientIp(Request request) {
  final info = request.context['shelf.io.connection_info'];
  if (info is HttpConnectionInfo) return info.remoteAddress.address;
  return null;
}

/// 1.30.0: every role reaches its own security screens (2FA, devices,
/// step-up, break-glass); the Admin-only ones check the role themselves.
bool ownSecurityPath(String path) => path.startsWith('api/security/') || path.startsWith('api/push/');

/// 1.30.0: break-glass — a clinical user who gave a written reason may
/// read patient records for 30 minutes even where their role's screens
/// stop at their own department. Reading only; every record opened is
/// written to the security log (see Security.auditTrail).
bool breakGlassRead(Request request) {
  final s = request.context['session'] as SessionInfo?;
  return s != null &&
      s.breakGlassActive &&
      request.method == 'GET' &&
      (request.url.path == 'api/patients' || request.url.path.startsWith('api/patients/'));
}

/// Shelf middleware: reads `Authorization: Bearer <token>`, looks up
/// the user, and stashes it on the request context as 'user' (and the
/// session as 'session').
/// Routes that require a logged-in user should read
/// `request.context['user']` and return 401 if it's null.
Middleware authMiddleware(SessionStore sessions) {
  return (Handler innerHandler) {
    return (Request request) {
      final token = bearerToken(request);
      final background = request.headers['x-background-refresh'] == '1';
      final session = token == null ? null : sessions.lookup(token, touch: !background);
      final updatedRequest = request.change(context: {'user': session?.user, 'session': session});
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
          !ownSecurityPath(path) &&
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
          !ownSecurityPath(request.url.path) &&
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
          !ownSecurityPath(path) &&
          !breakGlassRead(request) &&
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
          !ownSecurityPath(path) &&
          !breakGlassRead(request) &&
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
