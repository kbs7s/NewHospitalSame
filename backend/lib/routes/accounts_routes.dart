import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/accounts.dart';
import '../utils/sessions.dart';
import '../db.dart' show sqliteUtc;

const _json = {'content-type': 'application/json'};

/// Who uses the Accounts module: the Accountant, and Admin.
const accountsRoles = ['Admin', 'Accountant'];

/// The Accounts module (1.12.0), see utils/accounts.dart.
///   GET  /api/accounts/settings                labels, materials, default %
///   PUT  /api/accounts/settings                (Admin, Accountant)
///   GET  /api/accounts/sheets/:kind            list (filters: any field, from, to)
///   GET  /api/accounts/sheets/:kind/next       the next serial
///   GET  /api/accounts/sheets/:kind/:number
///   POST /api/accounts/sheets/:kind            new sheet (number optional; taken → 409)
///   PUT  /api/accounts/sheets/:kind/:number    edit (before/after logged)
///   POST /api/accounts/sheets/:kind/:number/delete  { reason } (Admin)
///   GET  /api/accounts/suggest                 earlier values for autocomplete
///   GET  /api/accounts/prefill/:pid            from the patient and their OR booking
///   GET  /api/accounts/log                     (Admin)
///   GET  /api/accounts/invoices                1.16.0: every invoice, read only, with filters —
///        from, to (local days), doctor, q (name), number, status (paid|partial|unpaid|cancelled),
///        ptype (Insurance|Regular|Catheterization|outside), operation, insurerId, limit, offset —
///        the totals of all that match and the choices for the filters
///   POST /api/accounts/import                  (Admin) { data, dryRun }
Router accountsRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, [List<String> roles = accountsRoles]) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  Future<Map> body(Request r) async {
    final raw = await r.readAsString();
    return raw.trim().isEmpty ? const {} : jsonDecode(raw) as Map;
  }

  void log(String user, String action, {String? kind, int? number, Object? before, Object? after, String? reason}) =>
      db.execute('INSERT INTO acc_log (username, action, kind, number, before, after, reason) VALUES (?, ?, ?, ?, ?, ?, ?);', [
        user, action, kind, number, before == null ? null : jsonEncode(before), after == null ? null : jsonEncode(after), reason
      ]);

  Map<String, dynamic> sheetJson(Row r) {
    final d = (jsonDecode(r['data'] as String) as Map).cast<String, dynamic>();
    final kind = r['kind'] as String;
    return {
      ...d,
      'kind': kind,
      'number': r['number'],
      'pid': r['pid'],
      'total': sheetTotal(kind, d),
      if (kind == 'ops') ...opsCalc(d['amounts'] as Map? ?? const {}, d['perc']),
      'createdBy': r['created_by'],
      'createdAt': r['created_at'],
      'updatedBy': r['updated_by'],
      'updatedAt': r['updated_at'],
      if (r['source'] != null) 'source': r['source'],
    };
  }

  Row? find(String kind, int number) =>
      db.select('SELECT * FROM acc_sheets WHERE kind = ? AND number = ?;', [kind, number]).firstOrNull;

  int nextNumber(String kind) =>
      ((db.select('SELECT MAX(number) AS n FROM acc_sheets WHERE kind = ?;', [kind]).first['n'] as int?) ?? 0) + 1;

  String? day(Object? v) {
    final s = '${v ?? ''}'.trim();
    if (s.isEmpty) return null;
    final t = DateTime.tryParse(s);
    return t == null ? null : '${t.year}-${'${t.month}'.padLeft(2, '0')}-${'${t.day}'.padLeft(2, '0')}';
  }

  /// The sheet's fields from a request body, checked; (error, data).
  (Response?, Map<String, dynamic>) read(String kind, Map b) {
    String s(String k, [int max = 200]) {
      final v = '${b[k] ?? ''}'.trim();
      return v.length > max ? v.substring(0, max) : v;
    }

    for (final k in ['date', 'din', 'dout', 'entryDate']) {
      if (s(k).isNotEmpty && day(s(k)) == null) return (badRequest('Invalid date', code: 'invalid_date'), const {});
    }
    final Map<String, dynamic> d;
    final List<String> missing;
    switch (kind) {
      case 'ops':
        final amounts = (b['amounts'] as Map?) ?? const {};
        d = {
          'date': day(s('date')) ?? '',
          'tableNo': s('tableNo', 40),
          'patient': s('patient'),
          'job': s('job', 100),
          'opName': s('opName'),
          'surgeon': s('surgeon', 120),
          'anesth': s('anesth', 120),
          'din': day(s('din')) ?? '',
          'dout': day(s('dout')) ?? '',
          'days': accNum(b['days']),
          'amounts': {for (final k in opsItems.keys) k: accNum(amounts[k])},
          'perc': b['perc'] == null ? accSettings(db).perc : accNum(b['perc']),
        };
        missing = [for (final k in ['patient', 'opName', 'surgeon']) if ((d[k] as String).isEmpty) k];
      case 'supp':
        d = {
          'date': day(s('date')) ?? '',
          'patient': s('patient'),
          'doc': s('doc', 120),
          'mob': s('mob', 40),
          'note': s('note', 500),
          'items': [
            for (final it in (b['items'] as List? ?? const []))
              if (it is Map && ('${it['name'] ?? ''}'.trim().isNotEmpty || accNum(it['price']) != 0))
                {'name': '${it['name'] ?? ''}'.trim(), 'price': accNum(it['price'])}
          ],
        };
        missing = [
          for (final k in ['patient', 'doc']) if ((d[k] as String).isEmpty) k,
          if (sheetTotal('supp', d) <= 0) 'items',
        ];
      default:
        final a = (b['amounts'] as List?) ?? const [];
        d = {
          'date': day(s('date')) ?? '',
          'entryDate': day(s('entryDate')) ?? '',
          'patient': s('patient'),
          'diag': s('diag'),
          'doc': s('doc', 120),
          'anesth': s('anesth', 120),
          'note': s('note', 500),
          'amounts': [for (var i = 0; i < 9; i++) i < a.length ? accNum(a[i]) : 0],
        };
        missing = [for (final k in ['patient', 'doc']) if ((d[k] as String).isEmpty) k];
    }
    if (missing.isNotEmpty) {
      return (badRequest('Fill in: ${missing.join(', ')}', code: 'acc_fields_required', params: {'fields': missing}), d);
    }
    return (null, d);
  }

  String? pidOf(Map b) {
    final pid = '${b['pid'] ?? ''}'.trim();
    if (pid.isEmpty) return null;
    return db.select('SELECT 1 FROM patients WHERE pid = ?;', [pid]).isEmpty ? null : pid;
  }

  Response? badKind(String kind) => accKinds.contains(kind) ? null : notFound('Unknown sheet kind', code: 'not_found');

  // ---------------------------------------------------------- settings

  router.get('/settings', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(accSettings(db).toJson()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final b = await body(request);
    final old = accSettings(db);
    final s = AccSettings.fromJson({...old.toJson(), ...b});
    if (s.perc < 0 || s.perc > 100) return badRequest('The percentage must be 0–100', code: 'invalid_input');
    saveAccSettings(db, s);
    log(userOf(request)!.username, 'settings', before: old.toJson(), after: s.toJson());
    return Response.ok(jsonEncode(s.toJson()), headers: _json);
  });

  // -------------------------------------------------------------- home

  // GET /api/accounts/home (1.17.0): the Accountant's dashboard — sheets
  // today, this week (from Saturday), this month and last month, in all;
  // per kind; the last 12 months; this month's amount, doctors and
  // writers; the latest sheets.
  router.get('/home', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final now = DateTime.now();
    String d(DateTime t) => '${t.year}-${'${t.month}'.padLeft(2, '0')}-${'${t.day}'.padLeft(2, '0')}';
    final today = DateTime(now.year, now.month, now.day);
    final week = today.subtract(Duration(days: (now.weekday + 1) % 7));
    final month = d(DateTime(now.year, now.month)).substring(0, 7);
    final lastMonth = d(DateTime(now.year, now.month - 1)).substring(0, 7);
    int count(String where, [List<Object?> args = const []]) =>
        db.select('SELECT COUNT(*) AS n FROM acc_sheets WHERE $where;', args).first['n'] as int;
    final thisMonth = [for (final r in db.select('SELECT * FROM acc_sheets WHERE day LIKE ?;', ['$month%'])) sheetJson(r)];
    Map<String, int> tally(Iterable<String> names) {
      final out = <String, int>{};
      for (final n in names.where((n) => n.trim().isNotEmpty)) {
        out[n.trim()] = (out[n.trim()] ?? 0) + 1;
      }
      return out;
    }

    List<Map<String, Object?>> ranked(Map<String, int> m, int limit) => [
          for (final e in (m.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(limit))
            {'name': e.key, 'count': e.value},
        ];
    return Response.ok(
        jsonEncode({
          'today': count('day = ?', [d(today)]),
          'week': count('day >= ? AND day <= ?', [d(week), d(today)]),
          'month': thisMonth.length,
          'lastMonth': count('day LIKE ?', ['$lastMonth%']),
          'all': count('1 = 1'),
          'monthAmount': thisMonth.fold<num>(0, (s, x) => s + (x['total'] as num? ?? 0)),
          'byKind': {
            for (final k in accKinds)
              k: {'all': count('kind = ?', [k]), 'month': thisMonth.where((x) => x['kind'] == k).length},
          },
          'months': [
            for (var i = 11; i >= 0; i--)
              () {
                final m = d(DateTime(now.year, now.month - i)).substring(0, 7);
                return {'month': m, 'count': count('day LIKE ?', ['$m%'])};
              }(),
          ],
          'topDoctors': ranked(tally([for (final x in thisMonth) '${x['surgeon'] ?? x['doc'] ?? ''}']), 6),
          'byUser': ranked(tally([for (final x in thisMonth) '${x['createdBy'] ?? ''}']), 8),
          'recent': [
            for (final r in db.select('SELECT * FROM acc_sheets ORDER BY created_at DESC, id DESC LIMIT 7;'))
              () {
                final x = sheetJson(r);
                return {
                  'kind': x['kind'],
                  'number': x['number'],
                  'date': x['date'],
                  'patient': x['patient'],
                  'total': x['total'],
                  'createdBy': x['createdBy'],
                };
              }(),
          ],
        }),
        headers: _json);
  });

  // ------------------------------------------------------------ sheets

  router.get('/sheets/<kind>', (Request request, String kind) {
    final denied = allow(request) ?? badKind(kind);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = ['kind = ?'];
    final args = <Object?>[kind];
    if (q['from']?.isNotEmpty ?? false) {
      where.add('day >= ?');
      args.add(q['from']);
    }
    if (q['to']?.isNotEmpty ?? false) {
      where.add('day <= ?');
      args.add(q['to']);
    }
    if (q['patient']?.isNotEmpty ?? false) {
      where.add('patient LIKE ?');
      args.add('%${q['patient']!.trim()}%');
    }
    // The other filters work on the sheet's own fields, like the old
    // program: the number exactly, the rest "contains".
    final number = int.tryParse(q['number'] ?? '');
    final textFilters = {
      for (final e in q.entries)
        if (!const ['from', 'to', 'patient', 'number', 'item'].contains(e.key) && e.value.trim().isNotEmpty) e.key: e.value.trim()
    };
    final item = q['item']?.trim() ?? '';
    final rows = [
      for (final r in db.select('SELECT * FROM acc_sheets WHERE ${where.join(' AND ')} ORDER BY number;', args))
        sheetJson(r)
    ].where((s) {
      if (number != null && s['number'] != number) return false;
      for (final e in textFilters.entries) {
        if (!'${s[e.key] ?? ''}'.contains(e.value)) return false;
      }
      if (item.isNotEmpty && !(s['items'] as List? ?? const []).any((it) => '${(it as Map)['name']}'.contains(item))) {
        return false;
      }
      return true;
    }).toList();
    return Response.ok(jsonEncode(rows), headers: _json);
  });

  router.get('/sheets/<kind>/next', (Request request, String kind) {
    final denied = allow(request) ?? badKind(kind);
    if (denied != null) return denied;
    return Response.ok(jsonEncode({'number': nextNumber(kind)}), headers: _json);
  });

  router.get('/sheets/<kind>/<number>', (Request request, String kind, String number) {
    final denied = allow(request) ?? badKind(kind);
    if (denied != null) return denied;
    final r = find(kind, int.tryParse(number) ?? -1);
    if (r == null) return notFound('Sheet not found', code: 'acc_sheet_not_found');
    return Response.ok(jsonEncode(sheetJson(r)), headers: _json);
  });

  router.post('/sheets/<kind>', (Request request, String kind) async {
    final denied = allow(request) ?? badKind(kind);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final (err, d) = read(kind, b);
    if (err != null) return err;
    final asked = b['number'] == null ? null : accNum(b['number']).toInt();
    if (asked != null && asked <= 0) return badRequest('Invalid number', code: 'invalid_input');
    final number = asked ?? nextNumber(kind);
    if (find(kind, number) != null) {
      return apiError(409, 'acc_number_taken', 'A sheet with this number already exists', {'number': number, 'next': nextNumber(kind)});
    }
    db.execute('INSERT INTO acc_sheets (kind, number, day, patient, pid, data, created_by) VALUES (?, ?, ?, ?, ?, ?, ?);',
        [kind, number, d['date'] == '' ? null : d['date'], d['patient'], pidOf(b), jsonEncode(d), user.username]);
    log(user.username, 'create', kind: kind, number: number, after: d);
    return Response(201, body: jsonEncode(sheetJson(find(kind, number)!)), headers: _json);
  });

  router.put('/sheets/<kind>/<number>', (Request request, String kind, String number) async {
    final denied = allow(request) ?? badKind(kind);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final row = find(kind, int.tryParse(number) ?? -1);
    if (row == null) return notFound('Sheet not found', code: 'acc_sheet_not_found');
    final b = await body(request);
    final (err, d) = read(kind, b);
    if (err != null) return err;
    final before = jsonDecode(row['data'] as String);
    db.execute('''
      UPDATE acc_sheets SET day = ?, patient = ?, pid = ?, data = ?, updated_by = ?, updated_at = datetime('now')
      WHERE id = ?;
    ''', [d['date'] == '' ? null : d['date'], d['patient'], b.containsKey('pid') ? pidOf(b) : row['pid'], jsonEncode(d), user.username, row['id']]);
    log(user.username, 'edit', kind: kind, number: row['number'] as int, before: before, after: d);
    return Response.ok(jsonEncode(sheetJson(find(kind, row['number'] as int)!)), headers: _json);
  });

  router.post('/sheets/<kind>/<number>/delete', (Request request, String kind, String number) async {
    final denied = allow(request, ['Admin']) ?? badKind(kind);
    if (denied != null) return denied;
    final row = find(kind, int.tryParse(number) ?? -1);
    if (row == null) return notFound('Sheet not found', code: 'acc_sheet_not_found');
    final reason = '${(await body(request))['reason'] ?? ''}'.trim();
    if (reason.isEmpty) return badRequest('Give a reason', code: 'reason_required');
    db.execute('DELETE FROM acc_sheets WHERE id = ?;', [row['id']]);
    log(userOf(request)!.username, 'delete',
        kind: kind, number: row['number'] as int, before: jsonDecode(row['data'] as String), reason: reason);
    return Response.ok('{"ok":true}', headers: _json);
  });

  // ------------------------------------------------------------ helpers

  /// The pharmacy's cash and on-account Rx (1.18.0), in the shape of the
  /// invoices list: number RX-N, patient type 'pharmacy', paid when cash.
  Response pharmacyInvoices(Map<String, String> q, String? Function(String) v) {
    final where = ["r.status != 'rx'"];
    final args = <Object?>[];
    if (v('from') != null) {
      where.add('r.day >= ?');
      args.add(v('from')!.substring(0, 10));
    }
    if (v('to') != null) {
      where.add('r.day <= ?');
      args.add(v('to')!.substring(0, 10));
    }
    if (v('q') != null) {
      where.add('(r.patient LIKE ? OR r.pid LIKE ?)');
      args.addAll(['%${v('q')}%', '%${v('q')}%']);
    }
    if (v('number') != null) {
      where.add("('RX-' || r.number) LIKE ?");
      args.add('%${v('number')}%');
    }
    if (v('doctor') != null) {
      where.add('r.doctor = ?');
      args.add(v('doctor'));
    }
    final status = v('status');
    if (status == 'cancelled') {
      where.add('r.cancelled = 1');
    } else {
      where.add('r.cancelled = 0');
      if (status == 'paid') where.add("r.status = 'cash'");
      if (status == 'unpaid' || status == 'partial') where.add("r.status = 'account'");
    }
    final cond = 'WHERE ${where.join(' AND ')}';
    final limit = (int.tryParse(q['limit'] ?? '') ?? 500).clamp(1, 2000);
    final offset = (int.tryParse(q['offset'] ?? '') ?? 0).clamp(0, 1 << 30);
    final rows = db.select('SELECT r.* FROM pharmacy_rx r $cond ORDER BY r.created_at DESC, r.id DESC LIMIT ? OFFSET ?;',
        [...args, limit, offset]);
    final t = db.select('''
      SELECT COUNT(*) AS n, COALESCE(SUM(r.total), 0) AS total,
        COALESCE(SUM(CASE WHEN r.status = 'cash' THEN r.total ELSE 0 END), 0) AS paid,
        COALESCE(SUM(r.discount), 0) AS discount
      FROM pharmacy_rx r $cond;
    ''', args).first;
    return Response.ok(
        jsonEncode({
          'items': [
            for (final r in rows)
              {
                'id': -(r['id'] as int),
                'number': 'RX-${r['number']}',
                'pid': r['pid'],
                'date': r['created_at'],
                'patientName': r['patient'],
                'doctor': r['doctor'],
                'operation': null,
                'patientType': 'pharmacy',
                'source': 'pharmacy',
                'insurer': null,
                'status': r['cancelled'] == 1 ? 'cancelled' : (r['status'] == 'cash' ? 'paid' : 'unpaid'),
                'total': r['total'],
                'paid': r['status'] == 'cash' ? r['total'] : 0,
                'balance': r['status'] == 'cash' ? 0 : r['total'],
                'discount': r['discount'],
                'insuranceShare': 0,
              }
          ],
          'totals': {
            'count': t['n'],
            'total': t['total'],
            'paid': t['paid'],
            'balance': (t['total'] as int) - (t['paid'] as int),
            'discount': t['discount'],
            'insuranceShare': 0,
          },
          'hasMore': offset + rows.length < (t['n'] as int),
          'choices': {'doctors': <String>[], 'operations': <String>[], 'insurers': <Object>[]},
        }),
        headers: _json);
  }

  router.get('/invoices', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    String? v(String k) => (q[k]?.trim().isEmpty ?? true) ? null : q[k]!.trim();
    DateTime? day(String? s) => s == null ? null : DateTime.tryParse(s.length >= 10 ? s.substring(0, 10) : s);
    final from = day(v('from'));
    final to = day(v('to'));
    // 1.18.0: the pharmacy's sales as their own kind, read only.
    if (v('ptype') == 'pharmacy') return pharmacyInvoices(q, v);
    if (from != null) {
      where.add('i.created_at >= ?');
      args.add(sqliteUtc(DateTime(from.year, from.month, from.day)));
    }
    if (to != null) {
      where.add('i.created_at < ?');
      args.add(sqliteUtc(DateTime(to.year, to.month, to.day).add(const Duration(days: 1))));
    }
    if (v('doctor') != null) {
      where.add('p.doctor_name = ?');
      args.add(v('doctor'));
    }
    if (v('q') != null) {
      where.add('(p.p_name LIKE ? OR i.outside_name LIKE ? OR i.pid LIKE ?)');
      args.addAll(['%${v('q')}%', '%${v('q')}%', '%${v('q')}%']);
    }
    if (v('number') != null) {
      where.add('i.number LIKE ?');
      args.add('%${v('number')}%');
    }
    final status = v('status');
    if (status != null && const ['paid', 'partial', 'unpaid', 'cancelled'].contains(status)) {
      where.add('i.status = ?');
      args.add(status);
    } else {
      where.add("i.status != 'cancelled'");
    }
    switch (v('ptype')) {
      case 'outside':
        where.add('i.is_outside = 1');
      case 'Insurance' || 'Catheterization':
        where.add('i.is_outside = 0 AND p.type = ?');
        args.add(v('ptype'));
      case 'Regular':
        where.add("i.is_outside = 0 AND COALESCE(p.type, '') NOT IN ('Insurance', 'Catheterization')");
    }
    if (v('operation') != null) {
      where.add('p.surg_type = ?');
      args.add(v('operation'));
    }
    final insurer = int.tryParse(v('insurerId') ?? '');
    if (insurer != null) {
      where.add('i.insurance_company_id = ?');
      args.add(insurer);
    }
    const from_ = '''
      FROM invoices i
      LEFT JOIN patients p ON p.pid = i.pid AND i.is_outside = 0
      LEFT JOIN insurance_companies c ON c.id = i.insurance_company_id''';
    final cond = 'WHERE ${where.join(' AND ')}';
    final limit = (int.tryParse(q['limit'] ?? '') ?? 500).clamp(1, 2000);
    final offset = (int.tryParse(q['offset'] ?? '') ?? 0).clamp(0, 1 << 30);
    final rows = db.select('''
      SELECT i.id, i.number, i.pid, i.created_at, i.status, i.total, i.paid, i.discount, i.insurance_share,
        i.is_outside, i.outside_name, p.p_name, p.doctor_name, p.surg_type, p.type AS ptype, c.name AS insurer
      $from_ $cond ORDER BY i.created_at DESC, i.id DESC LIMIT ? OFFSET ?;
    ''', [...args, limit, offset]);
    final t = db.select('''
      SELECT COUNT(*) AS n, COALESCE(SUM(i.total), 0) AS total, COALESCE(SUM(i.paid), 0) AS paid,
        COALESCE(SUM(i.discount), 0) AS discount, COALESCE(SUM(i.insurance_share), 0) AS ins
      $from_ $cond;
    ''', args).first;
    List<String> distinct(String col) => [
          for (final r in db.select('SELECT DISTINCT $col AS v FROM patients p JOIN invoices i ON i.pid = p.pid '
              "WHERE COALESCE($col, '') != '' ORDER BY $col LIMIT 300;"))
            r['v'] as String
        ];
    return Response.ok(
        jsonEncode({
          'items': [
            for (final r in rows)
              {
                'id': r['id'],
                'number': r['number'],
                'pid': r['is_outside'] == 1 ? null : r['pid'],
                'date': r['created_at'],
                'patientName': r['is_outside'] == 1 ? r['outside_name'] : r['p_name'],
                'doctor': r['doctor_name'],
                'operation': r['surg_type'],
                'patientType': r['is_outside'] == 1
                    ? 'outside'
                    : (const ['Insurance', 'Catheterization'].contains(r['ptype']) ? r['ptype'] : 'Regular'),
                'insurer': r['insurer'],
                'status': r['status'],
                'total': r['total'],
                'paid': r['paid'],
                'balance': (r['total'] as int) - (r['paid'] as int),
                'discount': r['discount'],
                'insuranceShare': r['insurance_share'],
              }
          ],
          'totals': {
            'count': t['n'],
            'total': t['total'],
            'paid': t['paid'],
            'balance': (t['total'] as int) - (t['paid'] as int),
            'discount': t['discount'],
            'insuranceShare': t['ins'],
          },
          'hasMore': offset + rows.length < (t['n'] as int),
          'choices': {
            'doctors': distinct('p.doctor_name'),
            'operations': distinct('p.surg_type'),
            'insurers': [
              for (final r in db.select('SELECT id, name FROM insurance_companies ORDER BY name;'))
                {'id': r['id'], 'name': r['name']}
            ],
          },
        }),
        headers: _json);
  });

  router.get('/suggest', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final out = <String, Set<String>>{for (final k in ['opName', 'surgeon', 'anesth', 'job', 'diag', 'doc', 'patient']) k: {}};
    for (final r in db.select('SELECT data FROM acc_sheets;')) {
      final d = jsonDecode(r['data'] as String) as Map;
      for (final k in out.keys) {
        final v = '${d[k] ?? ''}'.trim();
        if (v.isNotEmpty) out[k]!.add(v);
      }
    }
    return Response.ok(jsonEncode({for (final e in out.entries) e.key: e.value.toList()..sort()}), headers: _json);
  });

  router.get('/prefill/<pid>', (Request request, String pid) {
    final denied = allow(request);
    if (denied != null) return denied;
    final p = db.select('SELECT * FROM patients WHERE pid = ?;', [pid]).firstOrNull;
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final b = db.select('''
      SELECT surgeon, anaesthetist, surgery_type FROM or_bookings WHERE pid = ? AND status != 'cancelled'
      ORDER BY start_at DESC LIMIT 1;
    ''', [pid]).firstOrNull;
    final din = day(p['time_in']), dout = day(p['time_out']);
    final days = din == null ? null : DateTime.parse(dout ?? day(DateTime.now().toIso8601String())!).difference(DateTime.parse(din)).inDays;
    String? t(Object? v) => '${v ?? ''}'.trim().isEmpty ? null : '$v'.trim();
    return Response.ok(
        jsonEncode({
          'pid': pid,
          'patient': p['p_name'],
          'job': t(p['p_work']),
          'doctor': t(p['doctor_name']),
          'surgeon': t(b?['surgeon']) ?? t(p['doctor_name']),
          'anesth': t(b?['anaesthetist']) ?? t(p['dr_anest']),
          'opName': t(b?['surgery_type']) ?? t(p['surg_type']),
          'din': din,
          'dout': dout,
          'days': days == null || days < 0 ? null : days,
        }),
        headers: _json);
  });

  router.get('/log', (Request request) {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    return Response.ok(
        jsonEncode([
          for (final r in db.select('SELECT * FROM acc_log ORDER BY id DESC LIMIT 1000;'))
            {
              'id': r['id'],
              'at': r['at'],
              'username': r['username'],
              'action': r['action'],
              'kind': r['kind'],
              'number': r['number'],
              'before': r['before'] == null ? null : jsonDecode(r['before'] as String),
              'after': r['after'] == null ? null : jsonDecode(r['after'] as String),
              'reason': r['reason'],
            }
        ]),
        headers: _json);
  });

  // ------------------------------------------------------------- import

  // The old program's backup ({kind: 'backup', settings, ops, cath, endo,
  // supp, users}) or its Access data file ({ops, cath, endo, supp}).
  // Sheets are merged by number: a number already here is skipped and
  // listed as a clash. Labels and materials come from a backup's
  // settings. Its users and passwords are never read.
  router.post('/import', (Request request) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final data = b['data'];
    final dryRun = b['dryRun'] != false;
    if (data is! Map || data['ops'] is! List) {
      return badRequest('This file is not from the revenue distribution program', code: 'acc_import_invalid');
    }
    final take = <String, List<Map<String, dynamic>>>{};
    final clashes = <String, List<int>>{};
    final invalid = <String, int>{};
    for (final kind in accKinds) {
      final seen = <int>{};
      for (final r in (data[kind] as List? ?? const [])) {
        final d = r is Map ? fromOldRecord(kind, r) : null;
        if (d == null) {
          invalid[kind] = (invalid[kind] ?? 0) + 1;
          continue;
        }
        final n = d['number'] as int;
        if (find(kind, n) != null || !seen.add(n)) {
          (clashes[kind] ??= []).add(n);
          continue;
        }
        (take[kind] ??= []).add(d);
      }
    }
    final settings = data['kind'] == 'backup' && data['settings'] is Map ? data['settings'] as Map : null;
    final summary = {
      'kind': data['kind'] == 'backup' ? 'backup' : 'access',
      for (final k in accKinds) k: take[k]?.length ?? 0,
      'clashes': {for (final k in accKinds) k: clashes[k] ?? const <int>[]},
      'invalid': {for (final k in accKinds) k: invalid[k] ?? 0},
      'settings': settings != null,
    };
    if (dryRun) return Response.ok(jsonEncode({'dryRun': true, ...summary}), headers: _json);
    db.execute('BEGIN;');
    try {
      for (final e in take.entries) {
        for (final d in e.value) {
          final n = d.remove('number') as int;
          db.execute(
              'INSERT INTO acc_sheets (kind, number, day, patient, data, source, created_by) VALUES (?, ?, ?, ?, ?, ?, ?);',
              [e.key, n, day(d['date']), d['patient'], jsonEncode(d), 'import', user.username]);
        }
      }
      if (settings != null) {
        final cur = accSettings(db).toJson();
        saveAccSettings(
            db,
            AccSettings.fromJson({
              ...cur,
              if (settings['opsLabels'] is Map) 'opsLabels': settings['opsLabels'],
              if (settings['cathLabels'] is List) 'cathLabels': settings['cathLabels'],
              if (settings['endoLabels'] is List) 'endoLabels': settings['endoLabels'],
              if (settings['materials'] is List) 'materials': settings['materials'],
            }));
      }
      log(user.username, 'import', after: summary);
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
    return Response.ok(jsonEncode({'dryRun': false, ...summary}), headers: _json);
  });

  return router;
}
