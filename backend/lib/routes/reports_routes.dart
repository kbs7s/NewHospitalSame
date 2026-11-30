import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

Router reportsRoutes(Database db) {
  final router = Router();

  // GET /api/reports/summary?from=yyyy-MM-dd&to=yyyy-MM-dd  (Admin only)
  // `dt` is stored as yyyy-MM-dd text, which sorts/compares correctly
  // as a plain string, so date-range filtering works without needing
  // to parse it.
  router.get('/summary', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final from = request.url.queryParameters['from'];
    final to = request.url.queryParameters['to'];

    final where = <String>['hidden = 0'];
    final args = <Object?>[];
    if (from != null && from.isNotEmpty) {
      where.add('dt >= ?');
      args.add(from);
    }
    if (to != null && to.isNotEmpty) {
      where.add('dt <= ?');
      args.add(to);
    }
    final whereClause = where.join(' AND ');

    final byDoctor = db.select('''
      SELECT doctor_name as label, COUNT(*) as c FROM patients
      WHERE $whereClause AND doctor_name IS NOT NULL AND doctor_name != ''
      GROUP BY doctor_name ORDER BY c DESC;
    ''', args);

    final bySurgeryType = db.select('''
      SELECT surg_type as label, COUNT(*) as c FROM patients
      WHERE $whereClause AND surg_type IS NOT NULL AND surg_type != ''
      GROUP BY surg_type ORDER BY c DESC;
    ''', args);

    final byPatientType = db.select('''
      SELECT type as label, COUNT(*) as c FROM patients
      WHERE $whereClause AND type IS NOT NULL AND type != ''
      GROUP BY type ORDER BY c DESC;
    ''', args);

    final daily = db.select('''
      SELECT dt as label, COUNT(*) as c FROM patients
      WHERE $whereClause AND dt IS NOT NULL AND dt != ''
      GROUP BY dt ORDER BY dt DESC LIMIT 31;
    ''', args);

    final monthly = db.select('''
      SELECT substr(dt, 1, 7) as label, COUNT(*) as c FROM patients
      WHERE $whereClause AND dt IS NOT NULL AND dt != ''
      GROUP BY substr(dt, 1, 7) ORDER BY label DESC LIMIT 12;
    ''', args);

    final total = db.select('SELECT COUNT(*) as c FROM patients WHERE $whereClause;', args);

    Map<String, dynamic> row(Row r) => {'label': r['label'], 'count': r['c']};

    return Response.ok(
      jsonEncode({
        'total': total.first['c'],
        'byDoctor': byDoctor.map(row).toList(),
        'bySurgeryType': bySurgeryType.map(row).toList(),
        'byPatientType': byPatientType.map(row).toList(),
        'daily': daily.map(row).toList(),
        'monthly': monthly.map(row).toList(),
      }),
      headers: _json,
    );
  });

  // GET /api/reports/missed-doses?from=&to=&room=&floor=&limit=&offset=
  // (Admin, Nurse) Medication doses recorded as refused or not given,
  // oldest first, for the printable nurse report. from/to are ISO times
  // (the app sends the start and end of the chosen local days); room
  // and floor filter on the patient's current room. Paged (see
  // utils/paging.dart): the app fetches every page before printing.
  router.get('/missed-doses', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!['Admin', 'Nurse'].contains(user.role)) return forbidden();
    final q = request.url.queryParameters;
    final where = <String>["t.type = 'medication'", "t.outcome IN ('refused', 'not_given')", 'p.hidden = 0'];
    final args = <Object?>[];
    for (final (param, op) in [('from', '>='), ('to', '<')]) {
      final v = q[param];
      if (v == null || v.isEmpty) continue;
      final t = DateTime.tryParse(v);
      if (t == null) return badRequest('$param is not a valid date', code: 'invalid_date');
      where.add('t.done_at $op ?');
      args.add(sqliteUtc(t));
    }
    for (final (param, column) in [('room', 'room_number'), ('floor', 'floor')]) {
      final v = q[param]?.trim();
      if (v != null && v.isNotEmpty) {
        where.add('p.$column = ?');
        args.add(v);
      }
    }
    final page = Paging.of(request, defaultLimit: 500, maxLimit: 2000);
    const from = 'FROM nurse_tasks t JOIN patients p ON p.pid = t.pid';
    final filter = where.join(' AND ');
    final total = db.select('SELECT COUNT(*) AS n $from WHERE $filter;', args).first['n'] as int;
    final rows = db.select('''
      SELECT t.id, t.pid, t.text, t.due_at, t.done_at, t.done_by, t.outcome, t.outcome_note,
        p.p_name, p.room_number, p.floor
      $from WHERE $filter ORDER BY t.done_at, t.id ${page.sql};
    ''', [...args, ...page.args]);
    return page.respond([
      for (final r in rows)
        {
          'taskId': r['id'],
          'pid': r['pid'],
          'patientName': r['p_name'],
          'roomNumber': r['room_number'],
          'floor': r['floor'],
          'medication': r['text'],
          'dueAt': r['due_at'],
          'doneAt': r['done_at'],
          'doneBy': r['done_by'],
          'outcome': r['outcome'],
          'note': r['outcome_note'],
        }
    ], total);
  });

  return router;
}
