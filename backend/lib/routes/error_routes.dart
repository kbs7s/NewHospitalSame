import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/error_log.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// The error log (1.17.0, utils/error_log.dart).
///
///   POST /api/errors/report        (anyone signed in) an app crash:
///                                  { message, stack?, screen?, appVersion?, platform? } → { ref }
///   GET  /api/errors?status=open|fixed|all&source=server|app&q=   (Admin, paged, newest first)
///   GET  /api/errors/summary       (Admin) { open, today }
///   GET  /api/errors/:id           (Admin) with the stack trace
///   POST /api/errors/:id/resolve   (Admin) { note? }  — marked fixed
///   POST /api/errors/:id/reopen    (Admin)
///   POST /api/errors/clear-fixed   (Admin) deletes the entries marked fixed
Router errorRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? adminOnly(Request r) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (u.role != 'Admin') return forbidden();
    return null;
  }

  router.post('/report', (Request request) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    final body = jsonDecode(await request.readAsString()) as Map;
    final message = '${body['message'] ?? ''}'.trim();
    if (message.isEmpty) return badRequest('message is required', code: 'invalid_input');
    // One device stuck in a crash loop can't fill the log: at most 60
    // new reports an hour per account (repeats only add to a count).
    final recent = db.select(
        "SELECT COUNT(*) AS n FROM error_log WHERE source = 'app' AND username = ? AND first_at >= datetime('now', '-1 hour');",
        [user.username]).first['n'] as int;
    if (recent >= 60) return Response.ok(jsonEncode({'ref': null}), headers: _json);
    final ref = ErrorLog.record(
      source: 'app',
      path: (body['screen'] as String?)?.trim(),
      message: message,
      stack: body['stack'] as String?,
      detail: body['detail'] as String?,
      username: user.username,
      role: user.role,
      appVersion: body['appVersion'] as String?,
      platform: body['platform'] as String?,
    );
    return Response.ok(jsonEncode({'ref': ref}), headers: _json);
  });

  router.get('/summary', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    int count(String where) => db.select('SELECT COUNT(*) AS n FROM error_log WHERE $where;').first['n'] as int;
    return Response.ok(
        jsonEncode({
          'open': count('resolved = 0'),
          'today': count("resolved = 0 AND last_at >= datetime('now', '-1 day')"),
        }),
        headers: _json);
  });

  router.get('/', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    switch (q['status'] ?? 'open') {
      case 'open':
        where.add('resolved = 0');
      case 'fixed':
        where.add('resolved = 1');
    }
    if (q['source'] == 'server' || q['source'] == 'app') {
      where.add('source = ?');
      args.add(q['source']);
    }
    final text = (q['q'] ?? '').trim();
    if (text.isNotEmpty) {
      final id = int.tryParse(text.toUpperCase().replaceFirst('E-', ''));
      where.add('(message LIKE ? OR path LIKE ? OR username LIKE ? OR id = ?)');
      args.addAll(['%$text%', '%$text%', '%$text%', id ?? -1]);
    }
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final page = Paging.of(request, defaultLimit: 100);
    final total = db.select('SELECT COUNT(*) AS n FROM error_log $filter;', args).first['n'] as int;
    final rows = db.select('SELECT * FROM error_log $filter ORDER BY last_at DESC, id DESC ${page.sql};', [...args, ...page.args]);
    return page.respond([for (final r in rows) ErrorLog.json(r)], total);
  });

  Row? find(String id) {
    final rows = db.select('SELECT * FROM error_log WHERE id = ?;', [int.tryParse(id)]);
    return rows.isEmpty ? null : rows.first;
  }

  Response one(Row r) => Response.ok(jsonEncode(ErrorLog.json(r, full: true)), headers: _json);

  router.get('/<id>', (Request request, String id) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final r = find(id);
    if (r == null) return notFound('Error not found', code: 'error_entry_not_found');
    return one(r);
  });

  router.post('/<id>/resolve', (Request request, String id) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final r = find(id);
    if (r == null) return notFound('Error not found', code: 'error_entry_not_found');
    final raw = await request.readAsString();
    final note = raw.trim().isEmpty ? null : ((jsonDecode(raw) as Map)['note'] as String?)?.trim();
    db.execute("UPDATE error_log SET resolved = 1, resolved_by = ?, resolved_at = datetime('now'), note = ? WHERE id = ?;",
        [userOf(request)!.username, note == null || note.isEmpty ? null : note, r['id']]);
    return one(find(id)!);
  });

  router.post('/<id>/reopen', (Request request, String id) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final r = find(id);
    if (r == null) return notFound('Error not found', code: 'error_entry_not_found');
    db.execute('UPDATE error_log SET resolved = 0, resolved_by = NULL, resolved_at = NULL WHERE id = ?;', [r['id']]);
    return one(find(id)!);
  });

  router.post('/clear-fixed', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    db.execute('DELETE FROM error_log WHERE resolved = 1;');
    return Response.ok(jsonEncode({'deleted': db.updatedRows}), headers: _json);
  });

  return router;
}
