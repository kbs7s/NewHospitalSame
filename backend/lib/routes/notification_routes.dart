import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/notify.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// The signed-in user's notifications (1.10.0) and Admin's switches.
///
///   GET  `/api/notifications?after=<id>&limit=`  mine, newest first, plus the unread count
///   POST `/api/notifications/<id>/read`
///   POST /api/notifications/read-all
///   GET  /api/notifications/settings            (Admin) every type, its roles, on or off
///   PUT  /api/notifications/settings            (Admin) `{ "<type>": true|false, ... }`
Router notificationRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;

  Map<String, dynamic> json(Row r) => {
        'id': r['id'],
        'type': r['type'],
        'pid': r['pid'],
        'ref': r['ref'],
        'params': r['params'] == null ? const {} : jsonDecode(r['params'] as String),
        'actor': r['actor'],
        'createdAt': r['created_at'],
        'read': r['read_at'] != null,
      };

  router.get('/', (Request request) {
    final user = userOf(request);
    if (user == null) return unauthorized();
    // Reminders that come from time passing are made as the app asks.
    // Not while an Admin previews a role: reminders are that role's work.
    if (!user.preview) makeReminders(db, user.username, user.role);
    final q = request.url.queryParameters;
    final after = int.tryParse(q['after'] ?? '') ?? 0;
    final limit = (int.tryParse(q['limit'] ?? '') ?? 50).clamp(1, 200);
    final rows = db.select('SELECT * FROM notifications WHERE username = ? AND id > ? ORDER BY id DESC LIMIT ?;',
        [user.username, after, limit]);
    final unread = db.select('SELECT COUNT(*) AS n FROM notifications WHERE username = ? AND read_at IS NULL;',
        [user.username]).first['n'];
    return Response.ok(jsonEncode({'items': [for (final r in rows) json(r)], 'unread': unread}), headers: _json);
  });

  router.post('/read-all', (Request request) {
    final user = userOf(request);
    if (user == null) return unauthorized();
    db.execute("UPDATE notifications SET read_at = datetime('now') WHERE username = ? AND read_at IS NULL;",
        [user.username]);
    return Response.ok(jsonEncode({'unread': 0}), headers: _json);
  });

  router.post('/<id>/read', (Request request, String id) {
    final user = userOf(request);
    if (user == null) return unauthorized();
    db.execute("UPDATE notifications SET read_at = COALESCE(read_at, datetime('now')) WHERE id = ? AND username = ?;",
        [int.tryParse(id), user.username]);
    final unread = db.select('SELECT COUNT(*) AS n FROM notifications WHERE username = ? AND read_at IS NULL;',
        [user.username]).first['n'];
    return Response.ok(jsonEncode({'unread': unread}), headers: _json);
  });

  Map<String, dynamic> settings() => {
        'types': [
          for (final t in notifyTypes) {'type': t.type, 'roles': t.roles, 'enabled': notifyEnabled(db, t.type)}
        ],
      };

  router.get('/settings', (Request request) {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final body = jsonDecode(await request.readAsString()) as Map;
    for (final MapEntry(:key, :value) in body.entries) {
      if (notifyType('$key') == null || value is! bool) {
        return badRequest('Unknown notification type or value: $key', code: 'invalid_input');
      }
    }
    for (final MapEntry(:key, :value) in body.entries) {
      setNotifyEnabled(db, '$key', value as bool);
    }
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  return router;
}
