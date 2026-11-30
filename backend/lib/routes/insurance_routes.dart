import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/approvals.dart';
import '../utils/insurance.dart';
import '../utils/notify.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// Who works the insurance section: the insurance clerk, and Admin.
const insuranceRoles = ['Admin', 'Insurance'];

/// Who sees a patient's insurance cases on the patient record (read only).
const insuranceViewRoles = ['Admin', 'Insurance', 'Reception', 'Billing'];

/// The settings the insurance clerk may change; the rest are Admin's.
const insClerkSettings = ['paperW', 'paperH', 'fontSize', 'copies'];

/// Health insurance (1.13.0), see utils/insurance.dart.
///   GET  /api/insurance/settings              receipt, directorate %, WhatsApp text
///   PUT  /api/insurance/settings              Admin; the clerk: receipt size, font, copies
///   GET  /api/insurance/catalog               the operation price list
///   PUT  /api/insurance/catalog               { name, total, labFee } add or change
///   POST /api/insurance/catalog/delete        { name }
///   GET  /api/insurance/cases                 q, from, to, status, doctor, operation, pid, limit
///   GET  /api/insurance/cases/next            the number the next case will get
///   GET  /api/insurance/cases/:n
///   POST /api/insurance/cases                 new case (the server gives the number)
///   PUT  /api/insurance/cases/:n              edit (before/after logged)
///   POST /api/insurance/cases/:n/status       { status }
///   (1.17.0: the clerk's changes of amounts, cancelling and the price
///   list wait for Admin's approval, see utils/approvals.dart)
///   POST /api/insurance/cases/:n/whatsapp     the message was opened (not sent by us)
///   POST /api/insurance/cases/:n/printed
///   POST /api/insurance/cases/:n/delete       (Admin) → the trash
///   GET  /api/insurance/trash                 (Admin)
///   POST /api/insurance/trash/:n/restore      (Admin)
///   GET  /api/insurance/home                  today, this month, 14 days, top 5, recent, alerts
///   GET  /api/insurance/report                from, to → totals and groups (cancelled left out;
///                                             1.18.0: excludeCancelled=0 keeps them; byStatus)
///   GET  /api/insurance/suggest               doctors, operations, names; ?name= the last case of that name
///   GET  /api/insurance/check                 (Admin) cases whose amounts don't add up, with fixes
///   POST /api/insurance/check/apply           (Admin) { numbers } or { all: true }
///   POST /api/insurance/check/undo            (Admin) every applied fix back
///   GET  /api/insurance/patient/:pid          a patient's cases (Admin, Insurance, Reception, Billing)
///   GET  /api/insurance/unregistered?q=       1.16.0: cases not registered as a patient yet, for the
///                                             registration form (Admin, Insurance, Reception)
///   GET  /api/insurance/log                   (Admin)
///   POST /api/insurance/import                (Admin) { data, dryRun, withSettings }
Router insuranceRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, [List<String> roles = insuranceRoles]) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  Response? adminOnly(Request r) => allow(r, const ['Admin']);

  Future<Map> body(Request r) async {
    final raw = await r.readAsString();
    if (raw.trim().isEmpty) return const {};
    final v = jsonDecode(raw);
    return v is Map ? v : const {};
  }

  void log(String user, String action, {int? number, Object? before, Object? after}) =>
      db.execute('INSERT INTO ins_log (username, action, number, before, after) VALUES (?, ?, ?, ?, ?);', [
        user, action, number, before == null ? null : jsonEncode(before), after == null ? null : jsonEncode(after)
      ]);

  String today() {
    final d = DateTime.now();
    return '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
  }

  String? day(Object? v) {
    final s = insDigits(v).trim();
    if (s.isEmpty) return null;
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(s);
    if (m == null) return null;
    final t = DateTime.tryParse('${m[1]}-${m[2]!.padLeft(2, '0')}-${m[3]!.padLeft(2, '0')}');
    return t == null ? null : '${t.year}-${'${t.month}'.padLeft(2, '0')}-${'${t.day}'.padLeft(2, '0')}';
  }

  num? n2(Object? v) => v == null ? null : (v as num);

  Map<String, dynamic> caseJson(Row r) => {
        'number': r['number'],
        'date': r['day'],
        'healthNo': r['health_no'],
        'pid': r['pid'],
        'name': r['patient'],
        'insured': r['insured'],
        'phone': r['phone'],
        'doctor': r['doctor'],
        'operation': r['operation'],
        'status': r['status'],
        'total': r['total'],
        'dirPct': n2(r['dir_pct']),
        'dirShare': r['dir_share'],
        'patientShare': r['patient_share'],
        'labFee': n2(r['lab_fee']),
        'notes': r['notes'],
        'needsReview': insNeedsReview({
          'status': r['status'],
          'total': r['total'],
          'dirShare': r['dir_share'],
          'patientShare': r['patient_share'],
        }),
        'fixed': r['before_fix'] != null,
        'waAt': r['wa_at'],
        'printedAt': r['printed_at'],
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'updatedBy': r['updated_by'],
        'updatedAt': r['updated_at'],
        if (r['source'] != null) 'source': r['source'],
        if (r['deleted_at'] != null) ...{'deletedAt': r['deleted_at'], 'deletedBy': r['deleted_by']},
        // 1.17.0: a change of its amounts waiting for Admin.
        if (pendingChangeFor(db, 'ins_case:${r['number']}') case final p?)
          'pendingChange': {
            'id': p['id'],
            'kind': p['kind'],
            'requestedBy': p['requested_by'],
            'requestedAt': p['requested_at'],
          },
      };

  Row? find(int number, {bool trash = false}) => db.select(
      'SELECT * FROM ins_cases WHERE number = ? AND deleted_at IS ${trash ? 'NOT ' : ''}NULL;', [number]).firstOrNull;

  /// The case's fields from a request body, checked; (error, fields).
  (Response?, Map<String, Object?>) read(Map b) {
    String s(String k, [int max = 200]) {
      final v = '${b[k] ?? ''}'.trim();
      return v.length > max ? v.substring(0, max) : v;
    }

    final date = s('date').isEmpty ? today() : day(s('date'));
    if (date == null) return (badRequest('Invalid date', code: 'invalid_date'), const {});
    final status = s('status').isEmpty ? insStatuses.first : s('status');
    if (!insStatuses.contains(status)) return (badRequest('Unknown status', code: 'invalid_input'), const {});
    final total = insNum(b['total']);
    final pct = b['dirPct'] == null || '${b['dirPct']}'.trim().isEmpty ? insSettings(db).dirPct : insNum(b['dirPct']);
    if (pct < 0 || pct > 100 || total < 0) return (badRequest('Invalid amount', code: 'invalid_input'), const {});
    final lab = b['labFee'] == null || '${b['labFee']}'.trim().isEmpty ? null : insNum(b['labFee']);
    final sh = insShares(total, pct);
    final pidIn = s('pid', 40);
    final pid = pidIn.isEmpty || db.select('SELECT 1 FROM patients WHERE pid = ?;', [pidIn]).isEmpty ? null : pidIn;
    final f = <String, Object?>{
      'day': date,
      'health_no': insDigits(s('healthNo', 40)),
      'pid': pid,
      'patient': s('name'),
      'insured': s('insured'),
      'phone': insDigits(s('phone', 40)),
      'doctor': s('doctor', 120),
      'operation': s('operation'),
      'status': status,
      'total': total,
      'dir_pct': pct,
      'dir_share': sh.dir,
      'patient_share': sh.patient,
      'lab_fee': lab,
      'notes': s('notes', 500),
    };
    final missing = [if ((f['patient'] as String).isEmpty) 'name', if (total <= 0) 'total'];
    if (missing.isNotEmpty) {
      return (badRequest('Fill in: ${missing.join(', ')}', code: 'ins_fields_required', params: {'fields': missing}), f);
    }
    return (null, f);
  }

  /// Billing hears when a case is approved or cancelled.
  void statusChanged(String actor, Map before, String status) {
    if (before['status'] == status) return;
    final type = status == insApproved
        ? 'insurance_approved'
        : status == insCancelled
            ? 'insurance_cancelled'
            : null;
    if (type == null) return;
    notifyRoles(db, type,
        actor: actor,
        pid: before['pid'] as String?,
        ref: '${before['number']}:$status:${DateTime.now().millisecondsSinceEpoch}',
        params: {'number': before['number'], 'name': before['patient']});
  }

  // ---------------------------------------------------------- settings

  router.get('/settings', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(insSettings(db).toJson()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    if (user.role != 'Admin' && b.keys.any((k) => !insClerkSettings.contains(k))) return forbidden();
    final old = insSettings(db);
    final s = InsSettings.fromJson({...old.toJson(), ...b});
    saveInsSettings(db, s);
    log(user.username, 'settings', before: old.toJson(), after: s.toJson());
    return Response.ok(jsonEncode(s.toJson()), headers: _json);
  });

  // ----------------------------------------------------------- catalog

  List<Map<String, Object?>> catalog() => [
        for (final r in db.select('SELECT * FROM ins_catalog ORDER BY name;'))
          {'name': r['name'], 'total': r['total'], 'labFee': r['lab_fee']}
      ];

  router.get('/catalog', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(catalog()), headers: _json);
  });

  router.put('/catalog', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final b = await body(request);
    final name = '${b['name'] ?? ''}'.trim();
    if (name.isEmpty || name.length > 200) {
      return badRequest('Fill in: name', code: 'ins_fields_required', params: {'fields': ['name']});
    }
    final lab = b['labFee'] == null || '${b['labFee']}'.trim().isEmpty ? null : insNum(b['labFee']);
    db.execute(
        'INSERT INTO ins_catalog (name, total, lab_fee) VALUES (?, ?, ?) '
        'ON CONFLICT(name) DO UPDATE SET total = excluded.total, lab_fee = excluded.lab_fee;',
        [name, insNum(b['total']), lab]);
    log(userOf(request)!.username, 'catalog', after: {'name': name, 'total': insNum(b['total']), 'labFee': lab});
    return Response.ok(jsonEncode(catalog()), headers: _json);
  });

  router.post('/catalog/delete', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final name = '${(await body(request))['name'] ?? ''}'.trim();
    db.execute('DELETE FROM ins_catalog WHERE name = ?;', [name]);
    log(userOf(request)!.username, 'catalog_delete', before: {'name': name});
    return Response.ok(jsonEncode(catalog()), headers: _json);
  });

  // ------------------------------------------------------------- cases

  /// The WHERE for a list: live cases matching the query's filters.
  (String, List<Object?>) filters(Map<String, String> q) {
    final where = ['deleted_at IS NULL'];
    final args = <Object?>[];
    void add(String sql, Object? v) {
      where.add(sql);
      args.add(v);
    }

    final from = day(q['from']), to = day(q['to']);
    if (from != null) add('day >= ?', from);
    if (to != null) add('day <= ?', to);
    if (q['status']?.isNotEmpty ?? false) add('status = ?', q['status']);
    if (q['doctor']?.trim().isNotEmpty ?? false) add('TRIM(doctor) = ?', q['doctor']!.trim());
    if (q['operation']?.trim().isNotEmpty ?? false) add('TRIM(operation) = ?', q['operation']!.trim());
    if (q['pid']?.isNotEmpty ?? false) add('pid = ?', q['pid']);
    final text = insDigits(q['q'] ?? '').trim().toLowerCase();
    if (text.isNotEmpty) {
      final like = '%${text.replaceAll('%', '').replaceAll('_', '')}%';
      where.add('(CAST(number AS TEXT) LIKE ? OR LOWER(patient) LIKE ? OR health_no LIKE ? OR phone LIKE ? '
          'OR LOWER(doctor) LIKE ? OR LOWER(operation) LIKE ? OR LOWER(insured) LIKE ?)');
      args.addAll(List.filled(7, like));
    }
    return (where.join(' AND '), args);
  }

  /// Count and money of [where], cancelled cases left out of the sums.
  Map<String, Object?> totals(String where, List<Object?> args) {
    final r = db.select('''
      SELECT COUNT(*) AS all_n,
        SUM(CASE WHEN status != '$insCancelled' THEN 1 ELSE 0 END) AS n,
        SUM(CASE WHEN status != '$insCancelled' THEN total ELSE 0 END) AS total,
        SUM(CASE WHEN status != '$insCancelled' THEN dir_share ELSE 0 END) AS dir,
        SUM(CASE WHEN status != '$insCancelled' THEN patient_share ELSE 0 END) AS pat,
        SUM(CASE WHEN status != '$insCancelled' THEN COALESCE(lab_fee, 0) ELSE 0 END) AS lab
      FROM ins_cases WHERE $where;
    ''', args).first;
    final all = r['all_n'] as int? ?? 0, live = r['n'] as int? ?? 0;
    return {
      'count': live,
      'cancelled': all - live,
      'total': r['total'] ?? 0,
      'dirShare': r['dir'] ?? 0,
      'patientShare': r['pat'] ?? 0,
      'labFee': r['lab'] ?? 0,
    };
  }

  const sorts = {
    'number': 'number', 'date': 'day', 'name': 'patient', 'doctor': 'doctor', 'operation': 'operation',
    'total': 'total', 'dirShare': 'dir_share', 'patientShare': 'patient_share', 'labFee': 'lab_fee', 'status': 'status',
  };

  router.get('/cases', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final (where, args) = filters(q);
    final limit = (int.tryParse(q['limit'] ?? '') ?? 100).clamp(1, 5000);
    final col = sorts[q['sort']] ?? 'day';
    final dir = q['dir'] == 'asc' ? 'ASC' : 'DESC';
    final rows = db.select(
        'SELECT * FROM ins_cases WHERE $where ORDER BY $col $dir, number ${q['dir'] == 'asc' ? 'ASC' : 'DESC'} LIMIT ?;',
        [...args, limit]);
    final t = totals(where, args);
    return Response.ok(
        jsonEncode({
          'cases': [for (final r in rows) caseJson(r)],
          'matched': (t['count'] as int) + (t['cancelled'] as int),
          'totals': t,
        }),
        headers: _json);
  });

  router.get('/cases/next', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode({'number': insNextNumber(db)}), headers: _json);
  });

  router.get('/cases/<n>', (Request request, String n) {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = find(int.tryParse(n) ?? -1);
    if (r == null) return notFound('Case not found', code: 'ins_case_not_found');
    return Response.ok(jsonEncode(caseJson(r)), headers: _json);
  });

  router.post('/cases', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final (err, f) = read(await body(request));
    if (err != null) return err;
    late int number;
    db.execute('BEGIN IMMEDIATE;');
    try {
      number = insNextNumber(db);
      final cols = ['number', ...f.keys, 'created_by'];
      db.execute('INSERT INTO ins_cases (${cols.join(', ')}) VALUES (${List.filled(cols.length, '?').join(', ')});',
          [number, ...f.values, user.username]);
      insMarkNumber(db, number);
      log(user.username, 'create', number: number, after: f);
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
    final row = find(number)!;
    if (f['status'] != insStatuses.first) {
      statusChanged(user.username, {...row, 'status': insStatuses.first}, f['status'] as String);
    }
    return Response(201, body: jsonEncode(caseJson(row)), headers: _json);
  });

  router.put('/cases/<n>', (Request request, String n) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final row = find(int.tryParse(n) ?? -1);
    if (row == null) return notFound('Case not found', code: 'ins_case_not_found');
    final (err, f) = read(await body(request));
    if (err != null) return err;
    final before = caseJson(row);
    db.execute(
        'UPDATE ins_cases SET ${f.keys.map((k) => '$k = ?').join(', ')}, before_fix = NULL, '
        "updated_by = ?, updated_at = datetime('now') WHERE id = ?;",
        [...f.values, user.username, row['id']]);
    final after = find(row['number'] as int)!;
    log(user.username, 'edit', number: row['number'] as int, before: before, after: caseJson(after));
    statusChanged(user.username, row, f['status'] as String);
    return Response.ok(jsonEncode(caseJson(after)), headers: _json);
  });

  router.post('/cases/<n>/status', (Request request, String n) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final row = find(int.tryParse(n) ?? -1);
    if (row == null) return notFound('Case not found', code: 'ins_case_not_found');
    final status = '${(await body(request))['status'] ?? ''}';
    if (!insStatuses.contains(status)) return badRequest('Unknown status', code: 'invalid_input');
    db.execute("UPDATE ins_cases SET status = ?, updated_by = ?, updated_at = datetime('now') WHERE id = ?;",
        [status, user.username, row['id']]);
    log(user.username, 'status', number: row['number'] as int, before: {'status': row['status']}, after: {'status': status});
    statusChanged(user.username, row, status);
    return Response.ok(jsonEncode(caseJson(find(row['number'] as int)!)), headers: _json);
  });

  for (final (path, col) in const [('whatsapp', 'wa_at'), ('printed', 'printed_at')]) {
    router.post('/cases/<n>/$path', (Request request, String n) {
      final denied = allow(request);
      if (denied != null) return denied;
      final row = find(int.tryParse(n) ?? -1);
      if (row == null) return notFound('Case not found', code: 'ins_case_not_found');
      db.execute("UPDATE ins_cases SET $col = datetime('now') WHERE id = ?;", [row['id']]);
      log(userOf(request)!.username, path, number: row['number'] as int);
      return Response.ok(jsonEncode(caseJson(find(row['number'] as int)!)), headers: _json);
    });
  }

  router.post('/cases/<n>/delete', (Request request, String n) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final row = find(int.tryParse(n) ?? -1);
    if (row == null) return notFound('Case not found', code: 'ins_case_not_found');
    db.execute("UPDATE ins_cases SET deleted_at = datetime('now'), deleted_by = ? WHERE id = ?;", [user.username, row['id']]);
    log(user.username, 'delete', number: row['number'] as int, before: caseJson(row));
    return Response.ok(jsonEncode({'ok': true}), headers: _json);
  });

  router.get('/trash', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    return Response.ok(
        jsonEncode([
          for (final r in db.select('SELECT * FROM ins_cases WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC;'))
            caseJson(r)
        ]),
        headers: _json);
  });

  router.post('/trash/<n>/restore', (Request request, String n) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final row = find(int.tryParse(n) ?? -1, trash: true);
    if (row == null) return notFound('Case not found', code: 'ins_case_not_found');
    db.execute('UPDATE ins_cases SET deleted_at = NULL, deleted_by = NULL WHERE id = ?;', [row['id']]);
    log(userOf(request)!.username, 'restore', number: row['number'] as int);
    return Response.ok(jsonEncode(caseJson(find(row['number'] as int)!)), headers: _json);
  });

  // -------------------------------------------------- home and reports

  List<Map<String, Object?>> top(String col, String from, String to) => [
        for (final r in db.select('''
          SELECT TRIM($col) AS k, COUNT(*) AS n FROM ins_cases
          WHERE deleted_at IS NULL AND status != '$insCancelled' AND day >= ? AND day <= ? AND TRIM($col) != ''
          GROUP BY TRIM($col) ORDER BY n DESC, k LIMIT 5;
        ''', [from, to]))
          {'name': r['k'], 'count': r['n']}
      ];

  router.get('/home', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final t = today();
    final monthStart = '${t.substring(0, 7)}-01';
    final now = DateTime.parse(t);
    final days = [
      for (var i = 13; i >= 0; i--)
        () {
          final d = now.subtract(Duration(days: i));
          return '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
        }()
    ];
    final counts = {
      for (final r in db.select('''
        SELECT day, COUNT(*) AS n FROM ins_cases
        WHERE deleted_at IS NULL AND status != '$insCancelled' AND day >= ? AND day <= ? GROUP BY day;
      ''', [days.first, days.last]))
        r['day'] as String: r['n'] as int
    };
    final noWhatsapp = db.select('''
      SELECT COUNT(*) AS n FROM ins_cases WHERE deleted_at IS NULL AND status != '$insCancelled'
        AND day = ? AND phone != '' AND wa_at IS NULL;
    ''', [t]).first['n'] as int;
    final isAdmin = userOf(request)!.role == 'Admin';
    final review = isAdmin
        ? db
            .select('SELECT status, total, dir_share, patient_share FROM ins_cases WHERE deleted_at IS NULL;')
            .where((r) => insNeedsReview(
                {'status': r['status'], 'total': r['total'], 'dirShare': r['dir_share'], 'patientShare': r['patient_share']}))
            .length
        : 0;
    return Response.ok(
        jsonEncode({
          'today': totals('deleted_at IS NULL AND day = ?', [t]),
          'month': totals('deleted_at IS NULL AND day >= ? AND day <= ?', [monthStart, t]),
          'days': [for (final d in days) {'date': d, 'count': counts[d] ?? 0}],
          'topDoctors': top('doctor', monthStart, t),
          'topOperations': top('operation', monthStart, t),
          'recent': [
            for (final r in db.select('SELECT * FROM ins_cases WHERE deleted_at IS NULL ORDER BY number DESC LIMIT 6;'))
              caseJson(r)
          ],
          'alerts': {'noWhatsapp': noWhatsapp, if (isAdmin) 'needsReview': review},
        }),
        headers: _json);
  });

  router.get('/report', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final (where, args) = filters(q);
    // 1.18.0: the program's "exclude cancelled" box; on by default as before.
    final live = q['excludeCancelled'] == '0' ? '' : " AND status != '$insCancelled'";
    List<Map<String, Object?>> group(String col) => [
          for (final r in db.select('''
            SELECT COALESCE(NULLIF(TRIM($col), ''), '') AS k, COUNT(*) AS n, SUM(total) AS total,
              SUM(dir_share) AS dir, SUM(patient_share) AS pat, SUM(COALESCE(lab_fee, 0)) AS lab
            FROM ins_cases WHERE $where$live
            GROUP BY k ORDER BY ${col == 'day' ? 'k DESC' : 'total DESC, k'};
          ''', args))
            {
              'key': r['k'],
              'count': r['n'],
              'total': r['total'] ?? 0,
              'dirShare': r['dir'] ?? 0,
              'patientShare': r['pat'] ?? 0,
              'labFee': r['lab'] ?? 0,
            }
        ];
    return Response.ok(
        jsonEncode({
          'totals': totals(where, args),
          'byDay': group('day'),
          'byDoctor': group('doctor'),
          'byOperation': group('operation'),
          'byUser': group('created_by'),
          'byStatus': group('status'),
        }),
        headers: _json);
  });

  router.get('/suggest', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    List<String> distinct(String col) => [
          for (final r in db.select(
              "SELECT DISTINCT TRIM($col) AS v FROM ins_cases WHERE deleted_at IS NULL AND TRIM($col) != '' ORDER BY v LIMIT 2000;"))
            r['v'] as String
        ];
    final name = request.url.queryParameters['name']?.trim() ?? '';
    final op = request.url.queryParameters['operation']?.trim() ?? '';
    final prev = name.isEmpty
        ? null
        : db.select('SELECT * FROM ins_cases WHERE deleted_at IS NULL AND TRIM(patient) = ? ORDER BY number DESC LIMIT 1;',
            [name]).firstOrNull;
    final lastOp = op.isEmpty
        ? null
        : db.select(
            'SELECT total, lab_fee FROM ins_cases WHERE deleted_at IS NULL AND TRIM(operation) = ? AND total > 0 '
            'ORDER BY number DESC LIMIT 1;',
            [op]).firstOrNull;
    return Response.ok(
        jsonEncode({
          'doctors': distinct('doctor'),
          'operations': {...distinct('operation'), for (final c in catalog()) c['name'] as String}.toList()..sort(),
          'names': distinct('patient'),
          if (prev != null) 'previous': caseJson(prev),
          if (lastOp != null) 'lastForOperation': {'total': lastOp['total'], 'labFee': lastOp['lab_fee']},
        }),
        headers: _json);
  });

  // ------------------------------------------------------- amount check

  router.get('/check', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final pct = insSettings(db).dirPct;
    final list = [
      for (final r in db.select('SELECT * FROM ins_cases WHERE deleted_at IS NULL ORDER BY number;'))
        if (caseJson(r) case final c when c['needsReview'] == true) {'case': c, 'fix': insSuggestFix(c, pct)}
    ];
    return Response.ok(
        jsonEncode({
          'cases': list,
          'fixable': list.where((e) => e['fix'] != null).length,
          'undoable': db.select('SELECT COUNT(*) AS n FROM ins_cases WHERE before_fix IS NOT NULL;').first['n'],
        }),
        headers: _json);
  });

  router.post('/check/apply', (Request request) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final want = {for (final x in (b['numbers'] as List? ?? const [])) insNum(x).toInt()};
    final all = b['all'] == true;
    final pct = insSettings(db).dirPct;
    var fixed = 0;
    db.execute('BEGIN;');
    try {
      for (final r in db.select('SELECT * FROM ins_cases WHERE deleted_at IS NULL;')) {
        if (!all && !want.contains(r['number'])) continue;
        final c = caseJson(r);
        if (c['needsReview'] != true) continue;
        final fix = insSuggestFix(c, pct);
        if (fix == null) continue;
        final keep = {'dirPct': c['dirPct'], 'dirShare': c['dirShare'], 'patientShare': c['patientShare']};
        db.execute(
            'UPDATE ins_cases SET dir_pct = ?, dir_share = ?, patient_share = ?, '
            "before_fix = COALESCE(before_fix, ?), updated_by = ?, updated_at = datetime('now') WHERE id = ?;",
            [fix['dirPct'], fix['dirShare'], fix['patientShare'], jsonEncode(keep), user.username, r['id']]);
        log(user.username, 'fix', number: r['number'] as int, before: keep, after: fix);
        fixed++;
      }
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
    return Response.ok(jsonEncode({'fixed': fixed}), headers: _json);
  });

  router.post('/check/undo', (Request request) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final want = {for (final x in (b['numbers'] as List? ?? const [])) insNum(x).toInt()};
    var undone = 0;
    db.execute('BEGIN;');
    try {
      for (final r in db.select('SELECT * FROM ins_cases WHERE before_fix IS NOT NULL;')) {
        if (want.isNotEmpty && !want.contains(r['number'])) continue;
        final k = jsonDecode(r['before_fix'] as String) as Map;
        db.execute(
            'UPDATE ins_cases SET dir_pct = ?, dir_share = ?, patient_share = ?, before_fix = NULL, '
            "updated_by = ?, updated_at = datetime('now') WHERE id = ?;",
            [k['dirPct'], k['dirShare'] ?? 0, k['patientShare'] ?? 0, user.username, r['id']]);
        log(user.username, 'fix_undo', number: r['number'] as int, after: k);
        undone++;
      }
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
    return Response.ok(jsonEncode({'undone': undone}), headers: _json);
  });

  // ------------------------------------------------------- the patient

  router.get('/unregistered', (Request request) {
    final denied = allow(request, const ['Admin', 'Insurance', 'Reception']);
    if (denied != null) return denied;
    final q = insDigits(request.url.queryParameters['q'] ?? '').trim();
    final like = '%$q%';
    final rows = db.select('''
      SELECT * FROM ins_cases
      WHERE deleted_at IS NULL AND (pid IS NULL OR pid = '') AND status != ?
        AND (? = '' OR patient LIKE ? OR health_no LIKE ? OR CAST(number AS TEXT) LIKE ? OR phone LIKE ?)
      ORDER BY day DESC, number DESC LIMIT 30;
    ''', [insCancelled, q, like, like, like, like]);
    return Response.ok(
        jsonEncode([
          for (final r in rows)
            {
              for (final e in caseJson(r).entries)
                if (const ['number', 'date', 'healthNo', 'name', 'insured', 'phone', 'doctor', 'operation', 'status',
                  'total', 'dirPct', 'dirShare', 'patientShare'].contains(e.key))
                  e.key: e.value
            }
        ]),
        headers: _json);
  });

  router.get('/patient/<pid>', (Request request, String pid) {
    final denied = allow(request, insuranceViewRoles);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM ins_cases WHERE deleted_at IS NULL AND pid = ? ORDER BY number DESC;', [pid]);
    return Response.ok(
        jsonEncode([
          for (final r in rows)
            {
              for (final e in caseJson(r).entries)
                if (const ['number', 'date', 'status', 'operation', 'doctor', 'total', 'dirPct', 'dirShare', 'patientShare', 'labFee', 'insured']
                    .contains(e.key))
                  e.key: e.value
            }
        ]),
        headers: _json);
  });

  router.get('/log', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    return Response.ok(
        jsonEncode([
          for (final r in db.select('SELECT * FROM ins_log ORDER BY id DESC LIMIT 300;'))
            {
              'at': r['at'],
              'username': r['username'],
              'action': r['action'],
              'number': r['number'],
              'before': r['before'] == null ? null : jsonDecode(r['before'] as String),
              'after': r['after'] == null ? null : jsonDecode(r['after'] as String),
            }
        ]),
        headers: _json);
  });

  // ------------------------------------------------------------ import

  router.post('/import', (Request request) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final data = b['data'];
    if (data is! Map || data['patients'] is! List) {
      return badRequest('This is not the insurance program\'s data file', code: 'ins_import_invalid');
    }
    final result = importDaman(db, data, dryRun: b['dryRun'] != false, withSettings: b['withSettings'] == true, by: user.username);
    if (b['dryRun'] == false) log(user.username, 'import', after: result);
    return Response.ok(jsonEncode(result), headers: _json);
  });

  return router;
}

/// Imports the insurance program's data file (daman-data.json): its
/// cases, its price list and, if asked, its settings. Never its users,
/// passwords or audit. A case whose number is already here is skipped;
/// the number series then goes on after the highest number in the file
/// (its trash included, so a deleted number is not given again).
/// The patient is linked when exactly one record has the same name and
/// phone; otherwise the name stays as typed.
Map<String, dynamic> importDaman(Database db, Map data,
    {required bool dryRun, required bool withSettings, required String by}) {
  final have = {for (final r in db.select('SELECT number FROM ins_cases;')) r['number'] as int};
  final cases = <Map>[];
  var invalid = 0, existing = 0, linked = 0, highest = 0;
  final seen = <int>{};
  String? from, to;
  for (final p in data['patients'] as List) {
    if (p is! Map) {
      invalid++;
      continue;
    }
    final n = insNum(p['id']).toInt();
    final name = '${p['name'] ?? ''}'.trim();
    if (n <= 0 || name.isEmpty) {
      invalid++;
      continue;
    }
    if (n > highest) highest = n;
    if (have.contains(n) || !seen.add(n)) {
      existing++;
      continue;
    }
    cases.add(p);
    final d = '${p['date'] ?? ''}';
    if (d.length >= 10) {
      final day = d.substring(0, 10);
      if (from == null || day.compareTo(from) < 0) from = day;
      if (to == null || day.compareTo(to) > 0) to = day;
    }
  }
  for (final t in (data['trash'] as List? ?? const [])) {
    final n = t is Map && t['rec'] is Map ? insNum((t['rec'] as Map)['id']).toInt() : 0;
    if (n > highest) highest = n;
  }
  final catalog = [
    for (final c in (data['catalog'] as List? ?? const []))
      if (c is Map && '${c['name'] ?? ''}'.trim().isNotEmpty) c
  ];
  final newCatalog = [
    for (final c in catalog)
      if (db.select('SELECT 1 FROM ins_catalog WHERE name = ?;', ['${c['name']}'.trim()]).isEmpty) c
  ];

  String? pidFor(Map p) {
    final phone = insDigits(p['phone']).replaceAll(RegExp(r'\D'), '');
    if (phone.isEmpty) return null;
    final rows = [
      for (final r in db.select('SELECT pid, phone FROM patients WHERE TRIM(p_name) = ?;', ['${p['name']}'.trim()]))
        if (insDigits(r['phone']).replaceAll(RegExp(r'\D'), '') == phone) r['pid'] as String
    ];
    return rows.length == 1 ? rows.single : null;
  }

  String? stamp(Object? iso) {
    final t = DateTime.tryParse('${iso ?? ''}');
    if (t == null) return null;
    final u = t.toUtc();
    String two(int v) => '$v'.padLeft(2, '0');
    return '${u.year}-${two(u.month)}-${two(u.day)} ${two(u.hour)}:${two(u.minute)}:${two(u.second)}';
  }

  final hasSettings = data['settings'] is Map;
  if (!dryRun) {
    db.execute('BEGIN;');
    try {
      for (final p in cases) {
        final pid = pidFor(p);
        if (pid != null) linked++;
        final status = insStatuses.contains(p['status']) ? p['status'] as String : insStatuses.first;
        final date = '${p['date'] ?? ''}';
        final day = RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(date) ? date.substring(0, 10) : '';
        final lab = p['labFee'] == null || '${p['labFee']}'.trim().isEmpty ? null : insNum(p['labFee']);
        final pct = p['dirPct'] == null || '${p['dirPct']}'.trim().isEmpty ? null : insNum(p['dirPct']);
        String s(String k) => '${p[k] ?? ''}'.trim();
        db.execute('''
          INSERT INTO ins_cases (number, day, health_no, pid, patient, insured, phone, doctor, operation, status,
            total, dir_pct, dir_share, patient_share, lab_fee, notes, wa_at, printed_at, source, created_by, created_at,
            updated_by, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'daman', ?, COALESCE(?, datetime('now')), ?, ?);
        ''', [
          insNum(p['id']).toInt(), day, insDigits(s('healthNo')), pid, s('name'), s('insured'), insDigits(s('phone')),
          s('doctor'), s('operation'), status, insNum(p['total']), pct, insNum(p['dirShare']), insNum(p['patientShare']),
          lab, s('notes'), stamp(p['waAt']), stamp(p['printedAt']), s('user').isEmpty ? by : s('user'),
          stamp(p['createdAt']), p['updatedBy'] == null ? null : s('updatedBy'), stamp(p['updatedAt']),
        ]);
      }
      for (final c in newCatalog) {
        final lab = c['labFee'] == null || '${c['labFee']}'.trim().isEmpty ? null : insNum(c['labFee']);
        db.execute('INSERT OR IGNORE INTO ins_catalog (name, total, lab_fee) VALUES (?, ?, ?);',
            ['${c['name']}'.trim(), insNum(c['total']), lab]);
      }
      if (highest > 0) insMarkNumber(db, highest);
      if (withSettings && hasSettings) {
        final s = data['settings'] as Map;
        saveInsSettings(
            db,
            InsSettings.fromJson({
              ...insSettings(db).toJson(),
              for (final k in const ['hospital', 'receiptTitle', 'dirPct', 'paperW', 'paperH', 'fontSize', 'copies', 'waTemplate'])
                if (s[k] != null) k: s[k],
            }));
      }
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
  } else {
    for (final p in cases) {
      if (pidFor(p) != null) linked++;
    }
  }
  return {
    'dryRun': dryRun,
    'cases': (data['patients'] as List).length,
    'toImport': dryRun ? cases.length : 0,
    'imported': dryRun ? 0 : cases.length,
    'existing': existing,
    'invalid': invalid,
    'linked': linked,
    'catalog': newCatalog.length,
    'dateFrom': from,
    'dateTo': to,
    'nextNumber': dryRun ? (highest >= insNextNumber(db) ? highest + 1 : insNextNumber(db)) : insNextNumber(db),
    'hasSettings': hasSettings,
    'settingsImported': !dryRun && withSettings && hasSettings,
    'needsReview': cases.where(insNeedsReview).length,
  };
}
