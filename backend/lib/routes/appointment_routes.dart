import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

const _viewers = ['Admin', 'Reception', 'Doctor', 'Nurse'];
const _desk = ['Admin', 'Reception'];

/// Allowed status changes. A booked visit is checked in when the
/// patient arrives, then completed by the doctor/desk; or marked no-show
/// or cancelled. A no-show or cancellation can be undone (back to
/// booked; a no-show that had been checked in goes back to checked in),
/// by the same front-desk roles that set it, if the slot is still free.
const appointmentTransitions = {
  'booked': ['checked_in', 'no_show', 'cancelled'],
  'checked_in': ['completed', 'no_show', 'booked'],
  'no_show': ['booked', 'checked_in'],
  'cancelled': ['booked'],
};

/// Outpatient appointments (doctor calendars).
///
///   GET  /api/appointments?from=&to=[&doctorId=][&includeCancelled=true]
///   POST /api/appointments        { doctorId, pid? | patientName, phone?,
///                                   startAt, durationMin, reason? }  (Admin, Reception)
///   PUT  /api/appointments/:id    same fields (booked only)
///   POST /api/appointments/:id/status  { status }  check-in / no-show /
///        completed (Doctor too) / cancelled / back to booked (undo)
///
/// The same doctor can't have overlapping booked/checked-in visits
/// (409 appointment_clash).
Router appointmentRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, List<String> roles) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  Map<String, dynamic> toJson(Row r) => {
        'id': r['id'],
        'doctorId': r['doctor_id'],
        'doctorName': r['doctor_name'],
        'pid': r['pid'],
        'patientName': r['patient_name'],
        'phone': r['phone'],
        'startAt': r['start_at'],
        'endAt': r['end_at'],
        'status': r['status'],
        'reason': r['reason'],
        'createdBy': r['created_by'],
        'checkedInAt': r['checked_in_at'],
        'updatedBy': r['updated_by'],
      };

  Map<String, dynamic> byId(int id) =>
      toJson(db.select('SELECT * FROM appointments WHERE id = ?;', [id]).first);

  String? utc(Object? v) {
    if (v is! String || v.isEmpty) return null;
    final t = DateTime.tryParse(v);
    return t == null ? null : sqliteUtc(t);
  }

  router.get('/', (Request request) {
    final denied = allow(request, _viewers);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    final from = utc(q['from']), to = utc(q['to']);
    if (from != null) {
      where.add('end_at > ?');
      args.add(from);
    }
    if (to != null) {
      where.add('start_at < ?');
      args.add(to);
    }
    if (q['doctorId'] != null) {
      where.add('doctor_id = ?');
      args.add(int.tryParse(q['doctorId']!));
    }
    if (q['pid'] != null) {
      where.add('pid = ?');
      args.add(q['pid']);
    }
    if (q['includeCancelled'] != 'true') where.add("status != 'cancelled'");
    // Paged (was a silent cap of 2000).
    final page = Paging.of(request, defaultLimit: 2000, maxLimit: 2000);
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final total = db.select('SELECT COUNT(*) AS n FROM appointments $filter;', args).first['n'] as int;
    final rows = db.select(
        'SELECT * FROM appointments $filter ORDER BY start_at, doctor_name ${page.sql};', [...args, ...page.args]);
    return page.respond(rows.map(toJson).toList(), total);
  });

  /// Validates a booking; [existing] supplies unchanged fields on edit.
  (Response?, Map<String, Object?>) read(Map body, Row? existing) {
    final doctorId = (body['doctorId'] as int?) ?? existing?['doctor_id'] as int?;
    final pid = body.containsKey('pid')
        ? ((body['pid'] as String?)?.trim().isEmpty ?? true ? null : (body['pid'] as String).trim())
        : existing?['pid'] as String?;
    var name = ((body['patientName'] as String?) ?? existing?['patient_name'] as String? ?? '').trim();
    var phone = body.containsKey('phone') ? (body['phone'] as String?)?.trim() : existing?['phone'] as String?;
    final start = body.containsKey('startAt') ? utc(body['startAt']) : existing?['start_at'] as String?;
    final minutes = body['durationMin'] as int? ??
        (existing == null
            ? 15
            : DateTime.parse('${existing['end_at']}Z').difference(DateTime.parse('${existing['start_at']}Z')).inMinutes);
    final reason = body.containsKey('reason') ? (body['reason'] as String?)?.trim() : existing?['reason'] as String?;

    final values = <String, Object?>{};
    final doctor = db.select('SELECT name FROM doctors WHERE id = ? AND active = 1;', [doctorId]);
    if (doctor.isEmpty) return (notFound('Doctor not found', code: 'doctor_not_found'), values);
    if (pid != null) {
      final p = db.select('SELECT p_name, phone FROM patients WHERE pid = ? AND hidden = 0;', [pid]);
      if (p.isEmpty) return (notFound('Patient not found', code: 'patient_not_found'), values);
      if (name.isEmpty) name = (p.first['p_name'] as String?) ?? pid;
      phone ??= p.first['phone'] as String?;
    }
    if (name.isEmpty) return (badRequest('Enter the patient name', code: 'patient_name_required'), values);
    if (start == null) return (badRequest('Start time is required', code: 'invalid_date'), values);
    if (minutes < 5 || minutes > 480) {
      return (badRequest('Duration must be 5–480 minutes', code: 'invalid_time_range'), values);
    }
    final end = sqliteUtc(DateTime.parse('${start}Z').add(Duration(minutes: minutes)));

    final clash = db.select('''
      SELECT * FROM appointments
      WHERE doctor_id = ? AND status IN ('booked', 'checked_in') AND start_at < ? AND end_at > ? AND id != ?
      ORDER BY start_at LIMIT 1;
    ''', [doctorId, end, start, existing?['id'] ?? -1]);
    if (clash.isNotEmpty) {
      final c = clash.first;
      return (
        apiError(409, 'appointment_clash',
            'Dr ${doctor.first['name']} already has an appointment then (${c['start_at']}–${c['end_at']} UTC)', {
          'doctor': doctor.first['name'],
          'patient': c['patient_name'],
          'startAt': c['start_at'],
          'endAt': c['end_at'],
        }),
        values
      );
    }
    values.addAll({
      'doctorId': doctorId,
      'doctorName': doctor.first['name'],
      'pid': pid,
      'name': name,
      'phone': phone,
      'start': start,
      'end': end,
      'reason': reason,
    });
    return (null, values);
  }

  router.post('/', (Request request) async {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final (error, v) = read(jsonDecode(await request.readAsString()) as Map, null);
    if (error != null) return error;
    db.execute('''
      INSERT INTO appointments (doctor_id, doctor_name, pid, patient_name, phone, start_at, end_at, reason, created_by)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
    ''', [v['doctorId'], v['doctorName'], v['pid'], v['name'], v['phone'], v['start'], v['end'], v['reason'],
        userOf(request)!.username]);
    return Response(201, body: jsonEncode(byId(db.lastInsertRowId)), headers: _json);
  });

  Row? find(String id) {
    final rows = db.select('SELECT * FROM appointments WHERE id = ?;', [int.tryParse(id)]);
    return rows.isEmpty ? null : rows.first;
  }

  router.put('/<id>', (Request request, String id) async {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final existing = find(id);
    if (existing == null) return notFound('Appointment not found', code: 'appointment_not_found');
    if (existing['status'] != 'booked') {
      return badRequest('Only booked appointments can be changed', code: 'appointment_not_editable');
    }
    final (error, v) = read(jsonDecode(await request.readAsString()) as Map, existing);
    if (error != null) return error;
    db.execute('''
      UPDATE appointments SET doctor_id = ?, doctor_name = ?, pid = ?, patient_name = ?, phone = ?,
        start_at = ?, end_at = ?, reason = ?, updated_by = ?, updated_at = datetime('now') WHERE id = ?;
    ''', [v['doctorId'], v['doctorName'], v['pid'], v['name'], v['phone'], v['start'], v['end'], v['reason'],
        userOf(request)!.username, existing['id']]);
    return Response.ok(jsonEncode(byId(existing['id'] as int)), headers: _json);
  });

  router.post('/<id>/status', (Request request, String id) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    final body = jsonDecode(await request.readAsString()) as Map;
    final status = body['status'] as String? ?? '';
    // Doctors can complete a visit; everything else is the front desk.
    final allowed = status == 'completed' ? [..._desk, 'Doctor'] : _desk;
    if (!allowed.contains(user.role)) return forbidden();
    final existing = find(id);
    if (existing == null) return notFound('Appointment not found', code: 'appointment_not_found');
    final from = existing['status'] as String;
    // Undoing a no-show can restore "checked in" only if the patient
    // had actually been checked in before.
    final undoToCheckedIn = from == 'no_show' && status == 'checked_in';
    if (!(appointmentTransitions[from]?.contains(status) ?? false) ||
        (undoToCheckedIn && existing['checked_in_at'] == null)) {
      return badRequest('Cannot change a $from appointment to $status',
          code: 'appointment_bad_status', params: {'from': from, 'to': status});
    }
    // A no-show or cancellation frees the slot, so someone else may have
    // been booked into it since: check again before taking it back.
    if (from == 'no_show' || from == 'cancelled') {
      final clash = db.select('''
        SELECT * FROM appointments
        WHERE doctor_id = ? AND status IN ('booked', 'checked_in') AND start_at < ? AND end_at > ? AND id != ?
        ORDER BY start_at LIMIT 1;
      ''', [existing['doctor_id'], existing['end_at'], existing['start_at'], existing['id']]);
      if (clash.isNotEmpty) {
        final c = clash.first;
        return apiError(409, 'appointment_clash',
            'Dr ${existing['doctor_name']} already has an appointment then (${c['start_at']}–${c['end_at']} UTC)', {
          'doctor': existing['doctor_name'],
          'patient': c['patient_name'],
          'startAt': c['start_at'],
          'endAt': c['end_at'],
        });
      }
    }
    db.execute('''
      UPDATE appointments SET status = ?, updated_by = ?, updated_at = datetime('now'),
        checked_in_at = CASE WHEN ? = 'checked_in' THEN COALESCE(checked_in_at, datetime('now'))
                             WHEN ? = 'booked' THEN NULL ELSE checked_in_at END
      WHERE id = ?;
    ''', [status, user.username, status, status, existing['id']]);
    return Response.ok(jsonEncode(byId(existing['id'] as int)), headers: _json);
  });

  return router;
}
