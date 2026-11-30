import 'package:sqlite3/sqlite3.dart';

import '../db.dart';

/// Each department's home (1.14.0): who may open it, the role whose card
/// numbers it shows, a count per day for the last 14 days and the five
/// most frequent names of the last 30 days (doctors, tests, services…,
/// never patients). Counts only: no patient list or detail. Read only.
class DeptHome {
  final String id;

  /// Roles that work in or look at this department (Admin always may).
  final List<String> roles;

  /// Whose Admin-card numbers the home shows.
  final String metricsRole;

  /// SQL for the daily count: `table`, its date column and an extra filter.
  final String table;
  final String dateColumn;

  /// The column already holds a local day (YYYY-MM-DD), not a UTC time.
  final bool localDay;
  final String where;

  /// The "top 5" query's column (and its own FROM … WHERE when it differs).
  final String? topColumn;
  final String? topFrom;
  const DeptHome(
    this.id,
    this.roles,
    this.metricsRole,
    this.table,
    this.dateColumn, {
    this.localDay = false,
    this.where = '1 = 1',
    this.topColumn,
    this.topFrom,
  });
}

const deptHomes = [
  DeptHome(
    'patients',
    ['Reception', 'Nurse', 'RoomManager', 'Radiology', 'Insurance', 'Doctor', 'ResidentDoctor', 'Billing'],
    'Reception',
    'patients',
    'created_at',
    where: 'hidden = 0',
    topColumn: 'doctor_name',
  ),
  DeptHome('floor', ['Nurse', 'RoomManager', 'ResidentDoctor'], 'Nurse', 'nurse_tasks', 'created_at'),
  DeptHome(
    'clinic',
    ['Reception', 'Doctor'],
    'Doctor',
    'or_bookings',
    'start_at',
    where: "status != 'cancelled'",
    topColumn: 'surgeon',
  ),
  DeptHome('lab', ['Lab', 'Doctor', 'ResidentDoctor', 'Nurse'], 'Lab', 'lab_orders', 'ordered_at', topColumn: 'test_name'),
  DeptHome(
    'imaging',
    ['Radiology', 'Doctor', 'ResidentDoctor', 'Nurse'],
    'Radiology',
    'radiology_orders',
    'ordered_at',
    where: "status != 'cancelled'",
    topColumn: 'exam_name',
  ),
  DeptHome(
    'blood',
    ['Lab'],
    'Lab',
    'blood_requests',
    'requested_at',
    topColumn: 'component',
  ),
  DeptHome(
    'billing',
    ['Billing'],
    'Billing',
    'invoices',
    'created_at',
    where: "status != 'cancelled'",
    topColumn: 'ii.description',
    topFrom:
        "invoice_items ii JOIN invoices i ON i.id = ii.invoice_id WHERE i.status != 'cancelled' AND i.created_at >= ?",
  ),
  DeptHome('accounts', ['Accountant'], 'Accountant', 'acc_sheets', 'day', localDay: true),
  DeptHome('letters', ['Writer'], 'Writer', 'letters', 'created_at', topColumn: 'correspondent'),
];

DeptHome? deptHome(String id) {
  for (final d in deptHomes) {
    if (d.id == id) return d;
  }
  return null;
}

/// A stored UTC time ("2026-10-23 08:05:50" or ISO) as a local day.
String? _localDay(String t) {
  final iso = t.contains('T') ? t : '${t.replaceFirst(' ', 'T')}Z';
  final v = DateTime.tryParse(iso.endsWith('Z') || iso.contains('+') ? iso : '${iso}Z');
  return v == null ? null : _day(v.toLocal());
}

String _day(DateTime d) => '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

bool _hasTable(Database db, String t) =>
    db.select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?;", [t]).isNotEmpty;

/// The last 14 days (oldest first) and the 30-day top 5 of [d].
Map<String, Object?> deptSeries(Database db, DeptHome d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final days = [for (var i = 13; i >= 0; i--) _day(today.subtract(Duration(days: i)))];
  if (!_hasTable(db, d.table)) {
    return {
      'days': [
        for (final x in days) {'date': x, 'count': 0},
      ],
      'top': const [],
    };
  }
  // Days are counted in the server PC's local time (SQLite here has no
  // 'localtime'), so the times are grouped here.
  final from14 = d.localDay ? days.first : sqliteUtc(today.subtract(const Duration(days: 13)));
  final counts = <String, int>{};
  for (final r in db
      .select('SELECT ${d.dateColumn} AS t FROM ${d.table} WHERE ${d.where} AND ${d.dateColumn} >= ?;', [from14])) {
    final key = d.localDay ? '${r['t']}' : _localDay('${r['t']}');
    if (key != null) counts[key] = (counts[key] ?? 0) + 1;
  }
  final from30 =
      d.localDay ? _day(today.subtract(const Duration(days: 29))) : sqliteUtc(today.subtract(const Duration(days: 29)));
  final top = d.topColumn == null
      ? null
      : [
          for (final r in db.select(
            'SELECT TRIM(${d.topColumn}) AS k, COUNT(*) AS n FROM '
            '${d.topFrom ?? '${d.table} WHERE ${d.where} AND ${d.dateColumn} >= ?'} '
            "AND TRIM(COALESCE(${d.topColumn}, '')) != '' GROUP BY k ORDER BY n DESC, k LIMIT 5;",
            [from30],
          ))
            {'name': r['k'], 'count': r['n']},
        ];
  return {
    'days': [
      for (final x in days) {'date': x, 'count': counts[x] ?? 0},
    ],
    'top': top,
  };
}

/// One count per day for the last 14 days (oldest first) of rows in
/// [table] whose [column] falls on that local day.
List<int> dailyCounts(Database db, String table, String column, {String where = '1 = 1', bool localDay = false}) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final days = [for (var i = 13; i >= 0; i--) _day(today.subtract(Duration(days: i)))];
  if (!_hasTable(db, table)) return List.filled(14, 0);
  final from = localDay ? days.first : sqliteUtc(today.subtract(const Duration(days: 13)));
  final counts = <String, int>{};
  for (final r
      in db.select('SELECT $column AS t FROM $table WHERE $where AND $column IS NOT NULL AND $column >= ?;', [from])) {
    final key = localDay ? '${r['t']}' : _localDay('${r['t']}');
    if (key != null) counts[key] = (counts[key] ?? 0) + 1;
  }
  return [for (final d in days) counts[d] ?? 0];
}

/// 1.15.0: the 14 days behind a card's "today" numbers (for the small
/// line and the trend against the 14-day average). Counts only.
const _metricSources = {
  'registrationsToday': ('patients', 'created_at', 'hidden = 0', false),
  'appointmentsToday': ('appointments', 'start_at', "status != 'cancelled'", false),
  'operationsToday': ('or_bookings', 'start_at', "status != 'cancelled'", false),
  'resultsToday': ('lab_orders', 'resulted_at', "status = 'resulted'", false),
  'reportsToday': ('radiology_orders', 'reported_at', "status = 'reported'", false),
  'lettersToday': ('letters', 'created_at', '1 = 1', false),
  'sheetsToday': ('acc_sheets', 'day', '1 = 1', true),
  'casesToday': ('ins_cases', 'day', "deleted_at IS NULL AND status != 'ملغاة'", true),
};

Map<String, List<int>> metricSeries(Database db, Iterable<String> keys) => {
      for (final k in keys)
        if (_metricSources[k] case (final t, final c, final w, final local))
          k: dailyCounts(db, t, c, where: w, localDay: local),
    };
