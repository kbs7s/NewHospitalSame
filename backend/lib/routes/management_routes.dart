import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';

import '../models/user.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// 1.33.0: the management dashboard — the hospital month by month.
///
///   GET /api/reports/management?months=12     (Admin, Accountant)
///
/// Per month (the server PC's local time): admissions, discharges, the
/// average stay of those discharged, money invoiced (closed, not
/// cancelled invoices — as the income report) and collected (payments +
/// deposits − refunds — as the daily cash report), lab samples (not
/// rejected or removed) and ward lab requests (not cancelled), imaging orders (not cancelled), operations, and
/// pharmacy sales. Plus "now": patients in hospital, rooms in use, and
/// money still owed. Counts and sums only — no patient appears.
Router managementRoutes(Database db) {
  final router = Router();

  router.get('/reports/management', (Request request) {
    final u = request.context['user'] as AppUser?;
    if (u == null) return unauthorized();
    if (!const ['Admin', 'Accountant'].contains(u.role)) return forbidden();
    final n = (int.tryParse(request.url.queryParameters['months'] ?? '') ?? 12).clamp(1, 36);

    final now = DateTime.now();
    final months = [for (var i = n - 1; i >= 0; i--) DateTime(now.year, now.month - i)];
    String key(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';
    final first = '${key(months.first)}-01';
    final out = {for (final m in months) key(m): <String, num>{}};

    // [utc] = column stored as UTC text (created_at style), else local.
    void monthly(String name, String sql, {String value = 'COUNT(*)'}) {
      for (final r in db.select(sql.replaceAll('{v}', value), [first])) {
        final m = out[r['m']];
        if (m != null) m[name] = (r['v'] as num?) ?? 0;
      }
    }

    String loc(String col) => "strftime('%Y-%m', $col, 'localtime')";
    String dayOf(String col) => "date($col, 'localtime')";

    monthly('admissions', 'SELECT ${loc('created_at')} AS m, {v} AS v FROM patients WHERE hidden = 0 AND ${dayOf('created_at')} >= ? GROUP BY m;');
    monthly('discharges', "SELECT strftime('%Y-%m', time_out) AS m, {v} AS v FROM patients WHERE hidden = 0 AND discharged = 1 AND time_out IS NOT NULL AND date(time_out) >= ? GROUP BY m;");
    monthly('avgStayDays',
        "SELECT strftime('%Y-%m', time_out) AS m, {v} AS v FROM patients WHERE hidden = 0 AND discharged = 1 AND time_out IS NOT NULL AND date(time_out) >= ? GROUP BY m;",
        value: "ROUND(AVG(MAX(julianday(time_out) - julianday(COALESCE(time_in, created_at)), 0)), 1)");
    monthly('invoiced', "SELECT ${loc('created_at')} AS m, {v} AS v FROM invoices WHERE status != 'cancelled' AND is_open = 0 AND ${dayOf('created_at')} >= ? GROUP BY m;",
        value: 'COALESCE(SUM(total), 0)');
    monthly('collected', '''
      SELECT ${loc('at')} AS m, {v} AS v FROM (
        SELECT amount AS a, received_at AS at FROM payments WHERE method != 'deposit'
        UNION ALL SELECT amount, received_at FROM deposits
        UNION ALL SELECT -amount, refunded_at FROM refunds
      ) WHERE ${dayOf('at')} >= ? GROUP BY m;''', value: 'COALESCE(SUM(a), 0)');
    // Lab: the lab's own samples, plus the wards' requests (the tests a
    // doctor orders together for one patient count as one request).
    monthly('lab', '''
      SELECT m, {v} AS v FROM (
        SELECT substr(day, 1, 7) AS m FROM lab_reports WHERE deleted_at IS NULL AND COALESCE(status, '') != 'Rejected' AND day >= ?1
        UNION ALL
        SELECT ${loc('ordered_at')} AS m FROM lab_orders WHERE status != 'cancelled' AND ${dayOf('ordered_at')} >= ?1
          GROUP BY pid, ordered_at
      ) GROUP BY m;''');
    monthly('imaging', "SELECT ${loc('ordered_at')} AS m, {v} AS v FROM radiology_orders WHERE COALESCE(status, '') != 'cancelled' AND ${dayOf('ordered_at')} >= ? GROUP BY m;");
    monthly('operations', 'SELECT substr(op_day, 1, 7) AS m, {v} AS v FROM theatre_records WHERE op_day >= ? GROUP BY m;');
    monthly('pharmacySales', 'SELECT substr(day, 1, 7) AS m, {v} AS v FROM pharmacy_rx WHERE cancelled = 0 AND day >= ? GROUP BY m;', value: 'COALESCE(SUM(total), 0)');
    monthly('prescriptions', 'SELECT substr(day, 1, 7) AS m, {v} AS v FROM pharmacy_rx WHERE cancelled = 0 AND day >= ? GROUP BY m;');

    int one(String sql) => (db.select(sql).first.values.first as num?)?.toInt() ?? 0;
    final rooms = one('SELECT COUNT(*) FROM rooms;');
    final inHospital = one('SELECT COUNT(*) FROM patients WHERE hidden = 0 AND discharged = 0;');
    final roomsUsed = one("SELECT COUNT(DISTINCT room_number) FROM patients WHERE hidden = 0 AND discharged = 0 AND COALESCE(room_number, '') != '';");
    // 1.36.0: occupancy by beds. Each active room counts up to its beds;
    // patients beyond that are reported as overBeds (extra beds).
    final bedRows = db.select('''
      SELECT r.bed_count AS beds,
        (SELECT COUNT(*) FROM patients p WHERE p.hidden = 0 AND p.discharged = 0
           AND p.room_number = r.room_number
           AND (COALESCE(p.floor, '') = '' OR p.floor = r.floor)) AS used
      FROM rooms r WHERE r.active = 1;''');
    var beds = 0, bedsUsed = 0, overBeds = 0;
    for (final r in bedRows) {
      final b = (r['beds'] as num?)?.toInt() ?? 0, u = (r['used'] as num?)?.toInt() ?? 0;
      beds += b;
      bedsUsed += u < b ? u : b;
      if (u > b) overBeds += u - b;
    }
    final outstanding = one("SELECT COALESCE(SUM(total - paid), 0) FROM invoices WHERE status != 'cancelled' AND is_open = 0 AND total > paid;");
    final noRoom = one("SELECT COUNT(*) FROM patients WHERE hidden = 0 AND discharged = 0 AND COALESCE(room_number, '') = '';");

    const fields = ['admissions', 'discharges', 'avgStayDays', 'invoiced', 'collected', 'lab', 'imaging', 'operations', 'pharmacySales', 'prescriptions'];
    return Response.ok(
        jsonEncode({
          'generatedAt': DateTime.now().toUtc().toIso8601String(),
          'months': [
            for (final e in out.entries) {'month': e.key, for (final f in fields) f: e.value[f] ?? 0}
          ],
          'now': {
            'inHospital': inHospital,
            'waitingForRoom': noRoom,
            'rooms': rooms,
            'roomsUsed': roomsUsed,
            'beds': beds,
            'bedsUsed': bedsUsed,
            'overBeds': overBeds,
            'occupancyPct': beds == 0 ? null : (bedsUsed * 100 / beds).round(),
            'outstanding': outstanding,
          },
        }),
        headers: _json);
  });

  return router;
}
