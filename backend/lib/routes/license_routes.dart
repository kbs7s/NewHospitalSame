import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/blood.dart' show localDay;
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// Who keeps the licenses register (1.25.0): the letters office and Admin.
const licenseRoles = ['Admin', 'Writer'];

/// How many days before the end the register reminds.
const licenseRemindDays = [3, 5, 7, 10, 14, 30];

/// The hospital's licenses and work permits ("إجازات المستشفى ورخص العمل",
/// 1.25.0, from the hospital's own page): the hospital's own licence, a
/// department's (pharmacy, lab, radiation), a doctor's practice licence or
/// a work permit, each with the date its validity runs out, so it is
/// renewed in time. A renewal is a new licence that closes the old one.
///
///   GET    /api/licenses                 every licence, with its status
///   POST   /api/licenses                 { name, kind?, ref?, issued?, issuer?, start, end, remindDays?, notes?, renewalOf? }
///   PUT    /api/licenses/:id             the same fields
///   DELETE /api/licenses/:id
///
/// Status (by the server PC's date): `ok` valid, `warn` within its
/// reminder days of the end, `bad` ended and not renewed, `done` renewed.
Router licenseRoutes(Database db) {
  final router = Router();

  Response? allow(Request r) {
    final user = r.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!licenseRoles.contains(user.role)) return forbidden();
    return null;
  }

  DateTime? day(Object? v) {
    if (v is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(v)) return null;
    final d = DateTime.tryParse('${v}T00:00:00Z');
    return d != null && d.toIso8601String().startsWith(v) ? d : null;
  }

  String status(Row r, DateTime today) {
    if (r['renewed_by'] != null) return 'done';
    final left = day(r['end_day'])!.difference(today).inDays;
    if (left < 0) return 'bad';
    if (left <= (r['remind_days'] as int)) return 'warn';
    return 'ok';
  }

  Map<String, Object?> toJson(Row r, DateTime today) => {
        'id': r['id'],
        'name': r['name'],
        'kind': r['kind'],
        'ref': r['ref'],
        'issued': r['issued_day'],
        'issuer': r['issuer'],
        'start': r['start_day'],
        'end': r['end_day'],
        'remindDays': r['remind_days'],
        'notes': r['notes'],
        'renewalOf': r['renewal_of'],
        'renewedBy': r['renewed_by'],
        'renewed': r['renewed_by'] != null,
        'status': status(r, today),
        'daysLeft': day(r['end_day'])!.difference(today).inDays,
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'updatedAt': r['updated_at'],
      };

  DateTime today() => day(localDay())!;

  /// The fields of a body, checked; an error answer or the values.
  (Response?, List<Object?>) read(Map body) {
    String? text(String k, int max) {
      final v = '${body[k] ?? ''}'.trim();
      if (v.isEmpty) return null;
      return v.length > max ? v.substring(0, max) : v;
    }

    final name = text('name', 200);
    if (name == null) return (badRequest('Who holds the licence is required', code: 'license_name_required'), const []);
    final start = day(body['start']), end = day(body['end']);
    if (start == null || end == null) {
      return (badRequest('The start and end dates are required', code: 'license_dates_required'), const []);
    }
    if (end.isBefore(start)) return (badRequest('The end is before the start', code: 'license_end_before_start'), const []);
    final issued = body['issued'] == null || '${body['issued']}'.isEmpty ? null : day(body['issued']);
    if (body['issued'] != null && '${body['issued']}'.isNotEmpty && issued == null) {
      return (badRequest('Invalid letter date', code: 'invalid_input'), const []);
    }
    final remind = body['remindDays'] is int ? body['remindDays'] as int : 7;
    if (!licenseRemindDays.contains(remind)) return (badRequest('Invalid reminder', code: 'invalid_input'), const []);
    String d(DateTime x) => x.toIso8601String().substring(0, 10);
    return (
      null,
      [name, text('kind', 120), text('ref', 100), issued == null ? null : d(issued), text('issuer', 200), d(start), d(end), remind, text('notes', 1000)]
    );
  }

  Row? find(Object? id) => db.select('SELECT * FROM hospital_licenses WHERE id = ?;', [int.tryParse('$id')]).firstOrNull;

  router.get('/', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final t = today();
    final rows = db.select('SELECT * FROM hospital_licenses ORDER BY end_day, id;');
    return Response.ok(jsonEncode([for (final r in rows) toJson(r, t)]), headers: _json);
  });

  router.post('/', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = request.context['user'] as AppUser;
    final body = jsonDecode(await request.readAsString()) as Map;
    final (problem, values) = read(body);
    if (problem != null) return problem;
    final renewalOf = body['renewalOf'] == null ? null : find(body['renewalOf']);
    if (body['renewalOf'] != null) {
      if (renewalOf == null) return notFound('Licence not found', code: 'license_not_found');
      if (renewalOf['renewed_by'] != null) {
        return badRequest('This licence is already renewed', code: 'license_already_renewed');
      }
    }
    final id = inTransaction(db, () {
      db.execute('''
        INSERT INTO hospital_licenses (name, kind, ref, issued_day, issuer, start_day, end_day, remind_days, notes, renewal_of, created_by)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [...values, renewalOf?['id'], user.username]);
      final id = db.lastInsertRowId;
      if (renewalOf != null) {
        db.execute("UPDATE hospital_licenses SET renewed_by = ?, updated_at = datetime('now') WHERE id = ?;", [id, renewalOf['id']]);
      }
      return id;
    });
    return Response(201, body: jsonEncode(toJson(find(id)!, today())), headers: _json);
  });

  router.put('/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final row = find(id);
    if (row == null) return notFound('Licence not found', code: 'license_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final (problem, values) = read(body);
    if (problem != null) return problem;
    db.execute('''
      UPDATE hospital_licenses SET name = ?, kind = ?, ref = ?, issued_day = ?, issuer = ?, start_day = ?, end_day = ?, remind_days = ?,
        notes = ?, updated_at = datetime('now') WHERE id = ?;
    ''', [...values, row['id']]);
    return Response.ok(jsonEncode(toJson(find(id)!, today())), headers: _json);
  });

  router.delete('/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final row = find(id);
    if (row == null) return notFound('Licence not found', code: 'license_not_found');
    inTransaction(db, () {
      // A renewal deleted: the letter it renewed is open again.
      db.execute("UPDATE hospital_licenses SET renewed_by = NULL, updated_at = datetime('now') WHERE renewed_by = ?;", [row['id']]);
      db.execute('UPDATE hospital_licenses SET renewal_of = NULL WHERE renewal_of = ?;', [row['id']]);
      db.execute('DELETE FROM hospital_licenses WHERE id = ?;', [row['id']]);
    });
    return Response.ok(jsonEncode({'deleted': true}), headers: _json);
  });

  return router;
}
