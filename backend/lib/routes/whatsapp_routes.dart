import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

Map<String, dynamic> _recipientJson(Map<String, dynamic> row) => {
      'id': row['id'],
      'label': row['label'],
      'phoneNumber': row['phone_number'],
      'active': (row['active'] as int? ?? 1) == 1,
    };

Router whatsappRoutes(Database db) {
  final router = Router();

  // GET /api/whatsapp/recipients?includeInactive=true
  router.get('/recipients', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final includeInactive = request.url.queryParameters['includeInactive'] == 'true';
    final sql = includeInactive
        ? 'SELECT * FROM whatsapp_recipients ORDER BY label;'
        : 'SELECT * FROM whatsapp_recipients WHERE active = 1 ORDER BY label;';
    final rows = db.select(sql);
    return Response.ok(jsonEncode(rows.map(_recipientJson).toList()), headers: _json);
  });

  // POST /api/whatsapp/recipients  (Admin only)  { label, phoneNumber }
  router.post('/recipients', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    // 1.24.2: a missing name or number is a plain 400, not a database error.
    final label = '${body['label'] ?? ''}'.trim();
    final number = '${body['phoneNumber'] ?? ''}'.trim();
    if (label.isEmpty || number.isEmpty) {
      return Response(400,
          body: jsonEncode({'error': 'A name and a phone number are required', 'code': 'invalid_input'}), headers: _json);
    }
    db.execute('INSERT INTO whatsapp_recipients (label, phone_number) VALUES (?, ?);', [label, number]);
    final rows = db.select('SELECT * FROM whatsapp_recipients WHERE id = last_insert_rowid();');
    return Response(201, body: jsonEncode(_recipientJson(rows.first)), headers: _json);
  });

  // PUT /api/whatsapp/recipients/:id  (Admin only)
  router.put('/recipients/<id>', (Request request, String id) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    if (body['label'] != null) {
      db.execute('UPDATE whatsapp_recipients SET label = ? WHERE id = ?;', [body['label'], id]);
    }
    if (body['phoneNumber'] != null) {
      db.execute('UPDATE whatsapp_recipients SET phone_number = ? WHERE id = ?;',
          [body['phoneNumber'], id]);
    }
    if (body['active'] != null) {
      db.execute('UPDATE whatsapp_recipients SET active = ? WHERE id = ?;',
          [(body['active'] as bool) ? 1 : 0, id]);
    }
    final rows = db.select('SELECT * FROM whatsapp_recipients WHERE id = ?;', [id]);
    if (rows.isEmpty) {
      return notFound('Recipient not found', code: 'recipient_not_found');
    }
    return Response.ok(jsonEncode(_recipientJson(rows.first)), headers: _json);
  });

  // DELETE /api/whatsapp/recipients/:id  (Admin only) — soft delete
  router.delete('/recipients/<id>', (Request request, String id) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    db.execute('UPDATE whatsapp_recipients SET active = 0 WHERE id = ?;', [id]);
    return Response.ok('{"ok":true}', headers: _json);
  });

  // POST /api/whatsapp/log  — best-effort record that a notification
  // was opened in WhatsApp for a patient. { pid?, recipientNumber, message }
  router.post('/log', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final body = jsonDecode(await request.readAsString()) as Map;
    db.execute(
      'INSERT INTO whatsapp_log (pid, recipient_number, message, sent_by) VALUES (?, ?, ?, ?);',
      [body['pid'], body['recipientNumber'], body['message'], user.username],
    );
    return Response(201, body: '{"ok":true}', headers: _json);
  });

  // GET /api/whatsapp/log?limit=&offset=  (Admin only) — newest first,
  // paged (see utils/paging.dart; first page 200).
  router.get('/log', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final page = Paging.of(request, defaultLimit: 200);
    final total = db.select('SELECT COUNT(*) AS n FROM whatsapp_log;').first['n'] as int;
    final rows = db.select('SELECT * FROM whatsapp_log ORDER BY timestamp DESC, id DESC ${page.sql};', page.args);
    final log = rows
        .map((r) => {
              'id': r['id'],
              'pid': r['pid'],
              'recipientNumber': r['recipient_number'],
              'message': r['message'],
              'sentBy': r['sent_by'],
              'timestamp': r['timestamp'],
            })
        .toList();
    return page.respond(log, total);
  });

  return router;
}
