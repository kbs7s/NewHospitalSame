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
import '../utils/lab_catalog.dart';

const _json = {'content-type': 'application/json'};

const _viewers = ['Admin', 'Doctor', 'ResidentDoctor', 'Nurse', 'Lab'];
// 1.20: the lab adds a test for a patient itself ("إضافة فحص"). 1.21
// (the lab as its own program): the resident doctor asks for tests; the
// other doctors no longer order them.
// 1.24.3: specialist doctors order lab tests too.
const _orderers = ['Admin', 'Doctor', 'ResidentDoctor', 'Lab'];
const _labStaff = ['Admin', 'Lab'];

/// Works out the flag for a result: H/L against a numeric normal range,
/// A (abnormal) when a text result differs from the expected text (e.g.
/// "Positive" vs "Negative") or the lab marks it abnormal, else N.
String labFlag(String value, {double? low, double? high, String? refText, bool markedAbnormal = false}) {
  if (markedAbnormal) return 'A';
  final number = double.tryParse(value.trim().replaceAll(',', '.'));
  if (number != null && (low != null || high != null)) {
    if (low != null && number < low) return 'L';
    if (high != null && number > high) return 'H';
    return 'N';
  }
  // 1.22: a number against a range given only as text (FSH, LH, estradiol,
  // progesterone, beta-hCG) is not judged by itself.
  if (number != null && refText != null && refText.trim().isNotEmpty) return '';
  if (refText != null && refText.trim().isNotEmpty) {
    return value.trim().toLowerCase() == refText.trim().toLowerCase() ? 'N' : 'A';
  }
  return 'N';
}

/// Lab tests and results.
///
///   GET  /api/lab/tests[?includeInactive=true]
///   POST /api/lab/tests            { name, unit?, refLow?, refHigh?, refText? }  (Admin, Lab)
///   PUT  /api/lab/tests/:id        same fields + active
///   GET  /api/lab/orders?pid=&status=ordered|resulted|all   (default: ordered)
///   POST /api/lab/orders           { pid, testIds: [..], priority?, notes? }  (Admin, Doctor)
///   POST /api/lab/orders/:id/result { value, abnormal?, notes? }  (Admin, Lab)
///   POST /api/lab/orders/:id/cancel
///
/// 1.18.0, the lab program:
///   tests also carry code, group, refLowF/refHighF (women), refLowC/refHighC
///   (children), options (pick-one results) and calculated;
///   POST /api/lab/tests/import    { tests: [...] }  adds or updates by code, else name (Admin, Lab)
///   POST /api/lab/tests/catalog   the program's catalog: adds the tests not there yet (Admin, Lab)
///   POST /api/lab/orders/:id/result also takes profile (Male | Female | Child); without
///                                 it the patient's sex and age decide
///   GET|PUT /api/lab/settings     the A4 report's header, signatories and print layout
///
/// 1.21.0, the lab as its own program (the LIS file): its reports, typed
/// for any patient (one of ours or a walk-in name), kept in its archive.
///   GET    /api/lab/reports?q=&day=&pid=   newest first (lab staff; others by pid)
///   GET    /api/lab/reports/:id
///   POST   /api/lab/reports       { sampleId, pid?, patientName, age?, ageUnit?, gender, doctor?, phone?,
///                                   day, panels: [..], results: {testId: value}, notes? }  (Admin, Lab)
///   PUT    /api/lab/reports/:id   same
///   DELETE /api/lab/reports/:id   (Admin, Lab)
Router labRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, List<String> roles) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  double? asDouble(Object? v) => v is num ? v.toDouble() : null;

  List<String> optionsOf(Object? v) =>
      (v as String? ?? '').split('|').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  Map<String, dynamic> testJson(Row r) => {
        'id': r['id'],
        'name': r['name'],
        'unit': r['unit'],
        'refLow': r['ref_low'],
        'refHigh': r['ref_high'],
        'refText': r['ref_text'],
        'active': r['active'] == 1,
        'code': r['code'],
        'group': r['group_name'],
        'dept': r['dept'],
        'refLowF': r['ref_low_f'],
        'refHighF': r['ref_high_f'],
        'refLowC': r['ref_low_c'],
        'refHighC': r['ref_high_c'],
        'options': optionsOf(r['options']),
        'calculated': r['calculated'] == 1,
        'sort': r['sort'],
      };

  Map<String, dynamic> orderJson(Row r) => {
        'id': r['id'],
        'pid': r['pid'],
        'patientName': r['p_name'],
        'patientDoctor': r['patient_doctor'],
        'roomNumber': r['room_number'],
        'floor': r['floor'],
        'testId': r['test_id'],
        'testName': r['test_name'],
        'unit': r['unit'],
        'refLow': r['ref_low'],
        'refHigh': r['ref_high'],
        'refText': r['ref_text'],
        'priority': r['priority'],
        'status': r['status'],
        'notes': r['notes'],
        'orderedBy': r['ordered_by'],
        'orderedAt': r['ordered_at'],
        'value': r['result_value'],
        'flag': r['flag'],
        'resultNotes': r['result_notes'],
        'resultedBy': r['resulted_by'],
        'resultedAt': r['resulted_at'],
        'amended': r['amended'] == 1,
        'code': r['code'],
        'group': r['group_name'],
        'profile': r['profile'],
        'ranges': {
          'Male': [r['ref_low_m'] ?? r['ref_low'], r['ref_high_m'] ?? r['ref_high']],
          'Female': [r['ref_low_f'], r['ref_high_f']],
          'Child': [r['ref_low_c'], r['ref_high_c']],
        },
        'patientSex': r['p_sex'],
        'patientAge': r['p_age'],
      };

  const orderSelect = '''
    SELECT o.*, p.p_name, p.doctor_name AS patient_doctor, p.room_number, p.floor, p.p_sex, p.p_age FROM lab_orders o
    LEFT JOIN patients p ON p.pid = o.pid
  ''';

  Map<String, dynamic>? orderById(int id) {
    final rows = db.select('$orderSelect WHERE o.id = ?;', [id]);
    return rows.isEmpty ? null : orderJson(rows.first);
  }

  // ------------------------------------------------------- catalog

  router.get('/tests', (Request request) {
    final denied = allow(request, _viewers);
    if (denied != null) return denied;
    final all = request.url.queryParameters['includeInactive'] == 'true';
    final rows = db.select('SELECT * FROM lab_tests ${all ? '' : 'WHERE active = 1'} '
        "ORDER BY COALESCE(group_name, '') = '', group_name COLLATE NOCASE, sort, name COLLATE NOCASE;");
    return Response.ok(jsonEncode(rows.map(testJson).toList()), headers: _json);
  });

  Response? checkTest(String? name, double? low, double? high) {
    if (name != null && (name.isEmpty || name.length > 100)) {
      return badRequest('Name must be 1–100 characters', code: 'name_required');
    }
    if (low != null && high != null && low > high) {
      return badRequest('Normal range: low must not be above high', code: 'lab_range_invalid');
    }
    return null;
  }

  // 1.18.0: the women's and children's ranges must be low ≤ high too.
  Response? checkExtra(Map body) {
    for (final (l, h) in const [('refLowF', 'refHighF'), ('refLowC', 'refHighC')]) {
      final low = asDouble(body[l]), high = asDouble(body[h]);
      if (low != null && high != null && low > high) {
        return badRequest('Normal range: low must not be above high', code: 'lab_range_invalid');
      }
    }
    final dept = body['dept'];
    if (dept != null && !labDepartments.contains(dept)) {
      return badRequest('The department must be Hematology, Hormones or Chemistry', code: 'invalid_input');
    }
    final code = body['code'];
    if (code != null && (code is! String || code.trim().length > 30)) {
      return badRequest('The code must be up to 30 characters', code: 'invalid_input');
    }
    return null;
  }

  /// Saves the 1.18 fields that [body] has.
  void saveExtra(int id, Map body) {
    final sets = <String>[];
    final args = <Object?>[];
    void set(String col, Object? v) {
      sets.add('$col = ?');
      args.add(v);
    }

    if (body.containsKey('code')) {
      set('code', (body['code'] as String?)?.trim().isEmpty ?? true ? null : (body['code'] as String).trim());
    }
    if (body['dept'] is String) set('dept', body['dept']);
    if (body.containsKey('group')) {
      set('group_name', (body['group'] as String?)?.trim().isEmpty ?? true ? null : (body['group'] as String).trim());
    }
    for (final (k, col) in const [
      ('refLowF', 'ref_low_f'),
      ('refHighF', 'ref_high_f'),
      ('refLowC', 'ref_low_c'),
      ('refHighC', 'ref_high_c'),
    ]) {
      if (body.containsKey(k)) set(col, asDouble(body[k]));
    }
    if (body['options'] is List) {
      set('options',
          (body['options'] as List).map((o) => '$o'.replaceAll('|', '/').trim()).where((o) => o.isNotEmpty).join('|'));
    }
    if (body['calculated'] is bool) set('calculated', body['calculated'] == true ? 1 : 0);
    if (body['sort'] is int) set('sort', body['sort']);
    if (sets.isEmpty) return;
    db.execute('UPDATE lab_tests SET ${sets.join(', ')} WHERE id = ?;', [...args, id]);
  }

  router.post('/tests', (Request request) async {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String? ?? '').trim();
    final low = asDouble(body['refLow']), high = asDouble(body['refHigh']);
    final err = checkTest(name, low, high);
    if (err != null) return err;
    final extraErr = checkExtra(body);
    if (extraErr != null) return extraErr;
    db.execute('INSERT INTO lab_tests (name, unit, ref_low, ref_high, ref_text) VALUES (?, ?, ?, ?, ?);',
        [name, (body['unit'] as String?)?.trim(), low, high, (body['refText'] as String?)?.trim()]);
    final id = db.lastInsertRowId;
    saveExtra(id, {'dept': 'Chemistry', ...body});
    final row = db.select('SELECT * FROM lab_tests WHERE id = ?;', [id]).first;
    return Response(201, body: jsonEncode(testJson(row)), headers: _json);
  });

  // 1.18.0: adds the tests of [list] (maps as testJson gives them) that are
  // not there, by code or else by name; updates those that are.
  ({int added, int updated}) importTests(List<Map> list) {
    var added = 0, updated = 0;
    inTransaction(db, () {
      for (final t in list) {
        final name = (t['name'] as String? ?? '').trim();
        if (name.isEmpty || name.length > 100) continue;
        final code = (t['code'] as String?)?.trim();
        final had = (code?.isNotEmpty ?? false)
            ? db.select('SELECT id FROM lab_tests WHERE code = ? COLLATE NOCASE;', [code])
            : db.select('SELECT id FROM lab_tests WHERE name = ? COLLATE NOCASE;', [name]);
        final low = asDouble(t['refLow']), high = asDouble(t['refHigh']);
        if (low != null && high != null && low > high) continue;
        int id;
        if (had.isEmpty) {
          db.execute('INSERT INTO lab_tests (name, unit, ref_low, ref_high, ref_text) VALUES (?, ?, ?, ?, ?);',
              [name, (t['unit'] as String?)?.trim(), low, high, (t['refText'] as String?)?.trim()]);
          id = db.lastInsertRowId;
          if (t['dept'] == null) db.execute("UPDATE lab_tests SET dept = 'Chemistry' WHERE id = ?;", [id]);
          added++;
        } else {
          id = had.first['id'] as int;
          db.execute('UPDATE lab_tests SET name = ?, unit = ?, ref_low = ?, ref_high = ?, ref_text = ? WHERE id = ?;',
              [name, (t['unit'] as String?)?.trim(), low, high, (t['refText'] as String?)?.trim(), id]);
          updated++;
        }
        saveExtra(id, t);
      }
    });
    return (added: added, updated: updated);
  }

  router.post('/tests/import', (Request request) async {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final list = (body['tests'] as List? ?? const []).whereType<Map>().toList();
    if (list.isEmpty) return badRequest('No tests in the file', code: 'invalid_input');
    final r = importTests(list);
    return Response.ok(jsonEncode({'added': r.added, 'updated': r.updated}), headers: _json);
  });

  router.post('/tests/catalog', (Request request) {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final missing = <Map>[];
    var sort = 0;
    for (final p in labProgramCatalog) {
      for (final t in p.tests) {
        sort++;
        final there = db.select(
            'SELECT 1 FROM lab_tests WHERE code = ? COLLATE NOCASE OR name = ? COLLATE NOCASE;', [t.code, t.name]);
        if (there.isNotEmpty) continue;
        missing.add({
          'code': t.code,
          'name': t.name,
          'unit': t.unit,
          'group': p.group,
          'dept': p.category,
          'refLow': t.range?.first,
          'refHigh': t.range?.last,
          'refLowF': t.female?.first,
          'refHighF': t.female?.last,
          'refLowC': t.child?.first,
          'refHighC': t.child?.last,
          'options': t.options,
          'refText': t.refText,
          'calculated': t.calculated,
          'sort': sort,
        });
      }
    }
    final r = missing.isEmpty ? (added: 0, updated: 0) : importTests(missing);
    return Response.ok(jsonEncode({'added': r.added}), headers: _json);
  });

  router.put('/tests/<id>', (Request request, String id) async {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM lab_tests WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Test not found', code: 'lab_test_not_found');
    final old = rows.first;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = body.containsKey('name') ? (body['name'] as String? ?? '').trim() : old['name'] as String;
    final unit = body.containsKey('unit') ? (body['unit'] as String?)?.trim() : old['unit'];
    final low = body.containsKey('refLow') ? asDouble(body['refLow']) : asDouble(old['ref_low']);
    final high = body.containsKey('refHigh') ? asDouble(body['refHigh']) : asDouble(old['ref_high']);
    final refText = body.containsKey('refText') ? (body['refText'] as String?)?.trim() : old['ref_text'];
    final active = body['active'] as bool?;
    final err = checkTest(name, low, high) ?? checkExtra(body);
    if (err != null) return err;
    db.execute('''
      UPDATE lab_tests SET name = ?, unit = ?, ref_low = ?, ref_high = ?, ref_text = ?,
        active = COALESCE(?, active) WHERE id = ?;
    ''', [name, unit, low, high, refText, active == null ? null : (active ? 1 : 0), old['id']]);
    saveExtra(old['id'] as int, body);
    final row = db.select('SELECT * FROM lab_tests WHERE id = ?;', [old['id']]).first;
    return Response.ok(jsonEncode(testJson(row)), headers: _json);
  });

  // -------------------------------------------------------- orders

  router.get('/orders', (Request request) {
    final denied = allow(request, _viewers);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final status = q['status'] ?? 'ordered';
    final where = <String>[];
    final args = <Object?>[];
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('o.pid = ?');
      args.add(q['pid']);
    }
    if (status != 'all') {
      where.add('o.status = ?');
      args.add(status);
    }
    // Worklist: urgent first, then oldest. Results: newest first.
    final order = status == 'ordered'
        ? "o.priority = 'urgent' DESC, o.ordered_at, o.id"
        : 'COALESCE(o.resulted_at, o.ordered_at) DESC, o.id DESC';
    // Paged (was a silent cap of 500).
    final page = Paging.of(request, defaultLimit: 500);
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final total = db.select('SELECT COUNT(*) AS n FROM ($orderSelect $filter);', args).first['n'] as int;
    final rows = db.select('$orderSelect $filter ORDER BY $order ${page.sql};', [...args, ...page.args]);
    return page.respond(rows.map(orderJson).toList(), total);
  });

  router.post('/orders', (Request request) async {
    final denied = allow(request, _orderers);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final pid = (body['pid'] as String? ?? '').trim();
    final ids = (body['testIds'] as List? ?? const []).whereType<int>().toList();
    final priority = body['priority'] as String? ?? 'routine';
    if (db.select('SELECT 1 FROM patients WHERE pid = ? AND hidden = 0;', [pid]).isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    if (ids.isEmpty) return badRequest('Choose at least one test', code: 'lab_no_tests');
    if (!['routine', 'urgent'].contains(priority)) return badRequest('Invalid priority');
    final tests = <Row>[];
    for (final id in ids) {
      final t = db.select('SELECT * FROM lab_tests WHERE id = ? AND active = 1;', [id]);
      if (t.isEmpty) return notFound('Test not found', code: 'lab_test_not_found');
      tests.add(t.first);
    }
    // Every test in the request is ordered, or none is.
    final created = inTransaction(db, () {
      final out = <Map<String, dynamic>>[];
      for (final t in tests) {
        db.execute('''
          INSERT INTO lab_orders (pid, test_id, test_name, unit, ref_low, ref_high, ref_text, priority,
            notes, ordered_by, code, group_name, ref_low_m, ref_high_m, ref_low_f, ref_high_f, ref_low_c, ref_high_c)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        ''', [
          pid,
          t['id'],
          t['name'],
          t['unit'],
          t['ref_low'],
          t['ref_high'],
          t['ref_text'],
          priority,
          (body['notes'] as String?)?.trim(),
          userOf(request)!.username,
          t['code'],
          t['group_name'],
          t['ref_low'],
          t['ref_high'],
          t['ref_low_f'],
          t['ref_high_f'],
          t['ref_low_c'],
          t['ref_high_c']
        ]);
        out.add(orderById(db.lastInsertRowId)!);
      }
      // Tests linked to a price go on the patient's stay invoice.
      syncStayCharges(db, pid, username: userOf(request)!.username);
      notifyRoles(db, 'lab_order', actor: userOf(request)!.username, pid: pid, params: {
        'tests': [for (final o in out) o['testName']].join(', '),
        'urgent': priority == 'urgent',
      });
      return out;
    });
    return Response(201, body: jsonEncode(created), headers: _json);
  });

  router.post('/orders/<id>/result', (Request request, String id) async {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM lab_orders WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Lab order not found', code: 'lab_order_not_found');
    final o = rows.first;
    if (o['status'] == 'cancelled') return badRequest('This order was cancelled', code: 'lab_order_cancelled');
    final body = jsonDecode(await request.readAsString()) as Map;
    final value = (body['value'] as String? ?? '').trim();
    if (value.isEmpty || value.length > 200) return badRequest('Enter the result', code: 'lab_result_required');
    // 1.18.0: the range for the patient: men's (or anyone's), women's or
    // children's, from the lab's choice or else the patient's sex and age.
    var profile = body['profile'] as String?;
    if (!const ['Male', 'Female', 'Child'].contains(profile)) {
      final p = db.select('SELECT p_sex, p_age FROM patients WHERE pid = ?;', [o['pid']]).firstOrNull;
      profile = labProfileOf(p?['p_sex'] as String?, p?['p_age'] as String?);
    }
    double? low = asDouble(o['ref_low_m'] ?? o['ref_low']), high = asDouble(o['ref_high_m'] ?? o['ref_high']);
    final suffix = profile == 'Female' ? 'f' : (profile == 'Child' ? 'c' : null);
    if (suffix != null && (o['ref_low_$suffix'] != null || o['ref_high_$suffix'] != null)) {
      low = asDouble(o['ref_low_$suffix']);
      high = asDouble(o['ref_high_$suffix']);
    }
    final flag = labFlag(value,
        low: low, high: high, refText: o['ref_text'] as String?, markedAbnormal: body['abnormal'] == true);
    final number = double.tryParse(value.replaceAll(',', '.'));
    // Entering a result again is a correction; it is marked "amended".
    db.execute('''
      UPDATE lab_orders SET status = 'resulted', result_value = ?, result_num = ?, flag = ?,
        result_notes = ?, resulted_by = ?, resulted_at = datetime('now'),
        amended = CASE WHEN status = 'resulted' THEN 1 ELSE amended END,
        ref_low_m = COALESCE(ref_low_m, ref_low), ref_high_m = COALESCE(ref_high_m, ref_high),
        ref_low = ?, ref_high = ?, profile = ?
      WHERE id = ?;
    ''', [
      value,
      number,
      flag.isEmpty ? null : flag,
      (body['notes'] as String?)?.trim(),
      userOf(request)!.username,
      low,
      high,
      profile,
      o['id']
    ]);
    // The patient's doctor hears about it (abnormal results marked).
    notifyDoctor(db, 'lab_result', patientDoctor(db, o['pid'] as String),
        actor: userOf(request)!.username,
        pid: o['pid'] as String,
        params: {'test': o['test_name'], 'value': value, 'abnormal': flag != 'N'});
    return Response.ok(jsonEncode(orderById(o['id'] as int)), headers: _json);
  });

  // ------------------------------------------------------- settings

  // 1.18.0: the A4 report's header (names in both languages, subtitle,
  // address, phone), the two signatories, the footer note, and the print
  // layout: a digital header or preprinted paper with a top space, the
  // margins, font scale, row density, and the range bar and flag columns.
  const settingsDefaults = <String, Object?>{
    'labName': '',
    'labNameAr': '',
    'subtitle': '',
    'address': '',
    'phone': '',
    'director': '',
    'directorTitle': '',
    'tech': '',
    'techTitle': '',
    'footerNote': 'L = Below range · H = Above range',
    'headerMode': 'digital',
    'letterheadMm': 35,
    'marginTop': 10,
    'marginBottom': 10,
    'marginSide': 12,
    'fontScale': 1.0,
    'rowDensity': 'normal',
    'showGraph': true,
    'showFlags': true,
    'includeEmpty': false,
    'remarks': ['Normal smear', 'Microcytic hypochromic picture', 'Verified by the lab'],
  };

  Map<String, Object?> labSettings() {
    final raw = db.select("SELECT value FROM app_settings WHERE key = 'lab_report';").firstOrNull?['value'];
    final saved = raw == null ? const {} : jsonDecode(raw as String) as Map;
    return {for (final e in settingsDefaults.entries) e.key: saved[e.key] ?? e.value};
  }

  router.get('/settings', (Request request) {
    final denied = allow(request, _viewers);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(labSettings()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final next = labSettings();
    for (final e in settingsDefaults.entries) {
      final v = body[e.key];
      if (v == null) continue;
      final ok = switch (e.value) {
        String _ => v is String && v.length <= 300,
        bool _ => v is bool,
        num _ => v is num && v >= 0 && v <= 200,
        List _ => v is List && v.length <= 30 && v.every((x) => x is String && x.length <= 200),
        _ => false,
      };
      if (!ok) return badRequest('${e.key} is not valid', code: 'invalid_input');
      next[e.key] = v;
    }
    if (!const ['digital', 'letterhead'].contains(next['headerMode']) ||
        !const ['compact', 'normal', 'relaxed'].contains(next['rowDensity'])) {
      return badRequest('Header mode or row density is not valid', code: 'invalid_input');
    }
    db.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
        ['lab_report', jsonEncode(next)]);
    return Response.ok(jsonEncode(next), headers: _json);
  });

  router.post('/orders/<id>/cancel', (Request request, String id) {
    final denied = allow(request, [..._orderers, 'Lab']);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM lab_orders WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Lab order not found', code: 'lab_order_not_found');
    final o = rows.first;
    if (o['status'] != 'ordered') {
      return badRequest('Only pending orders can be cancelled', code: 'lab_order_not_pending');
    }
    inTransaction(db, () {
      db.execute(
          "UPDATE lab_orders SET status = 'cancelled', resulted_by = ?, resulted_at = datetime('now') "
          'WHERE id = ?;',
          [userOf(request)!.username, o['id']]);
      // A cancelled test leaves the open stay invoice.
      syncStayCharges(db, o['pid'] as String, username: userOf(request)!.username);
    });
    return Response.ok(jsonEncode(orderById(o['id'] as int)), headers: _json);
  });

  // ------------------------------------------------ the program's reports

  Map<String, Object?> reportJson(Row r) => {
        'id': r['id'],
        'sampleId': r['sample_id'],
        'pid': r['pid'],
        'patientName': r['patient_name'],
        'age': r['age'],
        'ageUnit': r['age_unit'],
        'gender': r['gender'],
        'doctor': r['doctor'],
        'phone': r['phone'],
        'day': r['day'],
        'panels': jsonDecode(r['panels'] as String? ?? '[]'),
        'results': jsonDecode(r['results'] as String? ?? '{}'),
        'notes': r['notes'],
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'updatedBy': r['updated_by'],
        'updatedAt': r['updated_at'],
      };

  Row? report(int? id) =>
      id == null ? null : db.select('SELECT * FROM lab_reports WHERE id = ? AND deleted_at IS NULL;', [id]).firstOrNull;

  /// The report's fields from [body], or an error.
  (List<Object?>?, Response?) reportFields(Map body) {
    String? s(String k, [int max = 200]) {
      final v = '${body[k] ?? ''}'.trim();
      if (v.isEmpty) return null;
      return v.length > max ? v.substring(0, max) : v;
    }

    final name = s('patientName');
    if (name == null) return (null, badRequest('Enter the patient\'s name', code: 'lab_report_name_required'));
    final gender = s('gender') ?? 'Male';
    if (!const ['Male', 'Female', 'Child'].contains(gender)) {
      return (null, badRequest('Gender is not valid', code: 'invalid_input'));
    }
    final unit = s('ageUnit') ?? 'Years';
    if (!const ['Years', 'Months', 'Days'].contains(unit)) {
      return (null, badRequest('Age unit is not valid', code: 'invalid_input'));
    }
    final day = s('day') ?? '';
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)) {
      return (null, badRequest('The date is not valid', code: 'invalid_input'));
    }
    final pid = s('pid');
    if (pid != null && db.select('SELECT 1 FROM patients WHERE pid = ?;', [pid]).isEmpty) {
      return (null, notFound('Patient not found', code: 'patient_not_found'));
    }
    final panels = [
      for (final p in (body['panels'] as List?) ?? const [])
        if ('$p'.trim().isNotEmpty) '$p'.trim()
    ];
    final results = <String, String>{};
    final raw = body['results'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final v = '${e.value ?? ''}'.trim();
        if (v.isNotEmpty) results['${e.key}'] = v.length > 200 ? v.substring(0, 200) : v;
      }
    }
    return (
      [
        s('sampleId', 60), pid, name, s('age', 20), unit, gender, s('doctor'), s('phone', 40), day,
        jsonEncode(panels), jsonEncode(results), s('notes', 4000),
      ],
      null
    );
  }

  router.get('/reports', (Request request) {
    final denied = allow(request, _viewers);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = ['deleted_at IS NULL'];
    final args = <Object?>[];
    final pid = q['pid'] ?? '';
    // Only the lab sees the whole archive; the others a patient's reports.
    if (!_labStaff.contains(userOf(request)!.role) && pid.isEmpty) return forbidden();
    if (pid.isNotEmpty) {
      where.add('pid = ?');
      args.add(pid);
    }
    final day = q['day'] ?? '';
    if (day.isNotEmpty) {
      where.add('day = ?');
      args.add(day);
    }
    final text = (q['q'] ?? '').trim().toLowerCase();
    if (text.isNotEmpty) {
      where.add("(LOWER(patient_name) LIKE ? OR LOWER(COALESCE(sample_id, '')) LIKE ? OR COALESCE(phone, '') LIKE ? "
          "OR LOWER(COALESCE(doctor, '')) LIKE ? OR COALESCE(pid, '') LIKE ?)");
      args.addAll(List.filled(5, '%$text%'));
    }
    final rows = db.select('SELECT * FROM lab_reports WHERE ${where.join(' AND ')} ORDER BY id DESC LIMIT 500;', args);
    return Response.ok(jsonEncode([for (final r in rows) reportJson(r)]), headers: _json);
  });

  router.get('/reports/<id>', (Request request, String id) {
    final denied = allow(request, _viewers);
    if (denied != null) return denied;
    final r = report(int.tryParse(id));
    if (r == null) return notFound('Lab report not found', code: 'lab_report_not_found');
    return Response.ok(jsonEncode(reportJson(r)), headers: _json);
  });

  router.post('/reports', (Request request) async {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final (fields, error) = reportFields(jsonDecode(await request.readAsString()) as Map);
    if (error != null) return error;
    db.execute('''
      INSERT INTO lab_reports (sample_id, pid, patient_name, age, age_unit, gender, doctor, phone, day, panels,
        results, notes, created_by)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    ''', [...fields!, userOf(request)!.username]);
    return Response(201, body: jsonEncode(reportJson(report(db.lastInsertRowId)!)), headers: _json);
  });

  router.put('/reports/<id>', (Request request, String id) async {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final r = report(int.tryParse(id));
    if (r == null) return notFound('Lab report not found', code: 'lab_report_not_found');
    final (fields, error) = reportFields(jsonDecode(await request.readAsString()) as Map);
    if (error != null) return error;
    db.execute('''
      UPDATE lab_reports SET sample_id = ?, pid = ?, patient_name = ?, age = ?, age_unit = ?, gender = ?, doctor = ?,
        phone = ?, day = ?, panels = ?, results = ?, notes = ?, updated_by = ?, updated_at = datetime('now')
      WHERE id = ?;
    ''', [...fields!, userOf(request)!.username, r['id']]);
    return Response.ok(jsonEncode(reportJson(report(r['id'] as int)!)), headers: _json);
  });

  router.delete('/reports/<id>', (Request request, String id) {
    final denied = allow(request, _labStaff);
    if (denied != null) return denied;
    final r = report(int.tryParse(id));
    if (r == null) return notFound('Lab report not found', code: 'lab_report_not_found');
    db.execute("UPDATE lab_reports SET deleted_at = datetime('now'), updated_by = ? WHERE id = ?;",
        [userOf(request)!.username, r['id']]);
    return Response.ok(jsonEncode({'ok': true}), headers: _json);
  });

  return router;
}
