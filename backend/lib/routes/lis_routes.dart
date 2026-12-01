import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../models/user.dart';
import '../utils/money.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};
const _lab = ['Admin', 'Lab'];

/// The sample's chain of custody, in order.
const lisStatuses = ['Ordered', 'Collected', 'Received', 'Accepted', 'Rejected', 'Processing', 'Completed', 'Stored'];

/// A result's stages: typed, waiting for technical review, technically
/// verified, released (approved; printed as final).
const lisStages = ['draft', 'review', 'verified', 'released'];

const lisPriorities = ['Routine', 'Urgent', 'STAT'];

/// The lab as the BioMed LIS program (1.28.0). Admin and Lab.
///
///   GET  /api/lis/summary                  the dashboard's counts
///   GET  /api/lis/settings                 { approvers: [usernames], verifiers: [usernames] }
///   PUT  /api/lis/settings                 (Admin) empty lists: every lab user may verify / release
///
///   GET  /api/lis/patients?q=              the lab's patient index
///   POST /api/lis/patients                 { nameEn, nameAr?, gender, dob?, phone?, mrn?, pid?, category?, doctor?,
///                                            clinic?, address?, state?, notes? }   → code LP-YYYY-NNNN
///   PUT  /api/lis/patients/:id             same fields
///
///   GET  /api/lis/samples?status=&q=&patient=&pending=1&day=&from=&to=&limit=   newest first (pending: results not
///                                          released; from/to: a period of days, 1.29.1; limit up to 5000;
///                                          brief=1: without results, stages and texts, 1.29.2)
///   GET  /api/lis/samples/:id
///   POST /api/lis/samples                  { labPatientId, specimen, priority, location?, status?, tests: [testId],
///                                            panels?, notes?, orderIds? }  → SMP-YYYY-NNNN with a barcode
///   POST /api/lis/samples/:id/status       { status, reason? }  (Rejected needs the reason)
///   PUT  /api/lis/samples/:id/results      { results: {testId: value}, addTests?, stage: draft|review,
///                                            notes?, interpretation?, criticals?: [{testId, testName, value, flag, limits}] }
///   POST /api/lis/samples/:id/verify       { stage: verified|released, testIds? }   (released: the approvers)
///   POST /api/lis/samples/:id/amend        { testId, value, reason }   a released result, with the reason kept
///   PUT  /api/lis/samples/:id/billing      { fee?, paid? }
///
///   GET  /api/lis/critical[?all=1]         the critical results log (open ones unless all)
///   POST /api/lis/critical/:id/ack         { contacted, method, readBack: true }
///   GET  /api/lis/cultures                 every culture record
///   PUT  /api/lis/cultures/:sampleId       { stage, organism, colonyCount, standard, morphology, antibiotics: [..] }
///   GET  /api/lis/qc                       QC lots with their runs
///   POST /api/lis/qc                       { name, lot?, expiry?, mean, sd, unit?, analyzer? }
///   PUT  /api/lis/qc/:id                   same + active
///   POST /api/lis/qc/:id/runs              { value, analyzer?, note? }  → the Westgard rule
///   GET|POST /api/lis/analyzers, PUT /api/lis/analyzers/:id
///   POST /api/lis/import                   { analyzer, frames: [{ sample, results: [{code, value, unit}] }] }
///   GET  /api/lis/unmatched                results whose sample was not found
///   POST /api/lis/unmatched/:id/assign     { sampleId }
///   DELETE /api/lis/unmatched/:id          discarded
///   GET|POST /api/lis/inventory, PUT /api/lis/inventory/:id, POST /api/lis/inventory/:id/move { delta, note? }
///   GET  /api/lis/audit?q=&limit=          the lab's audit trail (every action above is written there)
///
/// 1.29.0, prices and the invoice:
///   GET  /api/lis/prices                   { testId: price } from the price list's lab-test links
///   POST /api/lis/samples                  the fee is the tests' prices; with autoInvoice (on unless
///                                          turned off) the invoice is made at once. Never for a sample
///                                          answering ward orders: those are on the stay invoice already.
///   POST /api/lis/samples/:id/invoice      make the invoice now
///   settings also carry autoInvoice (Admin)
Router lisRoutes(AppDatabase appDb) {
  final db = appDb.db;
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!_lab.contains(u.role)) return forbidden();
    return null;
  }

  Future<Map> body(Request r) async {
    final text = await r.readAsString();
    if (text.trim().isEmpty) return {};
    final v = jsonDecode(text);
    return v is Map ? v : {};
  }

  String? str(Object? v, [int max = 200]) {
    final s = (v == null ? '' : '$v').trim();
    if (s.isEmpty) return null;
    return s.length > max ? s.substring(0, max) : s;
  }

  void audit(Request r, String action, String details, [int? reportId]) {
    final u = userOf(r)!;
    db.execute('INSERT INTO lab_audit (username, role, action, details, report_id) VALUES (?, ?, ?, ?, ?);',
        [u.username, u.role, action, details, reportId]);
  }

  Map<String, dynamic> settings() {
    final raw = appDb.setting('lis_settings');
    final m = raw == null ? const {} : (jsonDecode(raw) as Map);
    List<String> list(Object? v) => [for (final x in (v as List?) ?? const []) '$x'];
    return {'approvers': list(m['approvers']), 'verifiers': list(m['verifiers']), 'autoInvoice': m['autoInvoice'] != false};
  }

  bool canRelease(AppUser u) {
    if (u.role == 'Admin') return true;
    final a = settings()['approvers'] as List<String>;
    return a.isEmpty || a.contains(u.username);
  }

  bool canVerify(AppUser u) {
    if (u.role == 'Admin') return true;
    final st = settings();
    final v = [...st['verifiers'] as List<String>, ...st['approvers'] as List<String>];
    return (st['verifiers'] as List).isEmpty || v.contains(u.username);
  }

  String nextCode(String prefix) {
    final year = DateTime.now().year;
    final key = 'lisseq_${prefix}_$year';
    final next = (int.tryParse(appDb.setting(key) ?? '') ?? 0) + 1;
    appDb.putSetting(key, '$next');
    return '$prefix-$year-${'$next'.padLeft(4, '0')}';
  }

  String nextBarcode() {
    final now = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    final day = '${two(now.year % 100)}${two(now.month)}${two(now.day)}';
    final key = 'lisseq_BC_$day';
    final next = (int.tryParse(appDb.setting(key) ?? '') ?? 0) + 1;
    appDb.putSetting(key, '$next');
    return 'BC-$day-${'$next'.padLeft(3, '0')}';
  }

  // ------------------------------------------------------------ patients

  Map<String, dynamic> patientJson(Row r) => {
        'id': r['id'],
        'code': r['code'],
        'pid': r['pid'],
        'mrn': r['mrn'],
        'nameEn': r['name_en'],
        'nameAr': r['name_ar'],
        'gender': r['gender'],
        'dob': r['dob'],
        'phone': r['phone'],
        'category': r['category'],
        'doctor': r['doctor'],
        'clinic': r['clinic'],
        'address': r['address'],
        'state': r['state'],
        'notes': r['notes'],
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'visits': r['visits'] ?? 0,
      };

  const patientSelect = '''
    SELECT lp.*, (SELECT COUNT(*) FROM lab_reports r WHERE r.lab_patient_id = lp.id AND r.deleted_at IS NULL) AS visits
    FROM lab_patients lp
  ''';

  Row? patientRow(Object? id) =>
      db.select('$patientSelect WHERE lp.id = ?;', [id is String ? int.tryParse(id) : id]).firstOrNull;

  (List<Object?>?, Response?) patientFields(Map b) {
    // 1.28.1: the name in English or Arabic is all that is required.
    final name = str(b['nameEn']) ?? str(b['nameAr']);
    if (name == null) return (null, badRequest('Enter the patient\'s name', code: 'lis_name_required'));
    final gender = str(b['gender']) ?? 'Male';
    if (!const ['Male', 'Female'].contains(gender)) return (null, badRequest('Sex is not valid', code: 'invalid_input'));
    final dob = str(b['dob'], 10);
    if (dob != null && !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dob)) {
      return (null, badRequest('The date of birth is not valid', code: 'invalid_input'));
    }
    final pid = str(b['pid'], 40);
    if (pid != null && db.select('SELECT 1 FROM patients WHERE pid = ?;', [pid]).isEmpty) {
      return (null, notFound('Patient not found', code: 'patient_not_found'));
    }
    return (
      [
        pid, str(b['mrn'], 40), name, str(b['nameAr']), gender, dob, str(b['phone'], 40), str(b['category'], 60),
        str(b['doctor']), str(b['clinic']), str(b['address']), str(b['state'], 60), str(b['notes'], 2000),
      ],
      null
    );
  }

  router.get('/patients', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = (request.url.queryParameters['q'] ?? '').trim().toLowerCase();
    final rows = q.isEmpty
        ? db.select('$patientSelect ORDER BY lp.id DESC LIMIT 500;')
        : db.select(
            "$patientSelect WHERE LOWER(lp.name_en) LIKE ? OR COALESCE(lp.name_ar, '') LIKE ? OR LOWER(lp.code) LIKE ? "
            "OR COALESCE(lp.phone, '') LIKE ? OR LOWER(COALESCE(lp.mrn, '')) LIKE ? OR COALESCE(lp.pid, '') LIKE ? "
            'ORDER BY lp.id DESC LIMIT 500;',
            List.filled(6, '%$q%'));
    return Response.ok(jsonEncode(rows.map(patientJson).toList()), headers: _json);
  });

  router.post('/patients', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final (f, err) = patientFields(await body(request));
    if (err != null) return err;
    final code = nextCode('LP');
    db.execute('''
      INSERT INTO lab_patients (code, pid, mrn, name_en, name_ar, gender, dob, phone, category, doctor, clinic, address,
        state, notes, created_by) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    ''', [code, ...f!, userOf(request)!.username]);
    final id = db.lastInsertRowId;
    audit(request, 'PATIENT_REGISTERED', '$code ${f[2]}');
    return Response(201, body: jsonEncode(patientJson(patientRow(id)!)), headers: _json);
  });

  router.put('/patients/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final p = patientRow(id);
    if (p == null) return notFound('Patient not found', code: 'lis_patient_not_found');
    final (f, err) = patientFields(await body(request));
    if (err != null) return err;
    db.execute('''
      UPDATE lab_patients SET pid = ?, mrn = ?, name_en = ?, name_ar = ?, gender = ?, dob = ?, phone = ?, category = ?,
        doctor = ?, clinic = ?, address = ?, state = ?, notes = ?, updated_by = ?, updated_at = datetime('now') WHERE id = ?;
    ''', [...f!, userOf(request)!.username, p['id']]);
    audit(request, 'PATIENT_UPDATED', '${p['code']} ${f[2]}');
    return Response.ok(jsonEncode(patientJson(patientRow(p['id'])!)), headers: _json);
  });

  // ------------------------------------------------------------ samples

  Map decodeMap(Object? v) {
    if (v == null) return {};
    try {
      final d = jsonDecode(v as String);
      return d is Map ? d : {};
    } catch (_) {
      return {};
    }
  }

  List decodeList(Object? v) {
    if (v == null) return [];
    try {
      final d = jsonDecode(v as String);
      return d is List ? d : [];
    } catch (_) {
      return [];
    }
  }

  const sampleSelect = '''
    SELECT r.*, lp.code AS lp_code, lp.name_ar AS lp_name_ar, lp.dob AS lp_dob, lp.category AS lp_category,
      lp.mrn AS lp_mrn, lp.clinic AS lp_clinic,
      inv.number AS inv_number, inv.total AS inv_total, inv.paid AS inv_paid, inv.status AS inv_status
    FROM lab_reports r LEFT JOIN lab_patients lp ON lp.id = r.lab_patient_id
    LEFT JOIN invoices inv ON inv.id = r.invoice_id
  ''';

  /// Before 1.28 a report had no status and its results were final.
  bool legacy(Row r) => r['status'] == null;

  Map<String, dynamic> stagesOf(Row r) {
    final results = decodeMap(r['results']);
    final saved = decodeMap(r['stages']);
    return {
      for (final k in {...results.keys.map((k) => '$k'), ...saved.keys.map((k) => '$k')})
        k: saved[k] is Map ? saved[k] : {'stage': legacy(r) ? 'released' : 'draft'},
    };
  }

  Map<String, dynamic> sampleJson(Row r) => {
        'id': r['id'],
        'sampleId': r['sample_id'],
        'barcode': r['barcode'],
        'labPatientId': r['lab_patient_id'],
        'patientCode': r['lp_code'],
        'pid': r['pid'],
        'patientName': r['patient_name'],
        'nameAr': r['lp_name_ar'],
        'dob': r['lp_dob'],
        'mrn': r['lp_mrn'],
        'category': r['lp_category'],
        'clinic': r['lp_clinic'],
        'age': r['age'],
        'ageUnit': r['age_unit'],
        'gender': r['gender'],
        'doctor': r['doctor'],
        'phone': r['phone'],
        'day': r['day'],
        'specimen': r['specimen'],
        'priority': r['priority'] ?? 'Routine',
        'location': r['location'],
        'status': r['status'] ?? 'Completed',
        'legacy': legacy(r),
        'panels': decodeList(r['panels']),
        'tests': decodeList(r['tests']),
        'results': decodeMap(r['results']),
        'stages': stagesOf(r),
        'notes': r['notes'],
        'interpretation': r['interpretation'],
        'collectedAt': r['collected_at'],
        'receivedAt': r['received_at'],
        'releasedAt': r['released_at'],
        'rejectReason': r['reject_reason'],
        'fee': r['fee'],
        // Once invoiced, Billing's invoice says what was paid.
        'paid': r['invoice_id'] != null ? r['inv_status'] == 'paid' : r['paid'] == 1,
        'invoiceId': r['invoice_id'],
        'invoiceNumber': r['inv_number'],
        'invoiceTotal': r['inv_total'],
        'invoicePaid': r['inv_paid'],
        'invoiceStatus': r['inv_status'],
        'orderIds': decodeList(r['order_ids']),
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'updatedAt': r['updated_at'],
      };

  Row? sampleRow(Object? id) => db.select('$sampleSelect WHERE r.id = ? AND r.deleted_at IS NULL;',
      [id is String ? int.tryParse(id) : id]).firstOrNull;

  Response sampleResponse(int id, {int status = 200}) =>
      Response(status, body: jsonEncode(sampleJson(sampleRow(id)!)), headers: _json);

  router.get('/samples', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = ['r.deleted_at IS NULL'];
    final args = <Object?>[];
    final status = q['status'] ?? '';
    if (status.isNotEmpty) {
      if (!lisStatuses.contains(status)) return badRequest('Invalid status', code: 'invalid_input');
      where.add(status == 'Completed' ? "COALESCE(r.status, 'Completed') = ?" : 'r.status = ?');
      args.add(status);
    }
    if ((q['patient'] ?? '').isNotEmpty) {
      where.add('r.lab_patient_id = ?');
      args.add(int.tryParse(q['patient']!));
    }
    if ((q['day'] ?? '').isNotEmpty) {
      where.add('r.day = ?');
      args.add(q['day']);
    }
    // 1.29.1: a period, by the sample's day (YYYY-MM-DD, both ends included).
    for (final (k, op) in [('from', '>='), ('to', '<=')]) {
      final v = q[k] ?? '';
      if (v.isEmpty) continue;
      if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(v)) return badRequest('Invalid $k', code: 'invalid_input');
      where.add('r.day $op ?');
      args.add(v);
    }
    // Waiting for verification: a new-style sample not completed or rejected.
    if (q['pending'] == '1') where.add("r.status IS NOT NULL AND r.status NOT IN ('Completed', 'Stored', 'Rejected')");
    final text = (q['q'] ?? '').trim().toLowerCase();
    if (text.isNotEmpty) {
      where.add("(LOWER(r.patient_name) LIKE ? OR LOWER(COALESCE(r.sample_id, '')) LIKE ? OR LOWER(COALESCE(r.barcode, '')) LIKE ? "
          "OR COALESCE(r.phone, '') LIKE ? OR COALESCE(lp.name_ar, '') LIKE ? OR LOWER(COALESCE(lp.code, '')) LIKE ?)");
      args.addAll(List.filled(6, '%$text%'));
    }
    final limit = (int.tryParse(q['limit'] ?? '') ?? 300).clamp(1, 5000);
    final rows = db.select('$sampleSelect WHERE ${where.join(' AND ')} ORDER BY r.id DESC LIMIT $limit;', args);
    // 1.29.2: brief=1 leaves out the results, stages and texts, for
    // counting (the period report): a month is a few hundred KB, not MB.
    final brief = q['brief'] == '1';
    return Response.ok(
        jsonEncode([
          for (final r in rows)
            if (brief) {
              for (final e in sampleJson(r).entries)
                if (!const {'results', 'stages', 'notes', 'interpretation', 'panels'}.contains(e.key)) e.key: e.value,
            } else
              sampleJson(r)
        ]),
        headers: _json);
  });

  router.get('/samples/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = sampleRow(id);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    return Response.ok(jsonEncode(sampleJson(r)), headers: _json);
  });

  int? ageYears(String? dob) {
    if (dob == null) return null;
    final d = DateTime.tryParse(dob);
    if (d == null) return null;
    final now = DateTime.now();
    var y = now.year - d.year;
    if (now.month < d.month || (now.month == d.month && now.day < d.day)) y--;
    return y < 0 ? 0 : y;
  }

  List<int> testIds(Object? v) => [
        for (final x in (v as List?) ?? const [])
          if (int.tryParse('$x') != null) int.parse('$x')
      ];

  /// The price of each lab test, from the price list (active prices linked to a test).
  Map<int, (int, int, String)> prices() {
    final out = <int, (int, int, String)>{};
    for (final r in db.select(
        'SELECT id, name, price, lab_test_id FROM billing_services WHERE lab_test_id IS NOT NULL AND active = 1 ORDER BY id;')) {
      out.putIfAbsent(r['lab_test_id'] as int, () => (r['id'] as int, r['price'] as int, r['name'] as String));
    }
    return out;
  }

  int? feeOf(List<int> tests) {
    final p = prices();
    final priced = tests.where(p.containsKey).toList();
    return priced.isEmpty ? null : priced.fold<int>(0, (a, t) => a + p[t]!.$2);
  }

  /// Makes the sample's invoice (patient-linked, or an outside patient's),
  /// one line per priced test. Returns an error message or null.
  String? invoiceSample(int id, String user) {
    final r = sampleRow(id)!;
    if (r['invoice_id'] != null) return 'This sample already has an invoice';
    if (decodeList(r['order_ids']).isNotEmpty) return 'Ward orders are charged on the stay invoice';
    final p = prices();
    final tests = testIds(decodeList(r['tests'])).where(p.containsKey).toList();
    if (tests.isEmpty) return 'None of these tests has a price in the price list';
    final pid = r['pid'] as String?;
    final hospital = pid != null && db.select('SELECT 1 FROM patients WHERE pid = ? AND hidden = 0;', [pid]).isNotEmpty;
    final number = nextMoneyNumber(db, 'INV');
    final sex = r['gender'] == 'Female' ? 'F' : 'M';
    db.execute('''
      INSERT INTO invoices (number, pid, notes, created_by, is_outside, outside_name, outside_phone, outside_age, outside_sex, outside_note)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    ''', [
      number, hospital ? pid : 'OUT-$number', 'Lab ${r['sample_id']}', user, hospital ? 0 : 1,
      hospital ? null : r['patient_name'], hospital ? null : r['phone'], hospital ? null : r['age'], hospital ? null : sex,
      hospital ? null : 'Lab ${r['sample_id']}',
    ]);
    final inv = db.lastInsertRowId;
    for (final t in tests) {
      final (serviceId, price, name) = p[t]!;
      db.execute('INSERT INTO invoice_items (invoice_id, service_id, description, qty, unit_price, line_total) VALUES (?, ?, ?, 1, ?, ?);',
          [inv, serviceId, name, price, price]);
    }
    recalcInvoice(db, inv);
    final total = db.select('SELECT total FROM invoices WHERE id = ?;', [inv]).first['total'] as int;
    db.execute('UPDATE lab_reports SET invoice_id = ?, fee = ? WHERE id = ?;', [inv, total, id]);
    billingAudit(db, inv, 'Created', '$number · ${tests.length} items · total $total (lab ${r['sample_id']})', user);
    return null;
  }

  router.get('/prices', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode({for (final e in prices().entries) '${e.key}': e.value.$2}), headers: _json);
  });

  router.post('/samples/<id>/invoice', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = sampleRow(id);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    final err = inTransaction(db, () {
      final e = invoiceSample(r['id'] as int, userOf(request)!.username);
      if (e == null) {
        final n = sampleRow(r['id'])!;
        audit(request, 'INVOICED', '${r['sample_id']} → ${n['inv_number']} (${n['inv_total']})', r['id'] as int);
      }
      return e;
    });
    if (err != null) return badRequest(err, code: 'lis_cannot_invoice');
    return sampleResponse(r['id'] as int);
  });

  router.post('/samples', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final b = await body(request);
    final p = patientRow(b['labPatientId']);
    if (p == null) return notFound('Choose a registered patient', code: 'lis_patient_not_found');
    final tests = testIds(b['tests']);
    if (tests.isEmpty) return badRequest('Choose at least one test', code: 'lis_tests_required');
    final known = {for (final t in db.select('SELECT id FROM lab_tests;')) t['id'] as int};
    if (tests.any((t) => !known.contains(t))) return badRequest('Unknown test', code: 'invalid_input');
    final priority = str(b['priority']) ?? 'Routine';
    if (!lisPriorities.contains(priority)) return badRequest('Invalid priority', code: 'invalid_input');
    final status = str(b['status']) ?? 'Collected';
    if (!const ['Ordered', 'Collected', 'Received', 'Accepted'].contains(status)) {
      return badRequest('Invalid status', code: 'invalid_input');
    }
    final orderIds = testIds(b['orderIds']);
    // Age as the report prints it: years, or months / days for a baby.
    String? age;
    var unit = 'Years';
    final dob = DateTime.tryParse('${p['dob'] ?? ''}');
    if (dob != null) {
      final days = DateTime.now().difference(dob).inDays;
      final years = ageYears(p['dob'] as String?)!;
      if (years >= 1) {
        age = '$years';
      } else if (days >= 31) {
        age = '${(days / 30.4).floor()}';
        unit = 'Months';
      } else {
        age = '$days';
        unit = 'Days';
      }
    }
    final years = ageYears(p['dob'] as String?);
    final profile = years != null && years < 14 ? 'Child' : p['gender'] as String;
    final now = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    final day = '${now.year}-${two(now.month)}-${two(now.day)}';
    final user = userOf(request)!.username;
    final id = inTransaction(db, () {
      final sampleId = nextCode('SMP');
      db.execute('''
        INSERT INTO lab_reports (sample_id, barcode, lab_patient_id, pid, patient_name, age, age_unit, gender, doctor, phone,
          day, panels, results, notes, created_by, specimen, priority, location, status, tests, stages, order_ids,
          collected_at, received_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '{}', ?, ?, ?, ?, ?, ?, ?, '{}', ?,
          ${status == 'Ordered' ? 'NULL' : "datetime('now')"}, ${const ['Received', 'Accepted'].contains(status) ? "datetime('now')" : 'NULL'});
      ''', [
        sampleId, nextBarcode(), p['id'], p['pid'], p['name_en'], age, unit, profile, p['doctor'], p['phone'], day,
        jsonEncode([for (final x in (b['panels'] as List?) ?? const []) '$x']), str(b['notes'], 4000), user,
        str(b['specimen'], 100), priority, str(b['location'], 100), status, jsonEncode(tests),
        jsonEncode(orderIds),
      ]);
      final id = db.lastInsertRowId;
      db.execute('UPDATE lab_reports SET fee = ? WHERE id = ?;', [orderIds.isEmpty ? feeOf(tests) : null, id]);
      audit(request, 'SAMPLE_CREATED', '$sampleId for ${p['code']} ${p['name_en']}: ${tests.length} test(s), $priority', id);
      if (orderIds.isNotEmpty) {
        audit(request, 'HIS_ORDER_PULLED', '${orderIds.length} ward order(s) for ${p['pid'] ?? p['code']} → $sampleId', id);
      } else if (b['invoice'] != false && settings()['autoInvoice'] == true && feeOf(tests) != null) {
        if (invoiceSample(id, user) == null) {
          final n = sampleRow(id)!;
          audit(request, 'INVOICED', '$sampleId → ${n['inv_number']} (${n['inv_total']})', id);
        }
      }
      return id;
    });
    return sampleResponse(id, status: 201);
  });

  router.post('/samples/<id>/status', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = sampleRow(id);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    final b = await body(request);
    final status = str(b['status']) ?? '';
    if (!lisStatuses.contains(status)) return badRequest('Invalid status', code: 'invalid_input');
    final reason = str(b['reason'], 300);
    if (status == 'Rejected' && reason == null) return badRequest('A reason is required', code: 'reason_required');
    final stamp = {
      'Collected': 'collected_at = COALESCE(collected_at, datetime(\'now\')),',
      'Received': 'received_at = COALESCE(received_at, datetime(\'now\')),',
      'Accepted': 'received_at = COALESCE(received_at, datetime(\'now\')),',
    }[status] ?? '';
    db.execute('''
      UPDATE lab_reports SET status = ?, $stamp reject_reason = ?, updated_by = ?, updated_at = datetime('now') WHERE id = ?;
    ''', [status, status == 'Rejected' ? reason : null, userOf(request)!.username, r['id']]);
    audit(request, status == 'Rejected' ? 'SAMPLE_REJECTED' : 'SAMPLE_STATUS',
        '${r['sample_id']} → $status${reason != null ? ': $reason' : ''}', r['id'] as int);
    return sampleResponse(r['id'] as int);
  });

  /// The sample is completed once every result it has is released.
  void completeIfReleased(int id) {
    final r = sampleRow(id)!;
    final st = stagesOf(r);
    final results = decodeMap(r['results']);
    if (results.isEmpty) return;
    if (results.keys.every((k) => (st['$k'] as Map?)?['stage'] == 'released') && r['status'] != 'Completed' && r['status'] != 'Stored') {
      db.execute("UPDATE lab_reports SET status = 'Completed', released_at = datetime('now') WHERE id = ?;", [id]);
    }
  }

  router.put('/samples/<id>/results', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = sampleRow(id);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    if (r['status'] == 'Rejected') return badRequest('This sample was rejected', code: 'lis_sample_rejected');
    final b = await body(request);
    // 1.28.1: results are written once and are final (released) at once,
    // to print; a final result can be corrected the same way (audited).
    final stage = str(b['stage']) ?? 'draft';
    if (!const ['draft', 'review', 'released'].contains(stage)) return badRequest('Invalid stage', code: 'invalid_input');
    final user = userOf(request)!.username;
    final results = Map<String, dynamic>.from(decodeMap(r['results']));
    final stages = Map<String, dynamic>.from(stagesOf(r));
    final tests = <int>[];
    for (final t in [...testIds(decodeList(r['tests'])), ...testIds(b['addTests'])]) {
      if (!tests.contains(t)) tests.add(t);
    }
    final raw = b['results'];
    var changed = 0;
    var locked = 0;
    if (raw is Map) {
      for (final e in raw.entries) {
        final k = '${e.key}';
        final v = str(e.value) ?? '';
        if ((stages[k] as Map?)?['stage'] == 'released' && stage != 'released') {
          if (v != '${results[k] ?? ''}') locked++;
          continue;
        }
        if (v.isEmpty) {
          if (results.remove(k) != null) changed++;
          stages.remove(k);
          continue;
        }
        if (int.tryParse(k) != null && !tests.contains(int.parse(k))) tests.add(int.parse(k));
        final now = DateTime.now().toUtc().toIso8601String();
        if ('${results[k] ?? ''}' != v) {
          final old = results[k];
          results[k] = v;
          stages[k] = {
            'stage': stage, 'by': user, 'at': now,
            if (stage == 'released') 'releasedBy': user,
            if (stage == 'released' && old != null && (stages[k] as Map?)?['stage'] == 'released') 'note': 'Corrected from $old',
          };
          changed++;
        } else if ((stages[k] as Map?)?['stage'] != stage && lisStages.indexOf(stage) > lisStages.indexOf('${(stages[k] as Map?)?['stage'] ?? 'draft'}')) {
          stages[k] = {...(stages[k] as Map? ?? {}), 'stage': stage, if (stage == 'released') 'releasedBy': user, '${stage}At': now};
          changed++;
        }
      }
    }
    final status = const ['Ordered', 'Collected', 'Received', 'Accepted'].contains(r['status']) && results.isNotEmpty
        ? 'Processing'
        : r['status'];
    inTransaction(db, () {
      db.execute('''
        UPDATE lab_reports SET results = ?, stages = ?, tests = ?, status = ?, notes = ?, interpretation = ?,
          received_at = COALESCE(received_at, datetime('now')), updated_by = ?, updated_at = datetime('now') WHERE id = ?;
      ''', [
        jsonEncode(results), jsonEncode(stages), jsonEncode(tests), status,
        b.containsKey('notes') ? str(b['notes'], 4000) : r['notes'],
        b.containsKey('interpretation') ? str(b['interpretation'], 4000) : r['interpretation'],
        user, r['id'],
      ]);
      // Critical (panic) values: logged once per test and value.
      for (final c in (b['criticals'] as List?) ?? const []) {
        if (c is! Map) continue;
        final name = str(c['testName']);
        final value = str(c['value']);
        if (name == null || value == null) continue;
        final tid = int.tryParse('${c['testId']}');
        final had = db.select('SELECT 1 FROM lab_critical WHERE report_id = ? AND test_name = ? AND value = ?;',
            [r['id'], name, value]);
        if (had.isNotEmpty) continue;
        db.execute('INSERT INTO lab_critical (report_id, test_id, test_name, value, flag, limits, detected_by) VALUES (?, ?, ?, ?, ?, ?, ?);',
            [r['id'], tid, name, value, str(c['flag'], 4), str(c['limits'], 100), user]);
        audit(request, 'CRITICAL_DETECTED', '$name $value (${str(c['flag'], 4) ?? ''}) on ${r['sample_id']}', r['id'] as int);
      }
      audit(request, stage == 'released' ? 'RESULTS_FINAL' : 'RESULTS_SAVED',
          '${r['sample_id']}: $changed result(s) as $stage${locked > 0 ? ', $locked released left unchanged' : ''}', r['id'] as int);
      completeIfReleased(r['id'] as int);
    });
    return sampleResponse(r['id'] as int);
  });

  router.post('/samples/<id>/verify', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = sampleRow(id);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    final b = await body(request);
    final stage = str(b['stage']) ?? '';
    if (!const ['verified', 'released'].contains(stage)) return badRequest('Invalid stage', code: 'invalid_input');
    final u = userOf(request)!;
    if (stage == 'released' && !canRelease(u)) {
      return apiError(403, 'lis_cannot_release', 'Only the lab director or a pathologist may release results');
    }
    if (stage == 'verified' && !canVerify(u)) {
      return apiError(403, 'lis_cannot_verify', 'Your account may not verify results');
    }
    final only = b['testIds'] is List ? testIds(b['testIds']).map((x) => '$x').toSet() : null;
    final results = decodeMap(r['results']);
    final stages = Map<String, dynamic>.from(stagesOf(r));
    var n = 0;
    for (final k in results.keys.map((k) => '$k')) {
      if (only != null && !only.contains(k)) continue;
      final cur = (stages[k] as Map?) ?? {};
      if (cur['stage'] == 'released') continue;
      if (stage == 'verified' && cur['stage'] == 'verified') continue;
      stages[k] = {
        ...cur,
        'stage': stage,
        if (stage == 'verified') 'verifiedBy': u.username,
        if (stage == 'released') 'releasedBy': u.username,
        if (stage == 'released' && cur['verifiedBy'] == null) 'verifiedBy': u.username,
        '${stage}At': DateTime.now().toUtc().toIso8601String(),
      };
      n++;
    }
    if (n == 0) return badRequest('Nothing to verify', code: 'lis_nothing_to_verify');
    inTransaction(db, () {
      db.execute("UPDATE lab_reports SET stages = ?, updated_by = ?, updated_at = datetime('now') WHERE id = ?;",
          [jsonEncode(stages), u.username, r['id']]);
      completeIfReleased(r['id'] as int);
      audit(request, stage == 'released' ? 'RESULTS_RELEASED' : 'RESULTS_VERIFIED', '${r['sample_id']}: $n result(s)',
          r['id'] as int);
    });
    return sampleResponse(r['id'] as int);
  });

  router.post('/samples/<id>/amend', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = sampleRow(id);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    final u = userOf(request)!;
    if (!canRelease(u)) return apiError(403, 'lis_cannot_release', 'Only the lab director or a pathologist may amend released results');
    final b = await body(request);
    final k = '${b['testId'] ?? ''}';
    final value = str(b['value']);
    final reason = str(b['reason'], 300);
    if (value == null || reason == null) return badRequest('The value and the reason are required', code: 'reason_required');
    final results = Map<String, dynamic>.from(decodeMap(r['results']));
    final stages = Map<String, dynamic>.from(stagesOf(r));
    if ((stages[k] as Map?)?['stage'] != 'released') return badRequest('Only released results are amended', code: 'lis_not_released');
    final old = '${results[k]}';
    results[k] = value;
    final amendments = [...((stages[k] as Map)['amendments'] as List? ?? const []),
      {'from': old, 'to': value, 'reason': reason, 'by': u.username, 'at': DateTime.now().toUtc().toIso8601String()}];
    stages[k] = {...(stages[k] as Map), 'amendments': amendments, 'note': 'Amended from $old: $reason'};
    inTransaction(db, () {
      db.execute("UPDATE lab_reports SET results = ?, stages = ?, updated_by = ?, updated_at = datetime('now') WHERE id = ?;",
          [jsonEncode(results), jsonEncode(stages), u.username, r['id']]);
      final test = db.select('SELECT name FROM lab_tests WHERE id = ?;', [int.tryParse(k)]).firstOrNull;
      audit(request, 'RESULT_AMENDED', '${test?['name'] ?? k} on ${r['sample_id']}: "$old" → "$value". Reason: $reason', r['id'] as int);
    });
    return sampleResponse(r['id'] as int);
  });

  router.put('/samples/<id>/billing', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = sampleRow(id);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    if (r['invoice_id'] != null) return badRequest('This sample is invoiced: Billing takes the payment', code: 'lis_invoiced');
    final b = await body(request);
    final fee = b.containsKey('fee') ? (b['fee'] == null ? null : int.tryParse('${b['fee']}')) : r['fee'];
    if (fee != null && (fee < 0 || fee > 100000000)) return badRequest('The amount is not valid', code: 'invalid_input');
    final paid = b.containsKey('paid') ? (b['paid'] == true ? 1 : 0) : r['paid'];
    db.execute("UPDATE lab_reports SET fee = ?, paid = ?, updated_at = datetime('now') WHERE id = ?;", [fee, paid, r['id']]);
    audit(request, 'BILLING', '${r['sample_id']}: ${fee ?? '—'} ${paid == 1 ? 'paid' : 'unpaid'}', r['id'] as int);
    return sampleResponse(r['id'] as int);
  });

  // ------------------------------------------------------------ critical log

  Map<String, dynamic> criticalJson(Row c) => {
        'id': c['id'],
        'sampleDbId': c['report_id'],
        'sampleId': c['sample_id'],
        'patientName': c['patient_name'],
        'phone': c['phone'],
        'doctor': c['doctor'],
        'testId': c['test_id'],
        'testName': c['test_name'],
        'value': c['value'],
        'flag': c['flag'],
        'limits': c['limits'],
        'detectedBy': c['detected_by'],
        'detectedAt': c['detected_at'],
        'acknowledged': c['acknowledged'] == 1,
        'contacted': c['contacted'],
        'method': c['method'],
        'readBack': c['read_back'] == 1,
        'documentedBy': c['documented_by'],
        'acknowledgedAt': c['acknowledged_at'],
      };

  router.get('/critical', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final all = request.url.queryParameters['all'] == '1';
    final rows = db.select('''
      SELECT c.*, r.sample_id, r.patient_name, r.phone, r.doctor FROM lab_critical c JOIN lab_reports r ON r.id = c.report_id
      ${all ? '' : 'WHERE c.acknowledged = 0'} ORDER BY c.acknowledged, c.id DESC LIMIT 500;
    ''');
    return Response.ok(jsonEncode(rows.map(criticalJson).toList()), headers: _json);
  });

  router.post('/critical/<id>/ack', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final c = db.select('SELECT c.*, r.sample_id FROM lab_critical c JOIN lab_reports r ON r.id = c.report_id WHERE c.id = ?;',
        [int.tryParse(id)]).firstOrNull;
    if (c == null) return notFound('Not found', code: 'lis_critical_not_found');
    if (c['acknowledged'] == 1) return badRequest('Already documented', code: 'lis_already_acknowledged');
    final b = await body(request);
    final who = str(b['contacted']);
    if (who == null) return badRequest('Who was told is required', code: 'lis_contact_required');
    if (b['readBack'] != true) return badRequest('The read-back must be confirmed', code: 'lis_readback_required');
    final method = str(b['method'], 60) ?? 'Phone';
    db.execute('''
      UPDATE lab_critical SET acknowledged = 1, contacted = ?, method = ?, read_back = 1, documented_by = ?,
        acknowledged_at = datetime('now') WHERE id = ?;
    ''', [who, method, userOf(request)!.username, c['id']]);
    audit(request, 'CRITICAL_READBACK', '${c['test_name']} ${c['value']} on ${c['sample_id']}: told $who ($method), read back',
        c['report_id'] as int);
    final row = db.select('''
      SELECT c.*, r.sample_id, r.patient_name, r.phone, r.doctor FROM lab_critical c JOIN lab_reports r ON r.id = c.report_id WHERE c.id = ?;
    ''', [c['id']]).first;
    return Response.ok(jsonEncode(criticalJson(row)), headers: _json);
  });

  // ------------------------------------------------------------ microbiology

  Map<String, dynamic> cultureJson(Row c) => {
        'sampleDbId': c['report_id'],
        'sampleId': c['sample_id'],
        'patientName': c['patient_name'],
        'specimen': c['specimen'],
        'stage': c['stage'],
        'organism': c['organism'],
        'colonyCount': c['colony_count'],
        'standard': c['standard'],
        'morphology': c['morphology'],
        'antibiotics': decodeList(c['antibiotics']),
        'updatedBy': c['updated_by'],
        'updatedAt': c['updated_at'],
      };

  router.get('/cultures', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final rows = db.select('''
      SELECT c.*, r.sample_id, r.patient_name, r.specimen FROM lab_cultures c JOIN lab_reports r ON r.id = c.report_id
      WHERE r.deleted_at IS NULL ORDER BY c.updated_at DESC LIMIT 1000;
    ''');
    return Response.ok(jsonEncode(rows.map(cultureJson).toList()), headers: _json);
  });

  router.put('/cultures/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = sampleRow(id);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    final b = await body(request);
    final abx = <Map<String, String>>[];
    for (final a in (b['antibiotics'] as List?) ?? const []) {
      if (a is! Map) continue;
      final agent = str(a['agent'], 80);
      if (agent == null) continue;
      final call = str(a['call'], 2) ?? '';
      if (!const ['S', 'I', 'R', ''].contains(call)) return badRequest('S, I or R', code: 'invalid_input');
      abx.add({'agent': agent, 'mic': str(a['mic'], 30) ?? '', 'method': str(a['method'], 60) ?? '', 'call': call});
    }
    db.execute('''
      INSERT INTO lab_cultures (report_id, stage, organism, colony_count, standard, morphology, antibiotics, updated_by, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))
      ON CONFLICT(report_id) DO UPDATE SET stage = excluded.stage, organism = excluded.organism,
        colony_count = excluded.colony_count, standard = excluded.standard, morphology = excluded.morphology,
        antibiotics = excluded.antibiotics, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
    ''', [r['id'], str(b['stage'], 80), str(b['organism'], 120), str(b['colonyCount'], 120), str(b['standard'], 80),
      str(b['morphology'], 1000), jsonEncode(abx), userOf(request)!.username]);
    audit(request, 'CULTURE_SAVED', '${r['sample_id']}: ${str(b['organism'], 120) ?? 'no organism'} · ${str(b['stage'], 80) ?? ''} · ${abx.length} antibiotic(s)',
        r['id'] as int);
    final row = db.select('''
      SELECT c.*, r.sample_id, r.patient_name, r.specimen FROM lab_cultures c JOIN lab_reports r ON r.id = c.report_id WHERE c.report_id = ?;
    ''', [r['id']]).first;
    return Response.ok(jsonEncode(cultureJson(row)), headers: _json);
  });

  // ------------------------------------------------------------ quality control

  /// The Westgard rules on the run just added (the last of [z]).
  String westgard(List<double> z) {
    if (z.isEmpty) return 'Pass';
    final last = z.last;
    final prev = z.length > 1 ? z[z.length - 2] : 0.0;
    if (last.abs() > 3) return '1-3s';
    if (z.length >= 2 && ((last > 2 && prev > 2) || (last < -2 && prev < -2))) return '2-2s';
    if (z.length >= 2 && ((last > 2 && prev < -2) || (last < -2 && prev > 2))) return 'R-4s';
    if (z.length >= 4) {
      final four = z.sublist(z.length - 4);
      if (four.every((x) => x > 1) || four.every((x) => x < -1)) return '4-1s';
    }
    if (z.length >= 10) {
      final ten = z.sublist(z.length - 10);
      if (ten.every((x) => x > 0) || ten.every((x) => x < 0)) return '10x';
    }
    if (last.abs() > 2) return '1-2s';
    return 'Pass';
  }

  Map<String, dynamic> lotJson(Row l) => {
        'id': l['id'],
        'name': l['name'],
        'lot': l['lot'],
        'expiry': l['expiry'],
        'mean': l['mean'],
        'sd': l['sd'],
        'unit': l['unit'],
        'analyzer': l['analyzer'],
        'active': l['active'] == 1,
        'runs': [
          for (final r in db.select('SELECT * FROM lab_qc_runs WHERE lot_id = ? ORDER BY id;', [l['id']]))
            {
              'id': r['id'],
              'value': r['value'],
              'z': r['z'],
              'rule': r['rule'],
              'analyzer': r['analyzer'],
              'note': r['note'],
              'tech': r['tech'],
              'at': r['at'],
            }
        ],
      };

  (List<Object?>?, Response?) lotFields(Map b) {
    final name = str(b['name']);
    if (name == null) return (null, badRequest('Enter the control material', code: 'name_required'));
    final mean = double.tryParse('${b['mean'] ?? ''}');
    final sd = double.tryParse('${b['sd'] ?? ''}');
    if (mean == null || sd == null || sd <= 0) return (null, badRequest('Enter the mean and a standard deviation above 0', code: 'invalid_input'));
    return ([name, str(b['lot'], 60), str(b['expiry'], 10), mean, sd, str(b['unit'], 30), str(b['analyzer'], 100)], null);
  }

  router.get('/qc', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM lab_qc_lots ORDER BY active DESC, id;');
    return Response.ok(jsonEncode(rows.map(lotJson).toList()), headers: _json);
  });

  router.post('/qc', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final (f, err) = lotFields(await body(request));
    if (err != null) return err;
    db.execute('INSERT INTO lab_qc_lots (name, lot, expiry, mean, sd, unit, analyzer, created_by) VALUES (?, ?, ?, ?, ?, ?, ?, ?);',
        [...f!, userOf(request)!.username]);
    final id = db.lastInsertRowId;
    audit(request, 'QC_LOT_ADDED', '${f[0]} ${f[1] ?? ''}');
    return Response(201, body: jsonEncode(lotJson(db.select('SELECT * FROM lab_qc_lots WHERE id = ?;', [id]).first)), headers: _json);
  });

  router.put('/qc/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final l = db.select('SELECT * FROM lab_qc_lots WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (l == null) return notFound('Not found', code: 'lis_qc_not_found');
    final b = await body(request);
    final (f, err) = lotFields(b);
    if (err != null) return err;
    db.execute('UPDATE lab_qc_lots SET name = ?, lot = ?, expiry = ?, mean = ?, sd = ?, unit = ?, analyzer = ?, active = ? WHERE id = ?;',
        [...f!, b['active'] == false ? 0 : 1, l['id']]);
    audit(request, 'QC_LOT_UPDATED', '${f[0]} ${f[1] ?? ''}');
    return Response.ok(jsonEncode(lotJson(db.select('SELECT * FROM lab_qc_lots WHERE id = ?;', [l['id']]).first)), headers: _json);
  });

  router.post('/qc/<id>/runs', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final l = db.select('SELECT * FROM lab_qc_lots WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (l == null) return notFound('Not found', code: 'lis_qc_not_found');
    final b = await body(request);
    final v = double.tryParse('${b['value'] ?? ''}'.replaceAll(',', '.'));
    if (v == null) return badRequest('Enter the observed value', code: 'invalid_input');
    final mean = (l['mean'] as num).toDouble();
    final sd = (l['sd'] as num).toDouble();
    final z = [
      for (final r in db.select('SELECT z FROM lab_qc_runs WHERE lot_id = ? ORDER BY id;', [l['id']])) (r['z'] as num).toDouble(),
      (v - mean) / sd,
    ];
    final rule = westgard(z);
    db.execute('INSERT INTO lab_qc_runs (lot_id, value, z, rule, analyzer, note, tech) VALUES (?, ?, ?, ?, ?, ?, ?);',
        [l['id'], v, z.last, rule, str(b['analyzer'], 100) ?? l['analyzer'], str(b['note'], 300), userOf(request)!.username]);
    audit(request, rule == 'Pass' || rule == '1-2s' ? 'QC_RUN' : 'QC_REJECTED', '${l['name']}: $v (${z.last.toStringAsFixed(2)} SD) $rule');
    return Response(201, body: jsonEncode(lotJson(l)), headers: _json);
  });

  // ------------------------------------------------------------ analyzers

  Map<String, dynamic> analyzerJson(Row a) => {
        'id': a['id'],
        'name': a['name'],
        'dept': a['dept'],
        'protocol': a['protocol'],
        'status': a['status'],
        'notes': a['notes'],
        'active': a['active'] == 1,
      };

  router.get('/analyzers', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(db.select('SELECT * FROM lab_analyzers ORDER BY active DESC, id;').map(analyzerJson).toList()),
        headers: _json);
  });

  router.post('/analyzers', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final b = await body(request);
    final name = str(b['name'], 100);
    if (name == null) return badRequest('Enter the analyzer', code: 'name_required');
    db.execute('INSERT INTO lab_analyzers (name, dept, protocol, status, notes) VALUES (?, ?, ?, ?, ?);',
        [name, str(b['dept'], 60), str(b['protocol'], 100), str(b['status'], 20) ?? 'Online', str(b['notes'], 300)]);
    final id = db.lastInsertRowId;
    audit(request, 'ANALYZER_ADDED', name);
    return Response(201, body: jsonEncode(analyzerJson(db.select('SELECT * FROM lab_analyzers WHERE id = ?;', [id]).first)), headers: _json);
  });

  router.put('/analyzers/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final a = db.select('SELECT * FROM lab_analyzers WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (a == null) return notFound('Not found', code: 'lis_analyzer_not_found');
    final b = await body(request);
    final name = str(b['name'], 100) ?? a['name'];
    db.execute('UPDATE lab_analyzers SET name = ?, dept = ?, protocol = ?, status = ?, notes = ?, active = ? WHERE id = ?;', [
      name, str(b['dept'], 60), str(b['protocol'], 100), str(b['status'], 20) ?? a['status'], str(b['notes'], 300),
      b['active'] == false ? 0 : 1, a['id'],
    ]);
    audit(request, 'ANALYZER_UPDATED', '$name ${str(b['status'], 20) ?? ''}');
    return Response.ok(jsonEncode(analyzerJson(db.select('SELECT * FROM lab_analyzers WHERE id = ?;', [a['id']]).first)), headers: _json);
  });

  /// A sample by its number or barcode, not rejected.
  Row? sampleByCode(String code) => db.select(
      "$sampleSelect WHERE (r.sample_id = ? OR r.barcode = ?) AND r.deleted_at IS NULL AND COALESCE(r.status, '') != 'Rejected' ORDER BY r.id DESC LIMIT 1;",
      [code, code]).firstOrNull;

  Row? testByCode(String code) =>
      db.select('SELECT * FROM lab_tests WHERE LOWER(code) = LOWER(?) ORDER BY active DESC LIMIT 1;', [code]).firstOrNull;

  /// Puts an analyzer value on a sample for review, unless it is released.
  bool putResult(Row r, Row test, String value, String by) {
    final results = Map<String, dynamic>.from(decodeMap(r['results']));
    final stages = Map<String, dynamic>.from(stagesOf(r));
    final k = '${test['id']}';
    if ((stages[k] as Map?)?['stage'] == 'released') return false;
    final tests = testIds(decodeList(r['tests']));
    if (!tests.contains(test['id'])) tests.add(test['id'] as int);
    results[k] = value;
    stages[k] = {'stage': 'review', 'by': by, 'at': DateTime.now().toUtc().toIso8601String()};
    final status = const ['Ordered', 'Collected', 'Received', 'Accepted'].contains(r['status']) ? 'Processing' : r['status'];
    db.execute("UPDATE lab_reports SET results = ?, stages = ?, tests = ?, status = ?, updated_at = datetime('now') WHERE id = ?;",
        [jsonEncode(results), jsonEncode(stages), jsonEncode(tests), status, r['id']]);
    return true;
  }

  router.post('/import', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final b = await body(request);
    final analyzer = str(b['analyzer'], 100) ?? 'Analyzer';
    final user = userOf(request)!.username;
    var matched = 0;
    var held = 0;
    var skipped = 0;
    final frames = (b['frames'] as List?) ?? const [];
    if (frames.isEmpty) return badRequest('No results found in the message', code: 'lis_nothing_to_import');
    inTransaction(db, () {
      for (final f in frames) {
        if (f is! Map) continue;
        final code = str(f['sample'], 60) ?? '';
        for (final x in (f['results'] as List?) ?? const []) {
          if (x is! Map) continue;
          final tc = str(x['code'], 40);
          final v = str(x['value'], 100);
          if (tc == null || v == null) continue;
          final s = code.isEmpty ? null : sampleByCode(code);
          final t = testByCode(tc);
          if (s != null && t != null) {
            if (putResult(sampleByCode(code)!, t, v, '$analyzer ($user)')) {
              matched++;
            } else {
              skipped++;
            }
          } else {
            db.execute('INSERT INTO lab_unmatched (raw_sample, test_code, value, unit, analyzer, received_by) VALUES (?, ?, ?, ?, ?, ?);',
                [code.isEmpty ? null : code, tc, v, str(x['unit'], 30), analyzer, user]);
            held++;
          }
        }
      }
      audit(request, 'ANALYZER_IMPORT', '$analyzer: $matched matched, $held held for review, $skipped released left unchanged');
    });
    return Response.ok(jsonEncode({'matched': matched, 'held': held, 'skipped': skipped}), headers: _json);
  });

  router.get('/unmatched', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM lab_unmatched WHERE resolved_at IS NULL ORDER BY id DESC LIMIT 500;');
    return Response.ok(
        jsonEncode([
          for (final u in rows)
            {
              'id': u['id'],
              'rawSample': u['raw_sample'],
              'testCode': u['test_code'],
              'value': u['value'],
              'unit': u['unit'],
              'analyzer': u['analyzer'],
              'receivedAt': u['received_at'],
              'receivedBy': u['received_by'],
            }
        ]),
        headers: _json);
  });

  router.post('/unmatched/<id>/assign', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final u = db.select('SELECT * FROM lab_unmatched WHERE id = ? AND resolved_at IS NULL;', [int.tryParse(id)]).firstOrNull;
    if (u == null) return notFound('Not found', code: 'lis_unmatched_not_found');
    final r = sampleRow((await body(request))['sampleId']);
    if (r == null) return notFound('Sample not found', code: 'lis_sample_not_found');
    final t = testByCode(u['test_code'] as String);
    if (t == null) return badRequest('The test code ${u['test_code']} is not in the catalog', code: 'lis_unknown_test');
    final user = userOf(request)!.username;
    final ok = inTransaction(db, () {
      if (!putResult(r, t, u['value'] as String, '${u['analyzer']} ($user)')) return false;
      db.execute("UPDATE lab_unmatched SET resolved_report_id = ?, resolved_by = ?, resolved_at = datetime('now') WHERE id = ?;",
          [r['id'], user, u['id']]);
      audit(request, 'UNMATCHED_ASSIGNED', '${u['test_code']} ${u['value']} (${u['raw_sample'] ?? 'no sample ID'}) → ${r['sample_id']}',
          r['id'] as int);
      return true;
    });
    if (!ok) return badRequest('That result is already released on the sample', code: 'lis_not_released');
    return sampleResponse(r['id'] as int);
  });

  router.delete('/unmatched/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final u = db.select('SELECT * FROM lab_unmatched WHERE id = ? AND resolved_at IS NULL;', [int.tryParse(id)]).firstOrNull;
    if (u == null) return notFound('Not found', code: 'lis_unmatched_not_found');
    db.execute("UPDATE lab_unmatched SET discarded = 1, resolved_by = ?, resolved_at = datetime('now') WHERE id = ?;",
        [userOf(request)!.username, u['id']]);
    audit(request, 'UNMATCHED_DISCARDED', '${u['test_code']} ${u['value']} (${u['raw_sample'] ?? 'no sample ID'})');
    return Response.ok('{"ok":true}', headers: _json);
  });

  // ------------------------------------------------------------ reagents

  Map<String, dynamic> itemJson(Row i) => {
        'id': i['id'],
        'code': i['code'],
        'name': i['name'],
        'lot': i['lot'],
        'expiry': i['expiry'],
        'qty': i['qty'],
        'minQty': i['min_qty'],
        'unit': i['unit'],
        'active': i['active'] == 1,
      };

  (List<Object?>?, Response?) itemFields(Map b) {
    final name = str(b['name'], 150);
    if (name == null) return (null, badRequest('Enter the item', code: 'name_required'));
    final qty = int.tryParse('${b['qty'] ?? 0}');
    final min = int.tryParse('${b['minQty'] ?? 0}');
    if (qty == null || qty < 0 || min == null || min < 0) return (null, badRequest('The quantities are not valid', code: 'invalid_input'));
    final expiry = str(b['expiry'], 10);
    if (expiry != null && !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(expiry)) {
      return (null, badRequest('The expiry date is not valid', code: 'invalid_input'));
    }
    return ([str(b['code'], 40), name, str(b['lot'], 60), expiry, qty, min, str(b['unit'], 30)], null);
  }

  router.get('/inventory', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(db.select('SELECT * FROM lab_inventory ORDER BY active DESC, name COLLATE NOCASE;').map(itemJson).toList()),
        headers: _json);
  });

  router.post('/inventory', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final (f, err) = itemFields(await body(request));
    if (err != null) return err;
    db.execute('INSERT INTO lab_inventory (code, name, lot, expiry, qty, min_qty, unit) VALUES (?, ?, ?, ?, ?, ?, ?);', f!);
    final id = db.lastInsertRowId;
    audit(request, 'STOCK_ITEM_ADDED', '${f[1]} lot ${f[2] ?? '—'}: ${f[4]} ${f[6] ?? ''}');
    return Response(201, body: jsonEncode(itemJson(db.select('SELECT * FROM lab_inventory WHERE id = ?;', [id]).first)), headers: _json);
  });

  router.put('/inventory/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final i = db.select('SELECT * FROM lab_inventory WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (i == null) return notFound('Not found', code: 'lis_item_not_found');
    final b = await body(request);
    final (f, err) = itemFields(b);
    if (err != null) return err;
    db.execute('UPDATE lab_inventory SET code = ?, name = ?, lot = ?, expiry = ?, qty = ?, min_qty = ?, unit = ?, active = ? WHERE id = ?;',
        [...f!, b['active'] == false ? 0 : 1, i['id']]);
    audit(request, 'STOCK_ITEM_UPDATED', '${f[1]}: ${f[4]} ${f[6] ?? ''}');
    return Response.ok(jsonEncode(itemJson(db.select('SELECT * FROM lab_inventory WHERE id = ?;', [i['id']]).first)), headers: _json);
  });

  router.post('/inventory/<id>/move', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final i = db.select('SELECT * FROM lab_inventory WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (i == null) return notFound('Not found', code: 'lis_item_not_found');
    final b = await body(request);
    final delta = int.tryParse('${b['delta'] ?? ''}');
    if (delta == null || delta == 0) return badRequest('Enter the quantity', code: 'invalid_input');
    final next = (i['qty'] as int) + delta;
    if (next < 0) return badRequest('Not enough in stock', code: 'lis_not_enough_stock');
    db.execute('UPDATE lab_inventory SET qty = ? WHERE id = ?;', [next, i['id']]);
    audit(request, delta > 0 ? 'STOCK_IN' : 'STOCK_USED', '${i['name']}: ${delta > 0 ? '+' : ''}$delta → $next${str(b['note'], 200) != null ? ' (${str(b['note'], 200)})' : ''}');
    return Response.ok(jsonEncode(itemJson(db.select('SELECT * FROM lab_inventory WHERE id = ?;', [i['id']]).first)), headers: _json);
  });

  // ------------------------------------------------------------ audit, settings, summary

  router.get('/audit', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = (request.url.queryParameters['q'] ?? '').trim().toLowerCase();
    final limit = (int.tryParse(request.url.queryParameters['limit'] ?? '') ?? 300).clamp(1, 2000);
    final rows = q.isEmpty
        ? db.select('SELECT * FROM lab_audit ORDER BY id DESC LIMIT $limit;')
        : db.select(
            'SELECT * FROM lab_audit WHERE LOWER(action) LIKE ? OR LOWER(COALESCE(details, \'\')) LIKE ? OR LOWER(username) LIKE ? ORDER BY id DESC LIMIT $limit;',
            List.filled(3, '%$q%'));
    return Response.ok(
        jsonEncode([
          for (final a in rows)
            {'id': a['id'], 'at': a['at'], 'username': a['username'], 'role': a['role'], 'action': a['action'], 'details': a['details'], 'sampleDbId': a['report_id']}
        ]),
        headers: _json);
  });

  router.get('/settings', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final u = userOf(request)!;
    return Response.ok(jsonEncode({...settings(), 'canRelease': canRelease(u), 'canVerify': canVerify(u)}), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final u = userOf(request);
    if (u == null) return unauthorized();
    if (u.role != 'Admin') return forbidden();
    final b = await body(request);
    List<String> names(Object? v) => [
          for (final x in (v as List?) ?? const [])
            if ('$x'.trim().isNotEmpty) '$x'.trim()
        ];
    final cur = settings();
    final next = {
      'approvers': b.containsKey('approvers') ? names(b['approvers']) : cur['approvers'] as List<String>,
      'verifiers': b.containsKey('verifiers') ? names(b['verifiers']) : cur['verifiers'] as List<String>,
      'autoInvoice': b.containsKey('autoInvoice') ? b['autoInvoice'] != false : cur['autoInvoice'],
    };
    appDb.putSetting('lis_settings', jsonEncode(next));
    audit(request, 'SETTINGS', 'approvers: ${(next['approvers'] as List).join(', ')}; verifiers: ${(next['verifiers'] as List).join(', ')}; auto invoice: ${next['autoInvoice']}');
    return Response.ok(jsonEncode({...next, 'canRelease': canRelease(u), 'canVerify': canVerify(u)}), headers: _json);
  });

  router.get('/summary', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    int n(String sql, [List<Object?> args = const []]) => db.select(sql, args).first.columnAt(0) as int;
    final byStatus = {for (final s in lisStatuses) s: 0};
    for (final r in db.select("SELECT COALESCE(status, 'Completed') AS s, COUNT(*) AS n FROM lab_reports WHERE deleted_at IS NULL GROUP BY 1;")) {
      byStatus[r['s'] as String] = r['n'] as int;
    }
    // Results waiting for verification, in samples still open.
    var pending = 0;
    var inPipeline = 0;
    var ordered = 0;
    for (final r in db.select("$sampleSelect WHERE r.deleted_at IS NULL AND r.status IS NOT NULL AND r.status NOT IN ('Completed', 'Stored', 'Rejected');")) {
      final st = stagesOf(r);
      final results = decodeMap(r['results']);
      pending += results.keys.where((k) => const ['review', 'verified'].contains((st['$k'] as Map?)?['stage'])).length;
      final tests = decodeList(r['tests']);
      ordered += tests.length;
      inPipeline += tests.where((t) => (st['$t'] as Map?)?['stage'] != 'released').length;
    }
    return Response.ok(
        jsonEncode({
          'patients': n('SELECT COUNT(*) FROM lab_patients;'),
          'samples': n('SELECT COUNT(*) FROM lab_reports WHERE deleted_at IS NULL;'),
          'byStatus': byStatus,
          'pendingVerification': pending,
          'testsOpen': ordered,
          'testsInPipeline': inPipeline,
          'criticalOpen': n('SELECT COUNT(*) FROM lab_critical WHERE acknowledged = 0;'),
          'statOpen': n("SELECT COUNT(*) FROM lab_reports WHERE deleted_at IS NULL AND priority IN ('STAT', 'Urgent') AND status IS NOT NULL AND status NOT IN ('Completed', 'Stored', 'Rejected');"),
          'rejectedToday': n("SELECT COUNT(*) FROM lab_audit WHERE action = 'SAMPLE_REJECTED' AND date(at) = date('now');"),
          'unmatched': n('SELECT COUNT(*) FROM lab_unmatched WHERE resolved_at IS NULL;'),
          'lowStock': n('SELECT COUNT(*) FROM lab_inventory WHERE active = 1 AND qty <= min_qty;'),
          'qcRejected': n("SELECT COUNT(*) FROM lab_qc_runs WHERE rule NOT IN ('Pass', '1-2s') AND date(at) = date('now');"),
        }),
        headers: _json);
  });

  return router;
}
