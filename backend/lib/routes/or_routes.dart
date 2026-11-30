import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';
import '../utils/money.dart';
import '../utils/notify.dart';

const _json = {'content-type': 'application/json'};

const _viewers = ['Admin', 'Reception', 'Doctor', 'Nurse'];
const _bookers = ['Admin', 'Reception', 'Doctor'];
const _surgeons = ['Admin', 'Doctor'];

/// Operating-room schedule.
///
///   GET  /api/or/rooms[?includeInactive=true]
///   POST /api/or/rooms                 { name }            (Admin)
///   PUT  /api/or/rooms/:id             { name?, active? }  (Admin)
///   GET  /api/or/bookings?from=&to=[&roomId=][&includeCancelled=true]
///   POST /api/or/bookings              { roomId, pid, surgeon, anaesthetist?,
///                                        surgeryType?, startAt, endAt, notes? }
///   PUT  /api/or/bookings/:id          same fields (scheduled bookings only)
///   POST /api/or/bookings/:id/cancel
///   POST /api/or/bookings/:id/start    puts the patient on the Surgery board
///   POST /api/or/bookings/:id/finish   = "Finish surgery" on the board
///
/// A booking can't overlap another scheduled/in-progress booking in the
/// same theatre, or for the same surgeon or anaesthetist (409 or_clash).
/// Times are sent as ISO date-times and stored as UTC.
Router orRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, List<String> roles) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  Map<String, dynamic> roomJson(Row r) =>
      {'id': r['id'], 'name': r['name'], 'active': r['active'] == 1};

  Map<String, dynamic> bookingJson(Row r) => {
        'id': r['id'],
        'roomId': r['or_room_id'],
        'roomName': r['room_name'],
        'pid': r['pid'],
        'patientName': r['p_name'],
        'surgeon': r['surgeon'],
        'anaesthetist': r['anaesthetist'],
        'surgeryType': r['surgery_type'],
        'startAt': r['start_at'],
        'endAt': r['end_at'],
        'status': r['status'],
        'notes': r['notes'],
        'createdBy': r['created_by'],
      };

  const bookingSelect = '''
    SELECT b.*, o.name AS room_name, p.p_name FROM or_bookings b
    JOIN operating_rooms o ON o.id = b.or_room_id
    LEFT JOIN patients p ON p.pid = b.pid
  ''';

  Map<String, dynamic>? bookingById(int id) {
    final rows = db.select('$bookingSelect WHERE b.id = ?;', [id]);
    return rows.isEmpty ? null : bookingJson(rows.first);
  }

  String? utc(Object? v) {
    if (v is! String || v.isEmpty) return null;
    final t = DateTime.tryParse(v);
    return t == null ? null : sqliteUtc(t);
  }

  /// The first booking that collides with the proposed one, as an
  /// or_clash error, or null if the slot is free.
  Response? clash({
    required int roomId,
    required String surgeon,
    String? anaesthetist,
    required String start,
    required String end,
    int? excludeId,
  }) {
    final rows = db.select('''
      $bookingSelect
      WHERE b.status IN ('scheduled', 'in_progress') AND b.start_at < ? AND b.end_at > ?
        AND b.id != ?
        AND (b.or_room_id = ? OR b.surgeon = ? COLLATE NOCASE
             OR (? IS NOT NULL AND b.anaesthetist = ? COLLATE NOCASE))
      ORDER BY b.start_at LIMIT 1;
    ''', [end, start, excludeId ?? -1, roomId, surgeon, anaesthetist, anaesthetist]);
    if (rows.isEmpty) return null;
    final other = rows.first;
    final kind = other['or_room_id'] == roomId
        ? 'room'
        : (other['surgeon'] as String).toLowerCase() == surgeon.toLowerCase()
            ? 'surgeon'
            : 'anaesthetist';
    return apiError(
        409,
        'or_clash',
        'Clashes with another booking ($kind): ${other['room_name']} '
            '${other['start_at']}–${other['end_at']} UTC',
        {
          'kind': kind,
          'room': other['room_name'],
          'patient': other['p_name'] ?? other['pid'],
          'startAt': other['start_at'],
          'endAt': other['end_at'],
        });
  }

  // ------------------------------------------------------- theatres

  router.get('/rooms', (Request request) {
    final denied = allow(request, _viewers);
    if (denied != null) return denied;
    final all = request.url.queryParameters['includeInactive'] == 'true';
    final rows = db.select(
        'SELECT * FROM operating_rooms ${all ? '' : 'WHERE active = 1'} ORDER BY name COLLATE NOCASE;');
    return Response.ok(jsonEncode(rows.map(roomJson).toList()), headers: _json);
  });

  router.post('/rooms', (Request request) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String? ?? '').trim();
    if (name.isEmpty || name.length > 60) return badRequest('Name must be 1–60 characters', code: 'name_required');
    db.execute('INSERT INTO operating_rooms (name) VALUES (?);', [name]);
    final row = db.select('SELECT * FROM operating_rooms WHERE id = ?;', [db.lastInsertRowId]).first;
    return Response(201, body: jsonEncode(roomJson(row)), headers: _json);
  });

  router.put('/rooms/<id>', (Request request, String id) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String?)?.trim();
    final active = body['active'] as bool?;
    if (name != null && (name.isEmpty || name.length > 60)) {
      return badRequest('Name must be 1–60 characters', code: 'name_required');
    }
    final rows = db.select('SELECT id FROM operating_rooms WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Operating room not found', code: 'or_room_not_found');
    db.execute('UPDATE operating_rooms SET name = COALESCE(?, name), active = COALESCE(?, active) WHERE id = ?;',
        [name, active == null ? null : (active ? 1 : 0), rows.first['id']]);
    final row = db.select('SELECT * FROM operating_rooms WHERE id = ?;', [rows.first['id']]).first;
    return Response.ok(jsonEncode(roomJson(row)), headers: _json);
  });

  // ------------------------------------------------------- bookings

  router.get('/bookings', (Request request) {
    final denied = allow(request, _viewers);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    final from = utc(q['from']);
    final to = utc(q['to']);
    if (from != null) {
      where.add('b.end_at > ?');
      args.add(from);
    }
    if (to != null) {
      where.add('b.start_at < ?');
      args.add(to);
    }
    if (q['roomId'] != null) {
      where.add('b.or_room_id = ?');
      args.add(int.tryParse(q['roomId']!));
    }
    if (q['pid'] != null) {
      where.add('b.pid = ?');
      args.add(q['pid']);
    }
    if (q['includeCancelled'] != 'true') where.add("b.status != 'cancelled'");
    // Paged (was a silent cap of 1000).
    final page = Paging.of(request, defaultLimit: 1000, maxLimit: 1000);
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final total = db.select('SELECT COUNT(*) AS n FROM ($bookingSelect $filter);', args).first['n'] as int;
    final rows = db.select('$bookingSelect $filter ORDER BY b.start_at, o.name ${page.sql};', [...args, ...page.args]);
    return page.respond(rows.map(bookingJson).toList(), total);
  });

  /// Reads and checks a booking body; [existing] supplies missing
  /// fields on edit. Returns the error response or the clean values.
  (Response?, Map<String, Object?>) readBooking(Map body, Row? existing) {
    final roomId = (body['roomId'] as int?) ?? existing?['or_room_id'] as int?;
    final pid = ((body['pid'] as String?) ?? existing?['pid'] as String? ?? '').trim();
    final surgeon = ((body['surgeon'] as String?) ?? existing?['surgeon'] as String? ?? '').trim();
    final anaesthetistRaw =
        body.containsKey('anaesthetist') ? body['anaesthetist'] as String? : existing?['anaesthetist'] as String?;
    final anaesthetist = anaesthetistRaw?.trim().isEmpty ?? true ? null : anaesthetistRaw!.trim();
    final start = body.containsKey('startAt') ? utc(body['startAt']) : existing?['start_at'] as String?;
    final end = body.containsKey('endAt') ? utc(body['endAt']) : existing?['end_at'] as String?;
    final values = <String, Object?>{
      'roomId': roomId,
      'pid': pid,
      'surgeon': surgeon,
      'anaesthetist': anaesthetist,
      'surgeryType': body.containsKey('surgeryType')
          ? (body['surgeryType'] as String?)?.trim()
          : existing?['surgery_type'],
      'notes': body.containsKey('notes') ? (body['notes'] as String?)?.trim() : existing?['notes'],
      'start': start,
      'end': end,
    };

    if (roomId == null ||
        db.select('SELECT 1 FROM operating_rooms WHERE id = ? AND active = 1;', [roomId]).isEmpty) {
      return (notFound('Operating room not found', code: 'or_room_not_found'), values);
    }
    final patient = db.select('SELECT discharged FROM patients WHERE pid = ? AND hidden = 0;', [pid]);
    if (patient.isEmpty) return (notFound('Patient not found', code: 'patient_not_found'), values);
    if (surgeon.isEmpty) return (badRequest('Surgeon is required', code: 'surgeon_required'), values);
    if (start == null || end == null) {
      return (badRequest('Start and end times are required', code: 'invalid_date'), values);
    }
    final s = DateTime.parse('${start}Z'), e = DateTime.parse('${end}Z');
    if (!e.isAfter(s) || e.difference(s) > const Duration(hours: 24)) {
      return (badRequest('End must be after start (max 24 hours)', code: 'invalid_time_range'), values);
    }
    final clashing = clash(
        roomId: roomId,
        surgeon: surgeon,
        anaesthetist: anaesthetist,
        start: start,
        end: end,
        excludeId: existing?['id'] as int?);
    return (clashing, values);
  }

  /// The patient's surgery state changed: move them in the sync.
  void touchPatient(String? pid) {
    if (pid == null) return;
    db.execute('UPDATE patients SET updated_at = $patientStamp WHERE pid = ?;', [pid]);
  }

  /// The surgeon hears when their operating-room booking is made, moved
  /// or cancelled (by someone else).
  void bookingChanged(String? surgeon, String? pid, String change, String? startAt, String actor) =>
      notifyDoctor(db, 'or_booking_changed', surgeon, actor: actor, pid: pid, params: {'change': change, 'startAt': startAt});

  router.post('/bookings', (Request request) async {
    final denied = allow(request, _bookers);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final (error, v) = readBooking(body, null);
    if (error != null) return error;
    db.execute('''
      INSERT INTO or_bookings (or_room_id, pid, surgeon, anaesthetist, surgery_type, start_at, end_at,
        notes, created_by) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
    ''', [v['roomId'], v['pid'], v['surgeon'], v['anaesthetist'], v['surgeryType'], v['start'], v['end'],
        v['notes'], userOf(request)!.username]);
    final id = db.lastInsertRowId;
    touchPatient(v['pid'] as String?);
    bookingChanged(v['surgeon'] as String?, v['pid'] as String?, 'booked', v['start'] as String?, userOf(request)!.username);
    return Response(201, body: jsonEncode(bookingById(id)), headers: _json);
  });

  Row? findBooking(String id) {
    final rows = db.select('SELECT * FROM or_bookings WHERE id = ?;', [int.tryParse(id)]);
    return rows.isEmpty ? null : rows.first;
  }

  router.put('/bookings/<id>', (Request request, String id) async {
    final denied = allow(request, _bookers);
    if (denied != null) return denied;
    final existing = findBooking(id);
    if (existing == null) return notFound('Booking not found', code: 'booking_not_found');
    if (existing['status'] != 'scheduled') {
      return badRequest('Only scheduled bookings can be changed', code: 'booking_not_editable');
    }
    final body = jsonDecode(await request.readAsString()) as Map;
    final (error, v) = readBooking(body, existing);
    if (error != null) return error;
    db.execute('''
      UPDATE or_bookings SET or_room_id = ?, pid = ?, surgeon = ?, anaesthetist = ?, surgery_type = ?,
        start_at = ?, end_at = ?, notes = ?, updated_at = datetime('now') WHERE id = ?;
    ''', [v['roomId'], v['pid'], v['surgeon'], v['anaesthetist'], v['surgeryType'], v['start'], v['end'],
        v['notes'], existing['id']]);
    touchPatient(existing['pid'] as String?);
    touchPatient(v['pid'] as String?);
    bookingChanged(v['surgeon'] as String?, v['pid'] as String?, 'changed', v['start'] as String?, userOf(request)!.username);
    if (existing['surgeon'] != v['surgeon']) {
      bookingChanged(existing['surgeon'] as String?, existing['pid'] as String?, 'cancelled', existing['start_at'] as String?,
          userOf(request)!.username);
    }
    return Response.ok(jsonEncode(bookingById(existing['id'] as int)), headers: _json);
  });

  router.post('/bookings/<id>/cancel', (Request request, String id) {
    final denied = allow(request, _bookers);
    if (denied != null) return denied;
    final existing = findBooking(id);
    if (existing == null) return notFound('Booking not found', code: 'booking_not_found');
    if (existing['status'] != 'scheduled') {
      return badRequest('Only scheduled bookings can be cancelled', code: 'booking_not_editable');
    }
    db.execute("UPDATE or_bookings SET status = 'cancelled', updated_at = datetime('now') WHERE id = ?;",
        [existing['id']]);
    touchPatient(existing['pid'] as String?);
    bookingChanged(existing['surgeon'] as String?, existing['pid'] as String?, 'cancelled', existing['start_at'] as String?,
        userOf(request)!.username);
    return Response.ok(jsonEncode(bookingById(existing['id'] as int)), headers: _json);
  });

  // Start: the patient goes onto the Surgery board (in surgery, start
  // time stamped) and the booking shows as in progress.
  router.post('/bookings/<id>/start', (Request request, String id) {
    final denied = allow(request, _surgeons);
    if (denied != null) return denied;
    final existing = findBooking(id);
    if (existing == null) return notFound('Booking not found', code: 'booking_not_found');
    if (existing['status'] != 'scheduled') {
      return badRequest('This booking has already started or ended', code: 'booking_not_editable');
    }
    final room = db.select('SELECT name FROM operating_rooms WHERE id = ?;', [existing['or_room_id']]).first;
    // Booking, Surgery board and history change together.
    inTransaction(db, () {
      db.execute("UPDATE or_bookings SET status = 'in_progress', updated_at = datetime('now') WHERE id = ?;",
          [existing['id']]);
      db.execute('''
        UPDATE patients SET in_surgery = 1, time_in_surgery = datetime('now'), time_out_surgery = NULL,
          updated_at = $patientStamp WHERE pid = ?;
      ''', [existing['pid']]);
      db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);', [
        existing['pid'],
        'Surgery started',
        '${room['name']} · ${existing['surgery_type'] ?? ''} · ${existing['surgeon']}',
        userOf(request)!.username,
      ]);
    });
    return Response.ok(jsonEncode(bookingById(existing['id'] as int)), headers: _json);
  });

  router.post('/bookings/<id>/finish', (Request request, String id) {
    final denied = allow(request, _surgeons);
    if (denied != null) return denied;
    final existing = findBooking(id);
    if (existing == null) return notFound('Booking not found', code: 'booking_not_found');
    if (existing['status'] != 'in_progress') {
      return badRequest('This booking is not in progress', code: 'booking_not_editable');
    }
    finishSurgeryFor(db, existing['pid'] as String, userOf(request)!.username);
    return Response.ok(jsonEncode(bookingById(existing['id'] as int)), headers: _json);
  });

  return router;
}

/// Shared by "Finish surgery" on the Surgery board and on a booking:
/// takes the patient off the board, stamps the end time, logs it, and
/// completes their in-progress OR booking — all or nothing.
void finishSurgeryFor(Database db, String pid, String username) => inTransaction(db, () {
      db.execute('''
        UPDATE patients
        SET in_surgery = 0, time_out_surgery = datetime('now'), updated_at = $patientStamp
        WHERE pid = ?;
      ''', [pid]);
      db.execute('INSERT INTO patient_movements (pid, action, username) VALUES (?, ?, ?);',
          [pid, 'Surgery finished', username]);
      db.execute('''
        UPDATE or_bookings SET status = 'done', updated_at = datetime('now')
        WHERE pid = ? AND status = 'in_progress';
      ''', [pid]);
      // The operation goes on the stay invoice if its type has a price.
      syncStayCharges(db, pid, username: username);
    });
