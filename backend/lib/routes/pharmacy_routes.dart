import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/money.dart' show syncStayCharges;
import '../utils/paging.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// Who works in the pharmacy (1.18.0).
const pharmacyStaff = ['Admin', 'Pharmacist'];

/// An Rx's status: paid in cash, a prescription only (no prices), or on
/// an inpatient's account (one charge line on their stay invoice).
const pharmacyStatuses = ['cash', 'rx', 'account'];

/// The pharmacy (الصيدلية, 1.18.0), as in the hospital's prescriptions and
/// invoices program: prescriptions / invoices with their drug lines, the
/// drug list, the pharmacy's patients and walk-ins, and its print
/// settings. No stock: the program keeps none.
///
///   GET  /api/pharmacy/drugs[?includeInactive=true]
///   POST /api/pharmacy/drugs             { name, strength?, form?, dosage?, unitPrice? }
///   PUT  /api/pharmacy/drugs/:id         same + active (a price change waits for Admin, utils/approvals.dart)
///   GET  /api/pharmacy/next-number
///   GET  /api/pharmacy/rx?q=&from=&to=&status=&cancelled=   (paged, newest first) with totals
///   GET  /api/pharmacy/rx/:id
///   POST /api/pharmacy/rx                { day?, pid?, patient, age?, sex?, phone?, doctor?, clinic?,
///                                          pharmacist?, allergy?, status, discount?, taxPct?, notes?,
///                                          lines: [{ drugId?, name, strength?, count, dosage?, unitPrice?, note? }] }
///   PUT  /api/pharmacy/rx/:id            the same (waits for Admin unless Admin)
///   POST /api/pharmacy/rx/:id/cancel     { reason }  (waits for Admin unless Admin)
///   GET  /api/pharmacy/patients?q=       the patients and walk-ins served, with allergy notes
///   GET  /api/pharmacy/lookup?q=         our patients to pick (name, file, age, sex, phone, alerts, in hospital)
///   GET|PUT /api/pharmacy/settings       the prints' paper, template and toggles (PUT: Admin)
///
/// "On account" is for a patient in hospital only: the Rx's total goes on
/// their open stay invoice as "Pharmacy Rx #N" through the stay charges
/// (utils/money.dart), and leaves it if the Rx is cancelled.
Router pharmacyRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!pharmacyStaff.contains(u.role)) return forbidden();
    return null;
  }

  Future<Map> body(Request r) async {
    final text = await r.readAsString();
    if (text.trim().isEmpty) return const {};
    final v = jsonDecode(text);
    return v is Map ? v : const {};
  }

  String? text(Object? v, {int max = 200}) {
    final s = v is String ? v.trim() : (v is num ? '$v' : null);
    if (s == null || s.isEmpty) return null;
    return s.length > max ? s.substring(0, max) : s;
  }

  int money(Object? v) => v is num ? v.round() : (int.tryParse('$v'.trim()) ?? 0);

  Map<String, dynamic> drugJson(Row r) => {
        'id': r['id'],
        'name': r['name'],
        'strength': r['strength'],
        'form': r['form'],
        'dosage': r['dosage'],
        'unitPrice': r['unit_price'],
        'active': r['active'] == 1,
      };

  Map<String, dynamic> rxJson(Row r, {bool lines = true}) => {
        'id': r['id'],
        'number': r['number'],
        'day': r['day'],
        'pid': r['pid'],
        'patient': r['patient'],
        'age': r['age'],
        'sex': r['sex'],
        'phone': r['phone'],
        'doctor': r['doctor'],
        'clinic': r['clinic'],
        'pharmacist': r['pharmacist'],
        'allergy': r['allergy'],
        'status': r['status'],
        'subtotal': r['subtotal'],
        'discount': r['discount'],
        'taxPct': r['tax_pct'],
        'tax': r['tax'],
        'total': r['total'],
        'notes': r['notes'],
        'cancelled': r['cancelled'] == 1,
        'cancelReason': r['cancel_reason'],
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'updatedBy': r['updated_by'],
        'updatedAt': r['updated_at'],
        if (lines)
          'lines': [
            for (final l in db.select('SELECT * FROM pharmacy_rx_lines WHERE rx_id = ? ORDER BY id;', [r['id']]))
              {
                'id': l['id'],
                'drugId': l['drug_id'],
                'name': l['name'],
                'strength': l['strength'],
                'count': l['count'],
                'dosage': l['dosage'],
                'unitPrice': l['unit_price'],
                'total': l['total'],
                'note': l['note'],
              }
          ],
      };

  Row? rxById(Object? id) => db.select('SELECT * FROM pharmacy_rx WHERE id = ?;', [int.tryParse('$id')]).firstOrNull;

  String today() {
    final d = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  int nextNumber() => (db.select('SELECT COALESCE(MAX(number), 0) + 1 AS n FROM pharmacy_rx;').first['n'] as int);

  /// Checks an Rx from [b]; the error, or what to save.
  (Response?, Map<String, Object?>?, List<Map<String, Object?>>?) read(Map b) {
    final status = b['status'] as String? ?? 'cash';
    if (!pharmacyStatuses.contains(status)) {
      return (badRequest('Status must be cash, rx or account', code: 'invalid_input'), null, null);
    }
    final pid = text(b['pid'], max: 40);
    Row? p;
    if (pid != null) {
      p = db.select('SELECT pid, p_name, discharged, hidden FROM patients WHERE pid = ?;', [pid]).firstOrNull;
      if (p == null || p['hidden'] == 1) return (notFound('Patient not found', code: 'patient_not_found'), null, null);
    }
    // On the account of a patient in hospital only.
    if (status == 'account' && (p == null || p['discharged'] == 1)) {
      return (
        badRequest('"On account" is for a patient in hospital', code: 'pharmacy_account_needs_inpatient'),
        null,
        null
      );
    }
    final patient = text(b['patient']) ?? (p?['p_name'] as String?);
    if (patient == null) return (badRequest('Enter the patient\'s name', code: 'name_required'), null, null);
    final raw = (b['lines'] as List? ?? const []).whereType<Map>().toList();
    final lines = <Map<String, Object?>>[];
    for (final l in raw) {
      final name = text(l['name'], max: 150);
      if (name == null) continue;
      final count = money(l['count'] ?? 1);
      final price = status == 'rx' ? 0 : money(l['unitPrice']);
      if (count < 1 || count > 10000 || price < 0) {
        return (badRequest('Check the count and price of $name', code: 'invalid_input'), null, null);
      }
      lines.add({
        'drug_id': l['drugId'] is int ? l['drugId'] : null,
        'name': name,
        'strength': text(l['strength'], max: 60),
        'count': count,
        'dosage': text(l['dosage'], max: 200),
        'unit_price': price,
        'total': count * price,
        'note': text(l['note'], max: 200),
      });
    }
    if (lines.isEmpty) return (badRequest('Add at least one drug', code: 'pharmacy_no_lines'), null, null);
    final subtotal = lines.fold<int>(0, (s, l) => s + (l['total'] as int));
    final discount = status == 'rx' ? 0 : money(b['discount']);
    if (discount < 0 || discount > subtotal) {
      return (badRequest('The discount is more than the total', code: 'discount_too_high'), null, null);
    }
    final taxPct = status == 'rx' ? 0.0 : ((b['taxPct'] as num?)?.toDouble() ?? 0);
    if (taxPct < 0 || taxPct > 50) return (badRequest('Tax must be 0 to 50 %', code: 'invalid_input'), null, null);
    final tax = ((subtotal - discount) * taxPct / 100).round();
    return (
      null,
      {
        'day': text(b['day'], max: 10) ?? today(),
        'pid': p?['pid'],
        'patient': patient,
        'age': text(b['age'], max: 30),
        'sex': text(b['sex'], max: 10),
        'phone': text(b['phone'], max: 30),
        'doctor': text(b['doctor']),
        'clinic': text(b['clinic']),
        'pharmacist': text(b['pharmacist']),
        'allergy': text(b['allergy'], max: 300),
        'status': status,
        'subtotal': subtotal,
        'discount': discount,
        'tax_pct': taxPct,
        'tax': tax,
        'total': subtotal - discount + tax,
        'notes': text(b['notes'], max: 1000),
      },
      lines
    );
  }

  void saveLines(int rxId, List<Map<String, Object?>> lines) {
    db.execute('DELETE FROM pharmacy_rx_lines WHERE rx_id = ?;', [rxId]);
    for (final l in lines) {
      db.execute('''
        INSERT INTO pharmacy_rx_lines (rx_id, drug_id, name, strength, count, dosage, unit_price, total, note)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [rxId, l['drug_id'], l['name'], l['strength'], l['count'], l['dosage'], l['unit_price'], l['total'], l['note']]);
    }
  }

  /// Keeps the stay invoices of [pids] up to date with their "on account" Rx.
  void syncAccounts(Iterable<Object?> pids, String user) {
    for (final pid in {...pids.whereType<String>()}) {
      syncStayCharges(db, pid, username: user);
    }
  }

  // ---------------------------------------------------------- drugs

  router.get('/drugs', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final all = request.url.queryParameters['includeInactive'] == 'true';
    final rows = db.select('SELECT * FROM pharmacy_drugs ${all ? '' : 'WHERE active = 1'} ORDER BY name COLLATE NOCASE;');
    return Response.ok(jsonEncode(rows.map(drugJson).toList()), headers: _json);
  });

  Response? drugError(Map b, {int? except}) {
    final name = text(b['name'], max: 150);
    if (b.containsKey('name') && name == null) return badRequest('Enter the drug\'s name', code: 'name_required');
    if (b.containsKey('unitPrice') && money(b['unitPrice']) < 0) {
      return badRequest('The price can\'t be negative', code: 'invalid_input');
    }
    if (name != null &&
        db.select('SELECT 1 FROM pharmacy_drugs WHERE name = ? COLLATE NOCASE AND id != ?;', [name, except ?? -1])
            .isNotEmpty) {
      return apiError(409, 'pharmacy_drug_exists', 'This drug is already on the list');
    }
    return null;
  }

  router.post('/drugs', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final b = await body(request);
    final err = drugError({'name': b['name'], ...b});
    if (err != null) return err;
    db.execute('INSERT INTO pharmacy_drugs (name, strength, form, dosage, unit_price) VALUES (?, ?, ?, ?, ?);', [
      text(b['name'], max: 150),
      text(b['strength'], max: 60),
      text(b['form'], max: 60),
      text(b['dosage']),
      money(b['unitPrice']),
    ]);
    final row = db.select('SELECT * FROM pharmacy_drugs WHERE id = ?;', [db.lastInsertRowId]).first;
    return Response(201, body: jsonEncode(drugJson(row)), headers: _json);
  });

  router.put('/drugs/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final old = db.select('SELECT * FROM pharmacy_drugs WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (old == null) return notFound('Drug not found', code: 'pharmacy_drug_not_found');
    final b = await body(request);
    final err = drugError(b, except: old['id'] as int);
    if (err != null) return err;
    db.execute('''
      UPDATE pharmacy_drugs SET name = ?, strength = ?, form = ?, dosage = ?, unit_price = ?,
        active = ?, updated_at = datetime('now') WHERE id = ?;
    ''', [
      b.containsKey('name') ? text(b['name'], max: 150) : old['name'],
      b.containsKey('strength') ? text(b['strength'], max: 60) : old['strength'],
      b.containsKey('form') ? text(b['form'], max: 60) : old['form'],
      b.containsKey('dosage') ? text(b['dosage']) : old['dosage'],
      b.containsKey('unitPrice') ? money(b['unitPrice']) : old['unit_price'],
      b['active'] is bool ? (b['active'] == true ? 1 : 0) : old['active'],
      old['id'],
    ]);
    final row = db.select('SELECT * FROM pharmacy_drugs WHERE id = ?;', [old['id']]).first;
    return Response.ok(jsonEncode(drugJson(row)), headers: _json);
  });

  // ------------------------------------------------------------- rx

  router.get('/next-number', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode({'number': nextNumber()}), headers: _json);
  });

  router.get('/rx', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    final t = (q['q'] ?? '').trim();
    if (t.isNotEmpty) {
      where.add('(patient LIKE ? OR pid LIKE ? OR doctor LIKE ? OR phone LIKE ? OR number = ?)');
      args.addAll(['%$t%', '%$t%', '%$t%', '%$t%', int.tryParse(t) ?? -1]);
    }
    if (q['from']?.isNotEmpty ?? false) {
      where.add('day >= ?');
      args.add(q['from']);
    }
    if (q['to']?.isNotEmpty ?? false) {
      where.add('day <= ?');
      args.add(q['to']);
    }
    if (pharmacyStatuses.contains(q['status'])) {
      where.add('status = ?');
      args.add(q['status']);
    }
    switch (q['cancelled']) {
      case 'only':
        where.add('cancelled = 1');
      case 'all':
        break;
      default:
        where.add('cancelled = 0');
    }
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('pid = ?');
      args.add(q['pid']);
    }
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final page = Paging.of(request, defaultLimit: 200);
    final total = db.select('SELECT COUNT(*) AS n FROM pharmacy_rx $filter;', args).first['n'] as int;
    final rows = db.select('SELECT * FROM pharmacy_rx $filter ORDER BY number DESC ${page.sql};', [...args, ...page.args]);
    return page.respond([for (final r in rows) rxJson(r)], total);
  });

  router.get('/rx/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final r = rxById(id);
    if (r == null) return notFound('Prescription not found', code: 'pharmacy_rx_not_found');
    return Response.ok(jsonEncode(rxJson(r)), headers: _json);
  });

  // New sales go through at once.
  router.post('/rx', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final (err, rx, lines) = read(await body(request));
    if (err != null) return err;
    final id = inTransaction(db, () {
      final number = nextNumber();
      final cols = rx!.keys.toList();
      db.execute('INSERT INTO pharmacy_rx (number, ${cols.join(', ')}, created_by) '
          'VALUES (?, ${List.filled(cols.length, '?').join(', ')}, ?);', [number, ...rx.values, user.username]);
      final id = db.lastInsertRowId;
      saveLines(id, lines!);
      if (rx['status'] == 'account') syncAccounts([rx['pid']], user.username);
      return id;
    });
    return Response(201, body: jsonEncode(rxJson(rxById(id)!)), headers: _json);
  });

  router.put('/rx/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final old = rxById(id);
    if (old == null) return notFound('Prescription not found', code: 'pharmacy_rx_not_found');
    if (old['cancelled'] == 1) return badRequest('This prescription was cancelled', code: 'pharmacy_rx_cancelled');
    final (err, rx, lines) = read(await body(request));
    if (err != null) return err;
    inTransaction(db, () {
      db.execute('UPDATE pharmacy_rx SET ${rx!.keys.map((k) => '$k = ?').join(', ')}, updated_by = ?, '
          "updated_at = datetime('now') WHERE id = ?;", [...rx.values, user.username, old['id']]);
      saveLines(old['id'] as int, lines!);
      syncAccounts([old['pid'], rx['pid']], user.username);
    });
    return Response.ok(jsonEncode(rxJson(rxById(id)!)), headers: _json);
  });

  router.post('/rx/<id>/cancel', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final old = rxById(id);
    if (old == null) return notFound('Prescription not found', code: 'pharmacy_rx_not_found');
    if (old['cancelled'] == 1) return badRequest('This prescription was cancelled', code: 'pharmacy_rx_cancelled');
    final reason = text((await body(request))['reason'], max: 300);
    if (reason == null) return badRequest('Give a reason', code: 'reason_required');
    inTransaction(db, () {
      db.execute('''
        UPDATE pharmacy_rx SET cancelled = 1, cancel_reason = ?, cancelled_by = ?, cancelled_at = datetime('now'),
          updated_by = ?, updated_at = datetime('now') WHERE id = ?;
      ''', [reason, user.username, user.username, old['id']]);
      syncAccounts([old['pid']], user.username);
    });
    return Response.ok(jsonEncode(rxJson(rxById(id)!)), headers: _json);
  });

  // ------------------------------------------------------- patients

  // The patients and walk-ins the pharmacy has served: how many Rx, the
  // last day, the allergy noted last (or the patient's alerts).
  router.get('/patients', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final t = (request.url.queryParameters['q'] ?? '').trim();
    final rows = db.select('''
      SELECT COALESCE(r.pid, '') AS pid, r.patient, COUNT(*) AS n, MAX(r.day) AS last_day,
        SUM(CASE WHEN r.cancelled = 0 THEN r.total ELSE 0 END) AS spent,
        (SELECT r2.allergy FROM pharmacy_rx r2 WHERE COALESCE(r2.pid, '') = COALESCE(r.pid, '') AND r2.patient = r.patient
          AND COALESCE(r2.allergy, '') != '' ORDER BY r2.id DESC LIMIT 1) AS allergy,
        (SELECT r3.phone FROM pharmacy_rx r3 WHERE COALESCE(r3.pid, '') = COALESCE(r.pid, '') AND r3.patient = r.patient
          AND COALESCE(r3.phone, '') != '' ORDER BY r3.id DESC LIMIT 1) AS phone,
        p.alerts, p.discharged
      FROM pharmacy_rx r LEFT JOIN patients p ON p.pid = r.pid
      ${t.isEmpty ? '' : 'WHERE r.patient LIKE ? OR r.pid LIKE ? OR r.phone LIKE ?'}
      GROUP BY COALESCE(r.pid, ''), r.patient ORDER BY last_day DESC, MAX(r.id) DESC LIMIT 500;
    ''', t.isEmpty ? const [] : ['%$t%', '%$t%', '%$t%']);
    return Response.ok(
        jsonEncode([
          for (final r in rows)
            {
              'pid': (r['pid'] as String).isEmpty ? null : r['pid'],
              'patient': r['patient'],
              'count': r['n'],
              'lastDay': r['last_day'],
              'spent': r['spent'] ?? 0,
              'phone': r['phone'],
              'allergy': r['allergy'],
              'alerts': r['alerts'],
              'inHospital': r['pid'] != '' && r['discharged'] == 0,
            }
        ]),
        headers: _json);
  });

  // Our patients to pick for an Rx: the few fields it needs.
  router.get('/lookup', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final t = (request.url.queryParameters['q'] ?? '').trim();
    if (t.length < 2) return Response.ok('[]', headers: _json);
    final rows = db.select('''
      SELECT pid, p_name, p_age, p_sex, phone, doctor_name, alerts, discharged FROM patients
      WHERE hidden = 0 AND (p_name LIKE ? OR pid LIKE ? OR phone LIKE ?)
      ORDER BY discharged, created_at DESC LIMIT 20;
    ''', ['%$t%', '%$t%', '%$t%']);
    return Response.ok(
        jsonEncode([
          for (final r in rows)
            {
              'pid': r['pid'],
              'name': r['p_name'],
              'age': r['p_age'],
              'sex': r['p_sex'],
              'phone': r['phone'],
              'doctor': r['doctor_name'],
              'alerts': r['alerts'],
              'inHospital': r['discharged'] == 0,
            }
        ]),
        headers: _json);
  });

  // ------------------------------------------------------- settings

  const settingsDefaults = <String, Object?>{
    'paper': 'a5p', // a5p | a5l | a4 | thermal80 | custom
    'paperW': 148,
    'paperH': 210,
    'template': 'classic', // classic | modern | double | preprinted
    'topSpaceMm': 35,
    'fontSize': 11,
    'density': 'normal', // compact | normal | relaxed
    'color': '#0f766e',
    'showRx': true,
    'showWatermark': true,
    'showClinic': true,
    'showPharmacistSign': true,
    'framePatient': true,
    'footer': '',
  };

  Map<String, Object?> settings() {
    final raw = db.select("SELECT value FROM app_settings WHERE key = 'pharmacy_print';").firstOrNull?['value'];
    final saved = raw == null ? const {} : jsonDecode(raw as String) as Map;
    return {for (final e in settingsDefaults.entries) e.key: saved[e.key] ?? e.value};
  }

  router.get('/settings', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final u = userOf(request);
    if (u == null) return unauthorized();
    if (u.role != 'Admin') return forbidden();
    final b = await body(request);
    final next = settings();
    for (final e in settingsDefaults.entries) {
      final v = b[e.key];
      if (v == null) continue;
      final ok = switch (e.value) {
        String _ => v is String && v.length <= 300,
        bool _ => v is bool,
        num _ => v is num && v >= 0 && v <= 400,
        _ => false,
      };
      if (!ok) return badRequest('${e.key} is not valid', code: 'invalid_input');
      next[e.key] = v;
    }
    if (!const ['a5p', 'a5l', 'a4', 'thermal80', 'custom'].contains(next['paper']) ||
        !const ['classic', 'modern', 'double', 'preprinted'].contains(next['template']) ||
        !const ['compact', 'normal', 'relaxed'].contains(next['density']) ||
        !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch('${next['color']}')) {
      return badRequest('A print setting is not valid', code: 'invalid_input');
    }
    db.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
        ['pharmacy_print', jsonEncode(next)]);
    return Response.ok(jsonEncode(next), headers: _json);
  });

  return router;
}
