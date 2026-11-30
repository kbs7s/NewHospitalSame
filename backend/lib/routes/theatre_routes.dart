import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';
import 'or_routes.dart' show finishSurgeryFor;

const _json = {'content-type': 'application/json'};

/// Who works in the operating room (1.17.0).
const theatreStaff = ['Admin', 'Theatre'];

/// The header fields of a record: JSON name → column.
const _fields = {
  'operation': 'operation',
  'opDay': 'op_day',
  'opTime': 'op_time',
  'surgeon': 'surgeon',
  'theatre': 'theatre',
  'anaesthetist': 'anaesthetist',
  'assistant': 'assistant',
  'workers': 'workers',
  'orNurse': 'or_nurse',
  'sigAnaesthetistAssistant': 'sig_anaesthetist_assistant',
  'sigOrganizer': 'sig_organizer',
  'sigSurgeonAssistant': 'sig_surgeon_assistant',
};

/// The operating room (صالة العمليات, 1.17.0): the staff see the
/// patients in hospital, take one into surgery, record the supplies
/// used while they are in, and end the surgery.
///
///   GET  /api/theatre/supplies[?includeInactive=true]
///   POST /api/theatre/supplies            { name }
///   PUT  /api/theatre/supplies/:id        { name?, active? }
///   GET  /api/theatre/patients[?q=]       patients in hospital, and whether they are in the operating room
///   GET  /api/theatre/records?status=open|closed|all[&pid=][&q=][&from=&to=]   (paged; from/to are local days)
///   GET  /api/theatre/records/:id
///   POST /api/theatre/records             { pid, operation?, surgeon?, … }  = Enter surgery
///   PUT  /api/theatre/records/:id         header fields
///   POST /api/theatre/records/:id/items   { name, count?, note? }
///   PUT  /api/theatre/records/:id/items/:itemId   { count?, note? }
///   DELETE /api/theatre/records/:id/items/:itemId
///   POST /api/theatre/records/:id/end     = End surgery
///
/// 1.18.0, the supply program's live board:
///   POST /api/theatre/records { pid, waiting: true, … }   on the board, waiting to start
///   GET  /api/theatre/records?status=waiting              those waiting (status=open: started only)
///   POST /api/theatre/records/:id/start   = Start (the patient goes onto the Surgery board then)
///   DELETE /api/theatre/records/:id       a waiting record taken off the board
///   POST /api/theatre/supplies/defaults   the 41 items of the paper form back on the list (Admin)
///   GET|PUT /api/theatre/settings         the A5 form's header: hospital, formTitle, unit,
///                                         footer, orientation (portrait | landscape); PUT is Admin's
///
/// Entering puts the patient on the Surgery board (in surgery, start
/// time stamped); ending is the board's "Finish surgery". Only an open
/// record changes, except by Admin, who may correct a closed one.
Router theatreRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!theatreStaff.contains(u.role)) return forbidden();
    return null;
  }

  Map<String, dynamic> supplyJson(Row r) =>
      {'id': r['id'], 'name': r['name'], 'sort': r['sort'], 'active': r['active'] == 1};

  Map<String, dynamic> itemJson(Row r) => {
        'id': r['id'],
        'name': r['name'],
        'count': r['count'],
        'note': r['note'],
        'addedBy': r['added_by'],
        'addedAt': r['added_at'],
      };

  const recordSelect = '''
    SELECT t.*, p.p_name, p.room_number, p.floor, p.doctor_name FROM theatre_records t
    LEFT JOIN patients p ON p.pid = t.pid
  ''';

  List<Map<String, dynamic>> itemsOf(int id) => [
        for (final r in db.select('SELECT * FROM theatre_record_items WHERE record_id = ? ORDER BY id;', [id]))
          itemJson(r)
      ];

  Map<String, dynamic> recordJson(Row r) => {
        'id': r['id'],
        'number': '${r['id']}'.padLeft(3, '0'),
        'pid': r['pid'],
        'patientName': r['p_name'],
        'roomNumber': r['room_number'],
        'floor': r['floor'],
        'patientDoctor': r['doctor_name'],
        for (final MapEntry(key: json, value: column) in _fields.entries) json: r[column],
        'status': r['status'],
        'waiting': r['waiting'] == 1,
        'startedBy': r['started_by'],
        'startedAt': r['started_at'],
        'endedBy': r['ended_by'],
        'endedAt': r['ended_at'],
        'updatedAt': r['updated_at'],
        'items': itemsOf(r['id'] as int),
      };

  Row? findRecord(String id) {
    final rows = db.select('$recordSelect WHERE t.id = ?;', [int.tryParse(id)]);
    return rows.isEmpty ? null : rows.first;
  }

  Response recordResponse(int id, {int status = 200}) =>
      Response(status, body: jsonEncode(recordJson(findRecord('$id')!)), headers: _json);

  /// An open record, or Admin correcting a closed one; else the error.
  (Response?, Row?) editable(Request request, String id) {
    final r = findRecord(id);
    if (r == null) return (notFound('Record not found', code: 'theatre_record_not_found'), null);
    if (r['status'] != 'open' && userOf(request)!.role != 'Admin') {
      return (badRequest('This surgery has ended', code: 'theatre_record_closed'), null);
    }
    return (null, r);
  }

  void touch(int id) => db.execute("UPDATE theatre_records SET updated_at = datetime('now') WHERE id = ?;", [id]);

  String? text(Object? v, {int max = 200}) {
    final s = (v as String?)?.trim();
    if (s == null || s.isEmpty) return null;
    return s.length > max ? s.substring(0, max) : s;
  }

  // ------------------------------------------------------- supplies

  router.get('/supplies', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final all = request.url.queryParameters['includeInactive'] == 'true';
    final rows = db.select(
        'SELECT * FROM theatre_supplies ${all ? '' : 'WHERE active = 1'} ORDER BY sort, name COLLATE NOCASE;');
    return Response.ok(jsonEncode(rows.map(supplyJson).toList()), headers: _json);
  });

  Response? checkName(String? name) => name != null && (name.isEmpty || name.length > 100)
      ? badRequest('Name must be 1–100 characters', code: 'name_required')
      : null;

  Response? duplicate(String name, int? except) =>
      db.select('SELECT 1 FROM theatre_supplies WHERE name = ? COLLATE NOCASE AND id != ?;', [name, except ?? -1]).isEmpty
          ? null
          : apiError(409, 'theatre_supply_exists', 'This item is already on the list');

  router.post('/supplies', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String? ?? '').trim();
    final err = checkName(name) ?? duplicate(name, null);
    if (err != null) return err;
    db.execute('INSERT INTO theatre_supplies (name, sort) VALUES (?, (SELECT COALESCE(MAX(sort), 0) + 1 FROM theatre_supplies));',
        [name]);
    final row = db.select('SELECT * FROM theatre_supplies WHERE id = ?;', [db.lastInsertRowId]).first;
    return Response(201, body: jsonEncode(supplyJson(row)), headers: _json);
  });

  router.put('/supplies/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM theatre_supplies WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Item not found', code: 'theatre_supply_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String?)?.trim();
    final active = body['active'] as bool?;
    final err = checkName(name) ?? (name == null ? null : duplicate(name, rows.first['id'] as int));
    if (err != null) return err;
    db.execute('UPDATE theatre_supplies SET name = COALESCE(?, name), active = COALESCE(?, active) WHERE id = ?;',
        [name, active == null ? null : (active ? 1 : 0), rows.first['id']]);
    final row = db.select('SELECT * FROM theatre_supplies WHERE id = ?;', [rows.first['id']]).first;
    return Response.ok(jsonEncode(supplyJson(row)), headers: _json);
  });

  // 1.18.0: the 41 items of the paper form back on the list (added if
  // missing, shown again if hidden); the others stay as they are.
  router.post('/supplies/defaults', (Request request) {
    final u = userOf(request);
    if (u == null) return unauthorized();
    if (u.role != 'Admin') return forbidden();
    var added = 0;
    inTransaction(db, () {
      for (final (i, name) in AppDatabase.theatreDefaultSupplies.indexed) {
        final had = db.select('SELECT id FROM theatre_supplies WHERE name = ? COLLATE NOCASE;', [name]);
        if (had.isEmpty) {
          db.execute('INSERT INTO theatre_supplies (name, sort) VALUES (?, ?);', [name, i + 1]);
          added++;
        } else {
          db.execute('UPDATE theatre_supplies SET active = 1 WHERE id = ?;', [had.first['id']]);
        }
      }
    });
    return Response.ok(jsonEncode({'added': added, 'total': AppDatabase.theatreDefaultSupplies.length}),
        headers: _json);
  });

  // ------------------------------------------------------- settings

  Map<String, dynamic> settings() {
    final raw = db.select("SELECT value FROM app_settings WHERE key = 'theatre_print';").firstOrNull?['value'];
    final saved = raw == null ? const {} : (jsonDecode(raw as String) as Map);
    return {
      'hospital': saved['hospital'] ?? '',
      'formTitle': saved['formTitle'] ?? 'استمارة خاصة بالعمليات',
      'unit': saved['unit'] ?? '',
      'footer': saved['footer'] ?? '',
      'orientation': saved['orientation'] == 'landscape' ? 'landscape' : 'portrait',
    };
  }

  router.get('/settings', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final u = userOf(request);
    if (u == null) return unauthorized();
    if (u.role != 'Admin') return forbidden();
    final body = jsonDecode(await request.readAsString()) as Map;
    final next = {
      ...settings(),
      for (final k in const ['hospital', 'formTitle', 'unit', 'footer'])
        if (body[k] is String) k: (body[k] as String).trim().length > 200
            ? (body[k] as String).trim().substring(0, 200)
            : (body[k] as String).trim(),
      if (body['orientation'] is String) 'orientation': body['orientation'] == 'landscape' ? 'landscape' : 'portrait',
    };
    db.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
        ['theatre_print', jsonEncode(next)]);
    return Response.ok(jsonEncode(next), headers: _json);
  });

  // ------------------------------------------------------- patients

  // The patients in hospital, to take one into surgery: the few fields
  // the form needs, never diagnoses, phones or money.
  router.get('/patients', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = (request.url.queryParameters['q'] ?? '').trim();
    final rows = db.select('''
      SELECT p.pid, p.p_name, p.doctor_name, p.dr_anest, p.surg_type, p.room_number, p.floor, p.in_surgery,
        (SELECT t.id FROM theatre_records t WHERE t.pid = p.pid AND t.status = 'open' AND t.waiting = 0) AS open_record,
        (SELECT t.id FROM theatre_records t WHERE t.pid = p.pid AND t.status = 'open' AND t.waiting = 1) AS waiting_record
      FROM patients p
      WHERE p.hidden = 0 AND p.discharged = 0
        ${q.isEmpty ? '' : "AND (p.p_name LIKE ? OR p.pid LIKE ? OR p.doctor_name LIKE ?)"}
      ORDER BY p.created_at DESC LIMIT 500;
    ''', q.isEmpty ? const [] : ['%$q%', '%$q%', '%$q%']);
    return Response.ok(
        jsonEncode([
          for (final r in rows)
            {
              'pid': r['pid'],
              'patientName': r['p_name'],
              'doctorName': r['doctor_name'],
              'anaesthetist': r['dr_anest'],
              'operation': r['surg_type'],
              'roomNumber': r['room_number'],
              'floor': r['floor'],
              'inSurgery': r['in_surgery'] == 1,
              'openRecordId': r['open_record'],
              'waitingRecordId': r['waiting_record'],
            }
        ]),
        headers: _json);
  });

  // ------------------------------------------------------- records

  router.get('/records', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    final status = q['status'] ?? 'open';
    if (status == 'waiting') {
      where.add("t.status = 'open' AND t.waiting = 1");
    } else if (status == 'open') {
      where.add("t.status = 'open' AND t.waiting = 0");
    } else if (status != 'all') {
      where.add('t.status = ?');
      args.add(status);
    }
    if (q['pid'] != null) {
      where.add('t.pid = ?');
      args.add(q['pid']);
    }
    final text = (q['q'] ?? '').trim();
    if (text.isNotEmpty) {
      where.add('(p.p_name LIKE ? OR t.pid LIKE ? OR t.operation LIKE ? OR t.surgeon LIKE ? OR t.id = ?)');
      args.addAll(['%$text%', '%$text%', '%$text%', '%$text%', int.tryParse(text) ?? -1]);
    }
    if (q['from'] != null) {
      where.add('t.op_day >= ?');
      args.add(q['from']);
    }
    if (q['to'] != null) {
      where.add('t.op_day <= ?');
      args.add(q['to']);
    }
    final page = Paging.of(request, defaultLimit: 200);
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final total = db.select('SELECT COUNT(*) AS n FROM ($recordSelect $filter);', args).first['n'] as int;
    final order = status == 'open' || status == 'waiting' ? 't.started_at' : 't.started_at DESC';
    final rows = db.select('$recordSelect $filter ORDER BY $order ${page.sql};', [...args, ...page.args]);
    return page.respond(rows.map(recordJson).toList(), total);
  });

  router.get('/records/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = findRecord(id);
    if (r == null) return notFound('Record not found', code: 'theatre_record_not_found');
    return Response.ok(jsonEncode(recordJson(r)), headers: _json);
  });

  // Enter surgery: the record opens with the patient's doctor,
  // anaesthetist and operation filled in unless given, and the patient
  // goes onto the Surgery board.
  router.post('/records', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final pid = (body['pid'] as String? ?? '').trim();
    final rows = db.select('SELECT * FROM patients WHERE pid = ? AND hidden = 0 AND discharged = 0;', [pid]);
    if (rows.isEmpty) return notFound('Patient not found', code: 'patient_not_found');
    final p = rows.first;
    if (db.select("SELECT 1 FROM theatre_records WHERE pid = ? AND status = 'open';", [pid]).isNotEmpty) {
      return apiError(409, 'theatre_already_in', 'This patient is already in the operating room');
    }
    final now = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    final values = {
      for (final MapEntry(key: json, value: column) in _fields.entries) column: text(body[json]),
    };
    values['operation'] ??= text(p['surg_type']);
    values['surgeon'] ??= text(p['doctor_name']);
    values['anaesthetist'] ??= text(p['dr_anest']);
    values['op_day'] ??= '${now.year}-${two(now.month)}-${two(now.day)}';
    values['op_time'] ??= '${two(now.hour)}:${two(now.minute)}';
    final user = userOf(request)!.username;
    // 1.18.0: on the board, waiting to start; the Surgery board is told on Start.
    final waiting = body['waiting'] == true;
    final id = inTransaction(db, () {
      db.execute('INSERT INTO theatre_records (pid, ${values.keys.join(', ')}, started_by, waiting) '
          'VALUES (?, ${List.filled(values.length, '?').join(', ')}, ?, ?);',
          [pid, ...values.values, user, waiting ? 1 : 0]);
      final id = db.lastInsertRowId;
      if (waiting) return id;
      db.execute('''
        UPDATE patients SET in_surgery = 1, time_in_surgery = datetime('now'), time_out_surgery = NULL,
          updated_at = $patientStamp WHERE pid = ?;
      ''', [pid]);
      db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);', [
        pid,
        'Surgery started',
        [values['theatre'], values['operation'], values['surgeon']].whereType<String>().join(' · '),
        user,
      ]);
      return id;
    });
    return recordResponse(id, status: 201);
  });

  router.put('/records/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final (error, r) = editable(request, id);
    if (error != null) return error;
    final body = jsonDecode(await request.readAsString()) as Map;
    final sets = <String>[];
    final args = <Object?>[];
    for (final MapEntry(key: json, value: column) in _fields.entries) {
      if (!body.containsKey(json)) continue;
      sets.add('$column = ?');
      args.add(text(body[json]));
    }
    if (sets.isNotEmpty) {
      db.execute("UPDATE theatre_records SET ${sets.join(', ')}, updated_at = datetime('now') WHERE id = ?;",
          [...args, r!['id']]);
    }
    return recordResponse(r!['id'] as int);
  });

  router.post('/records/<id>/items', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final (error, r) = editable(request, id);
    if (error != null) return error;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String? ?? '').trim();
    final nameErr = checkName(name);
    if (nameErr != null) return nameErr;
    final count = body['count'] as int? ?? 1;
    if (count < 1 || count > 9999) return badRequest('Count must be 1 or more', code: 'theatre_count_invalid');
    final note = text(body['note']);
    final recordId = r!['id'] as int;
    // Picking the same item again (with no note) adds to its count, so
    // a quick tap per piece works.
    final same = note == null
        ? db.select(
            "SELECT id FROM theatre_record_items WHERE record_id = ? AND name = ? AND COALESCE(note, '') = '';",
            [recordId, name])
        : const <Row>[];
    if (same.isNotEmpty) {
      db.execute('UPDATE theatre_record_items SET count = count + ? WHERE id = ?;', [count, same.first['id']]);
    } else {
      db.execute('INSERT INTO theatre_record_items (record_id, name, count, note, added_by) VALUES (?, ?, ?, ?, ?);',
          [recordId, name, count, note, userOf(request)!.username]);
    }
    touch(recordId);
    return recordResponse(recordId);
  });

  Row? findItem(int recordId, String itemId) {
    final rows = db.select('SELECT * FROM theatre_record_items WHERE id = ? AND record_id = ?;', [int.tryParse(itemId), recordId]);
    return rows.isEmpty ? null : rows.first;
  }

  router.put('/records/<id>/items/<itemId>', (Request request, String id, String itemId) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final (error, r) = editable(request, id);
    if (error != null) return error;
    final recordId = r!['id'] as int;
    final item = findItem(recordId, itemId);
    if (item == null) return notFound('Item not found', code: 'theatre_item_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final count = body.containsKey('count') ? body['count'] as int : item['count'] as int;
    if (count < 1 || count > 9999) return badRequest('Count must be 1 or more', code: 'theatre_count_invalid');
    final note = body.containsKey('note') ? text(body['note']) : item['note'];
    db.execute('UPDATE theatre_record_items SET count = ?, note = ? WHERE id = ?;', [count, note, item['id']]);
    touch(recordId);
    return recordResponse(recordId);
  });

  router.delete('/records/<id>/items/<itemId>', (Request request, String id, String itemId) {
    final denied = allow(request);
    if (denied != null) return denied;
    final (error, r) = editable(request, id);
    if (error != null) return error;
    final recordId = r!['id'] as int;
    final item = findItem(recordId, itemId);
    if (item == null) return notFound('Item not found', code: 'theatre_item_not_found');
    db.execute('DELETE FROM theatre_record_items WHERE id = ?;', [item['id']]);
    touch(recordId);
    return recordResponse(recordId);
  });

  // 1.18.0: Start a waiting record: the time is stamped now and the
  // patient goes onto the Surgery board, as "Enter surgery" does.
  router.post('/records/<id>/start', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = findRecord(id);
    if (r == null) return notFound('Record not found', code: 'theatre_record_not_found');
    if (r['status'] != 'open') return badRequest('This surgery has ended', code: 'theatre_record_closed');
    if (r['waiting'] != 1) return apiError(409, 'theatre_already_started', 'This surgery has already started');
    final user = userOf(request)!.username;
    final now = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    inTransaction(db, () {
      db.execute('''
        UPDATE theatre_records SET waiting = 0, started_by = ?, started_at = datetime('now'), op_time = ?,
          updated_at = datetime('now') WHERE id = ?;
      ''', [user, '${two(now.hour)}:${two(now.minute)}', r['id']]);
      db.execute('''
        UPDATE patients SET in_surgery = 1, time_in_surgery = datetime('now'), time_out_surgery = NULL,
          updated_at = $patientStamp WHERE pid = ?;
      ''', [r['pid']]);
      db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);', [
        r['pid'],
        'Surgery started',
        [r['theatre'], r['operation'], r['surgeon']].whereType<String>().join(' · '),
        user,
      ]);
    });
    return recordResponse(r['id'] as int);
  });

  // 1.18.0: a waiting record taken off the board (never a started one).
  router.delete('/records/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = findRecord(id);
    if (r == null) return notFound('Record not found', code: 'theatre_record_not_found');
    if (r['status'] != 'open' || r['waiting'] != 1) {
      return apiError(409, 'theatre_already_started', 'This surgery has already started');
    }
    db.execute('DELETE FROM theatre_records WHERE id = ?;', [r['id']]);
    return Response.ok(jsonEncode({'ok': true}), headers: _json);
  });

  // End surgery: the record closes and the patient comes off the
  // Surgery board, as with the board's own "Finish surgery".
  router.post('/records/<id>/end', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = findRecord(id);
    if (r == null) return notFound('Record not found', code: 'theatre_record_not_found');
    if (r['status'] != 'open') return badRequest('This surgery has ended', code: 'theatre_record_closed');
    if (r['waiting'] == 1) return apiError(409, 'theatre_not_started', 'Start the surgery first');
    final user = userOf(request)!.username;
    inTransaction(db, () {
      db.execute('''
        UPDATE theatre_records SET status = 'closed', ended_by = ?, ended_at = datetime('now'),
          updated_at = datetime('now') WHERE id = ?;
      ''', [user, r['id']]);
      finishSurgeryFor(db, r['pid'] as String, user);
    });
    return recordResponse(r['id'] as int);
  });

  return router;
}
