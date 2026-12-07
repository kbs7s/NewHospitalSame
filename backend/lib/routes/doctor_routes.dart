import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/doctor.dart';
import '../models/user.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// 1.32.0: a WhatsApp number as WhatsApp links want it: digits only,
/// with the country code. Iraqi numbers typed the local way (07…) get
/// 964. Returns null for "" (clear), or throws FormatException.
String? cleanWhatsapp(Object? v) {
  final raw = '${v ?? ''}'.trim();
  if (raw.isEmpty) return null;
  if (!RegExp(r'^[+\d\s\-()]+$').hasMatch(raw)) throw const FormatException('Use digits only, e.g. 9647701234567');
  var d = raw.replaceAll(RegExp(r'\D'), '');
  if (d.startsWith('00')) d = d.substring(2);
  if (d.startsWith('07') && d.length == 11) d = '964${d.substring(1)}';
  if (d.length < 8 || d.length > 15) throw const FormatException('A WhatsApp number has 8 to 15 digits with the country code');
  return d;
}

Router doctorRoutes(Database db) {
  final router = Router();

  // GET /api/doctors?type=surgeon|anesthesia  — any logged-in user
  // (used to populate the autocomplete list on the patient form).
  // Inactive doctors are excluded unless includeInactive=true (used
  // by the admin management screen).
  router.get('/', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final type = request.url.queryParameters['type'];
    final includeInactive = request.url.queryParameters['includeInactive'] == 'true';

    final where = <String>[];
    final args = <Object?>[];
    if (!includeInactive) where.add('active = 1');
    if (type != null && type.isNotEmpty) {
      where.add("(type = ? OR type = 'both')");
      args.add(type);
    }

    final sql = 'SELECT * FROM doctors'
        '${where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}'}'
        ' ORDER BY name;';
    final rows = db.select(sql, args);
    final doctors = rows.map((r) => Doctor.fromRow(r).toJson()).toList();

    return Response.ok(jsonEncode(doctors), headers: _json);
  });

  // POST /api/doctors  (Admin only)  { name, type }
  router.post('/', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String).trim();
    final type = body['type'] as String? ?? 'surgeon';
    final String? whatsapp;
    try {
      whatsapp = cleanWhatsapp(body['whatsapp']);
    } on FormatException catch (e) {
      return badRequest(e.message, code: 'whatsapp_invalid');
    }

    db.execute('INSERT INTO doctors (name, type, whatsapp) VALUES (?, ?, ?);', [name, type, whatsapp]);
    final rows = db.select('SELECT * FROM doctors WHERE id = last_insert_rowid();');

    return Response(201,
        body: jsonEncode(Doctor.fromRow(rows.first).toJson()), headers: _json);
  });

  // PUT /api/doctors/:id  (Admin only)  { name?, type?, active?, username?, whatsapp? }
  router.put('/<id>', (Request request, String id) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    if (body.containsKey('whatsapp')) {
      try {
        db.execute('UPDATE doctors SET whatsapp = ? WHERE id = ?;', [cleanWhatsapp(body['whatsapp']), id]);
      } on FormatException catch (e) {
        return badRequest(e.message, code: 'whatsapp_invalid');
      }
    }
    if (body['name'] != null) {
      db.execute('UPDATE doctors SET name = ? WHERE id = ?;', [body['name'], id]);
    }
    if (body['type'] != null) {
      db.execute('UPDATE doctors SET type = ? WHERE id = ?;', [body['type'], id]);
    }
    if (body['active'] != null) {
      db.execute('UPDATE doctors SET active = ? WHERE id = ?;',
          [(body['active'] as bool) ? 1 : 0, id]);
    }
    // The doctor's sign-in, so their notifications (new patient, lab
    // results, OR bookings) reach them; '' unlinks.
    if (body.containsKey('username')) {
      final u = (body['username'] as String? ?? '').trim();
      db.execute('UPDATE doctors SET username = ? WHERE id = ?;', [u.isEmpty ? null : u, id]);
    }

    final rows = db.select('SELECT * FROM doctors WHERE id = ?;', [id]);
    if (rows.isEmpty) {
      return notFound('Doctor not found', code: 'doctor_not_found');
    }
    return Response.ok(jsonEncode(Doctor.fromRow(rows.first).toJson()), headers: _json);
  });

  // DELETE /api/doctors/:id  (Admin only) — soft delete (active = 0),
  // since existing patient records store the doctor's name as plain
  // text and aren't affected either way.
  router.delete('/<id>', (Request request, String id) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    db.execute('UPDATE doctors SET active = 0 WHERE id = ?;', [id]);
    return Response.ok('{"ok":true}', headers: _json);
  });

  return router;
}
