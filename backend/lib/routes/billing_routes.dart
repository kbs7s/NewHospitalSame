import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/approvals.dart';
import '../utils/money.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';
import '../utils/notify.dart';

const _json = {'content-type': 'application/json'};

/// Roles that can use billing. Admin sees everything as always.
const billingRoles = ['Admin', 'Billing'];

/// Who may print a patient's account statement.
const statementRoles = ['Admin', 'Billing', 'Reception'];
const paymentMethods = AppDatabase.paymentMethods;
const payers = ['patient', 'insurance'];

/// Largest amount accepted anywhere (in the currency's smallest unit) —
/// far above any real bill, small enough that sums can't overflow.
const _maxAmount = 1000000000000;

/// Billing and invoices.
///
/// Money is always a whole number in the currency's smallest unit
/// (see Hospital profile → currency). The server does every
/// calculation — subtotal, discount, total, paid, balance, status — so
/// all devices agree and the app can't send a wrong total.
///
///   GET  /api/billing/services[?includeInactive=true]   price list
///   POST /api/billing/services          { name, price }
///   PUT  /api/billing/services/:id      { name?, price?, active? }
///   GET  /api/billing/invoices?pid=&status=&from=&to=   newest first
///   GET  /api/billing/invoices/:id      with items, payments, history
///   POST /api/billing/invoices          { pid, items: [{serviceId?, description?,
///                                         qty, unitPrice?}], discount?, notes? }
///   PUT  /api/billing/invoices/:id      same body minus pid; only while
///                                       nothing has been paid
///   POST /api/billing/invoices/:id/payments  { amount, method, payer?, note? }
///   GET/POST/PUT /api/billing/insurers   insurance companies
///
/// Insurance: an invoice can name an insurance company, a policy number
/// and the insurer's share of the total; the rest is the patient's
/// share. Payments are recorded against one payer (patient or
/// insurance) and each side has its own balance.
///   POST /api/billing/invoices/:id/cancel    { reason }  (unpaid only)
///   GET  /api/billing/report?from=&to=  invoiced / paid / outstanding
///   GET  /api/billing/audit             every billing change
Router billingRoutes(Database db) {
  final router = Router();

  Response? guard(Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!billingRoles.contains(user.role)) return forbidden();
    return null;
  }

  String who(Request r) => (r.context['user'] as AppUser).username;

  void audit(int? invoiceId, String action, String? details, String username) =>
      billingAudit(db, invoiceId, action, details, username);

  AppUser userOf(Request r) => r.context['user'] as AppUser;

  // ------------------------------------------------------- price list

  Map<String, dynamic> serviceJson(Row r) => {
        'id': r['id'],
        'name': r['name'],
        'price': r['price'],
        'active': r['active'] == 1,
        'category': r['category'],
        // Charged automatically for this lab test / this operation type.
        'labTestId': r['lab_test_id'],
        // 1.11.0: charged for this imaging exam / this issued blood
        // component ('XM' = the crossmatch fee).
        'radiologyExamId': r['radiology_exam_id'],
        'bloodComponent': r['blood_component'],
        'operationName': r['operation_name'],
      };

  /// Reads the optional links and doctor share of a price. Returns an
  /// error, or the column values to save.
  (Response?, Map<String, Object?>) readServiceExtras(Map body) {
    final out = <String, Object?>{};
    if (body.containsKey('labTestId')) {
      final id = body['labTestId'];
      if (id != null && (id is! int || db.select('SELECT 1 FROM lab_tests WHERE id = ?;', [id]).isEmpty)) {
        return (notFound('Test not found', code: 'lab_test_not_found'), out);
      }
      out['lab_test_id'] = id;
    }
    if (body.containsKey('operationName')) {
      final name = (body['operationName'] as String?)?.trim();
      if (name != null && name.length > 120) return (badRequest('Operation name is too long', code: 'invalid_input'), out);
      out['operation_name'] = name == null || name.isEmpty ? null : name;
    }
    if (body.containsKey('radiologyExamId')) {
      final id = body['radiologyExamId'];
      if (id != null && (id is! int || db.select('SELECT 1 FROM radiology_exams WHERE id = ?;', [id]).isEmpty)) {
        return (notFound('Exam not found', code: 'rad_exam_not_found'), out);
      }
      out['radiology_exam_id'] = id;
    }
    if (body.containsKey('bloodComponent')) {
      final c = body['bloodComponent'];
      if (c != null && !const ['RBC', 'WB', 'FFP', 'PLT', 'CRYO', 'XM'].contains(c)) {
        return (badRequest('Unknown blood component', code: 'invalid_input'), out);
      }
      out['blood_component'] = c;
    }
    // 1.10.0: doctor shares are gone; old values stay in the database.
    if (body.containsKey('category')) {
      final c = (body['category'] as String?)?.trim();
      if (c != null && c.length > 60) return (badRequest('Category is too long', code: 'invalid_input'), out);
      out['category'] = c == null || c.isEmpty ? null : c;
    }
    return (null, out);
  }

  bool validAmount(Object? v) => v is int && v >= 0 && v <= _maxAmount;

  router.get('/services', (Request request) {
    final denied = guard(request);
    if (denied != null) return denied;
    final all = request.url.queryParameters['includeInactive'] == 'true';
    final rows = db.select(
        'SELECT * FROM billing_services ${all ? '' : 'WHERE active = 1'} ORDER BY name COLLATE NOCASE;');
    return Response.ok(jsonEncode(rows.map(serviceJson).toList()), headers: _json);
  });

  router.post('/services', (Request request) async {
    final denied = guard(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String? ?? '').trim();
    final price = body['price'];
    if (name.isEmpty || name.length > 120) return badRequest('Name must be 1–120 characters', code: 'service_name_invalid');
    if (!validAmount(price)) return badRequest('Price must be a whole number ≥ 0', code: 'invalid_amount');
    final (extraErr, extras) = readServiceExtras(body);
    if (extraErr != null) return extraErr;
    db.execute(
        'INSERT INTO billing_services (name, price${extras.keys.map((c) => ', $c').join()}) '
        'VALUES (?, ?${', ?' * extras.length});',
        [name, price, ...extras.values]);
    final id = db.lastInsertRowId;
    audit(null, 'Price added', '$name = $price', who(request));
    final row = db.select('SELECT * FROM billing_services WHERE id = ?;', [id]).first;
    return Response(201, body: jsonEncode(serviceJson(row)), headers: _json);
  });

  router.put('/services/<id>', (Request request, String id) async {
    final denied = guard(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM billing_services WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Service not found', code: 'service_not_found');
    final old = rows.first;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String?)?.trim();
    final price = body['price'];
    final active = body['active'] as bool?;
    if (name != null && (name.isEmpty || name.length > 120)) {
      return badRequest('Name must be 1–120 characters', code: 'service_name_invalid');
    }
    if (price != null && !validAmount(price)) return badRequest('Price must be a whole number ≥ 0', code: 'invalid_amount');
    final (extraErr, extras) = readServiceExtras(body);
    if (extraErr != null) return extraErr;

    db.execute('''
      UPDATE billing_services SET name = COALESCE(?, name), price = COALESCE(?, price),
        active = COALESCE(?, active) WHERE id = ?;
    ''', [name, price, active == null ? null : (active ? 1 : 0), old['id']]);
    if (extras.isNotEmpty) {
      db.execute('UPDATE billing_services SET ${extras.keys.map((c) => '$c = ?').join(', ')} WHERE id = ?;',
          [...extras.values, old['id']]);
      audit(null, 'Price links changed', '${old['name']}: ${extras.entries.map((e) => '${e.key}=${e.value}').join(', ')}',
          who(request));
    }
    final row = db.select('SELECT * FROM billing_services WHERE id = ?;', [old['id']]).first;
    final changes = [
      if (name != null && name != old['name']) 'name ${old['name']} → $name',
      if (price != null && price != old['price']) 'price ${old['price']} → $price',
      if (active != null && (active ? 1 : 0) != old['active']) active ? 'enabled' : 'disabled',
    ];
    if (changes.isNotEmpty) {
      audit(null, 'Price changed', '${row['name']}: ${changes.join(', ')}', who(request));
    }
    return Response.ok(jsonEncode(serviceJson(row)), headers: _json);
  });

  // --------------------------------------------------------- invoices

  Map<String, dynamic> invoiceJson(Row r) {
    final total = r['total'] as int, paid = r['paid'] as int;
    final share = r['insurance_share'] as int? ?? 0, insurancePaid = r['insurance_paid'] as int? ?? 0;
    return {
        'id': r['id'],
        'number': r['number'],
        'pid': r['pid'],
        'patientName': r['is_outside'] == 1 ? r['outside_name'] : r['p_name'],
        // The patient's own details, for the invoice header and printouts.
        'patientDoctor': r['patient_doctor'],
        'patientRoom': r['patient_room'],
        'patientFloor': r['patient_floor'],
        'admittedAt': r['admitted_at'],
        'patientPhone': r['is_outside'] == 1 ? r['outside_phone'] : r['patient_phone'],
        // An outside patient (مراجع خارجي): not registered in the hospital.
        'isOutside': r['is_outside'] == 1,
        if (r['is_outside'] == 1) ...{
          'outsideAge': r['outside_age'],
          'outsideSex': r['outside_sex'],
          'outsideNote': r['outside_note'],
        },
        'subtotal': r['subtotal'],
        'discount': r['discount'],
        'total': total,
        'paid': paid,
        'balance': total - paid,
        'insuranceCompanyId': r['insurance_company_id'],
        'insuranceCompanyName': r['insurer_name'],
        'policyNumber': r['policy_number'],
        'insuranceShare': share,
        'patientShare': total - share,
        'insurancePaid': insurancePaid,
        'patientPaid': paid - insurancePaid,
        'insuranceBalance': share - insurancePaid,
        'patientBalance': (total - share) - (paid - insurancePaid),
        'status': r['status'],
        // The stay invoice still collecting charges (no payments yet).
        'isOpen': r['is_open'] == 1,
        'finalizedAt': r['finalized_at'],
        'discountReason': r['discount_reason'],
        // none | approved | pending (waiting for Admin) | refused
        'discountStatus': r['discount_status'],
        // 1.17.0: an edit or cancel of it waiting for Admin's approval.
        'changePending': r['pending_change'] != null,
        'notes': r['notes'],
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'updatedAt': r['updated_at'],
        'cancelledBy': r['cancelled_by'],
        'cancelReason': r['cancel_reason'],
      };
  }

  const invoiceSelect = '''
    SELECT i.*, p.p_name, p.doctor_name AS patient_doctor, p.room_number AS patient_room, p.floor AS patient_floor,
      p.time_in AS admitted_at, p.phone AS patient_phone, ic.name AS insurer_name,
      (SELECT COALESCE(SUM(amount), 0) FROM payments WHERE invoice_id = i.id AND payer = 'insurance')
        AS insurance_paid,
      (SELECT id FROM change_requests WHERE target = 'invoice:' || i.id AND status = 'pending') AS pending_change
    FROM invoices i
    LEFT JOIN patients p ON p.pid = i.pid
    LEFT JOIN insurance_companies ic ON ic.id = i.insurance_company_id''';

  Map<String, dynamic>? invoiceDetail(int id) {
    final rows = db.select('$invoiceSelect WHERE i.id = ?;', [id]);
    if (rows.isEmpty) return null;
    final items = db.select('SELECT * FROM invoice_items WHERE invoice_id = ? ORDER BY id;', [id]);
    final payments =
        db.select('SELECT * FROM payments WHERE invoice_id = ? ORDER BY received_at, id;', [id]);
    final history = db.select(
        'SELECT * FROM billing_audit WHERE invoice_id = ? ORDER BY timestamp DESC, id DESC;', [id]);
    final pending = pendingChangeFor(db, 'invoice:$id');
    return {
      ...invoiceJson(rows.first),
      if (pending != null)
        'pendingChange': {
          'id': pending['id'],
          'kind': pending['kind'],
          'requestedBy': pending['requested_by'],
          'requestedAt': pending['requested_at'],
        },
      'items': items
          .map((r) => {
                'id': r['id'],
                'serviceId': r['service_id'],
                'description': r['description'],
                'qty': r['qty'],
                'unitPrice': r['unit_price'],
                'lineTotal': r['line_total'],
                // Added automatically (room night, lab test, operation).
                'auto': r['auto_source'] != null,
                'autoSource': r['auto_source'],
                'autoEdited': r['auto_edited'] == 1,
              })
          .toList(),
      'payments': payments
          .map((r) => {
                'id': r['id'],
                'amount': r['amount'],
                'method': r['method'],
                'payer': r['payer'],
                'note': r['note'],
                'receivedBy': r['received_by'],
                'receivedAt': r['received_at'],
                // What was handed over (IQD, or USD with the rate used).
                'currency': r['currency'],
                'amountCur': r['amount_cur'],
                'rate': r['rate'],
                // A reversal (negative) and the payment it undoes; or a
                // payment that was reversed.
                'reversalOf': r['reversal_of'],
                'reason': r['reason'],
                'reversed': db.select('SELECT 1 FROM payments WHERE reversal_of = ?;', [r['id']]).isNotEmpty,
              })
          .toList(),
      'history': history
          .map((r) => {
                'action': r['action'],
                'details': r['details'],
                'username': r['username'],
                'timestamp': r['timestamp'],
              })
          .toList(),
    };
  }

  /// Validates and prices the line items. Returns (code, message) for the
  /// first problem, or null and fills [out]. An edited invoice sends its lines back with their `id`, so
  /// automatic lines keep where they came from.
  (String, String)? readItems(Object? raw, List<_Line> out) {
    if (raw is! List || raw.isEmpty) return ('no_items', 'Add at least one item');
    if (raw.length > 200) return ('invalid_input', 'Too many items');
    for (final item in raw) {
      if (item is! Map) return ('invalid_input', 'Invalid item');
      final serviceId = item['serviceId'] as int?;
      var description = (item['description'] as String? ?? '').trim();
      var unitPrice = item['unitPrice'];
      final qty = item['qty'] ?? 1;
      Row? service;
      if (serviceId != null) {
        final s = db.select('SELECT * FROM billing_services WHERE id = ?;', [serviceId]);
        if (s.isEmpty) return ('service_not_found', 'Service $serviceId not found');
        service = s.first;
        if (description.isEmpty) description = service['name'] as String;
        unitPrice ??= service['price'];
      }
      if (description.isEmpty || description.length > 200) {
        return ('item_description_required', 'Each item needs a description (up to 200 characters)');
      }
      if (qty is! int || qty < 1 || qty > 10000) return ('invalid_input', 'Quantity must be 1–10000');
      if (!validAmount(unitPrice)) return ('invalid_amount', 'Price must be a whole number ≥ 0');
      out.add(_Line(item['id'] as int?, serviceId, description, qty, unitPrice as int));
    }
    return null;
  }

  /// Recomputes subtotal/total/paid/status from the stored items and
  /// payments — the single place invoice arithmetic happens.
  void recalc(int id) => recalcInvoice(db, id);

  /// Replaces an invoice's lines. Automatic lines sent back (by id) keep
  /// their source and are marked as changed by Billing if they were;
  /// automatic lines left out are remembered as removed, so they are
  /// never added again.
  void writeItems(int invoiceId, List<_Line> items, String username) {
    final old = {for (final r in db.select('SELECT * FROM invoice_items WHERE invoice_id = ?;', [invoiceId])) r['id']: r};
    final kept = <Object?>{};
    db.execute('DELETE FROM invoice_items WHERE invoice_id = ?;', [invoiceId]);
    for (final l in items) {
      final before = l.id == null ? null : old[l.id];
      final source = before?['auto_source'] as String?;
      if (source != null) kept.add(l.id);
      final edited = before != null &&
          source != null &&
          (before['auto_edited'] == 1 ||
              before['qty'] != l.qty ||
              before['unit_price'] != l.unitPrice ||
              before['description'] != l.description);
      // Doctor names and shares from before 1.10.0 stay on the line.
      db.execute('''
        INSERT INTO invoice_items (invoice_id, service_id, description, qty, unit_price, line_total, auto_source,
          auto_edited, doctor_name, doctor_role, doctor_share) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [invoiceId, l.serviceId, l.description, l.qty, l.unitPrice, l.qty * l.unitPrice, source, edited ? 1 : 0,
        before?['doctor_name'], before?['doctor_role'], before?['doctor_share'] ?? 0]);
    }
    for (final r in old.values) {
      final source = r['auto_source'] as String?;
      if (source != null && !kept.contains(r['id'])) {
        db.execute('INSERT OR IGNORE INTO billing_auto_skips (source, removed_by) VALUES (?, ?);', [source, username]);
      }
    }
  }

  /// Checks a discount: it needs a reason; Billing may give up to Admin's
  /// limit (a % of the subtotal) — more waits for Admin's approval and
  /// the invoice takes no payment until then. Returns an error, or the
  /// discount status to save.
  (Response?, String) discountStatus(int discount, int subtotal, String? reason, AppUser user) {
    if (discount == 0) return (null, 'none');
    if (reason == null || reason.isEmpty) {
      return (badRequest('A discount needs a reason', code: 'discount_reason_required'), '');
    }
    if (user.role == 'Admin') return (null, 'approved');
    final limit = (subtotal * discountLimitPct(db) / 100).floor();
    return (null, discount > limit ? 'pending' : 'approved');
  }

  /// Reads the optional insurance part of an invoice body against the
  /// invoice [total]. Returns an error, or (companyId, policy, share).
  (Response?, int?, String?, int) readInsurance(Map body, int total) {
    final companyId = body['insuranceCompanyId'] as int?;
    final policy = (body['policyNumber'] as String?)?.trim();
    final share = body['insuranceShare'] ?? 0;
    if (!validAmount(share)) {
      return (badRequest('Insurance share must be a whole number ≥ 0', code: 'invalid_amount'), null, null, 0);
    }
    if ((share as int) > total) {
      return (badRequest('Insurance share cannot exceed the total', code: 'insurance_share_too_high'), null, null, 0);
    }
    if (companyId == null) {
      if (share > 0) {
        return (badRequest('Choose the insurance company', code: 'insurer_required'), null, null, 0);
      }
      return (null, null, null, 0);
    }
    if (db.select('SELECT 1 FROM insurance_companies WHERE id = ?;', [companyId]).isEmpty) {
      return (notFound('Insurance company not found', code: 'insurer_not_found'), null, null, 0);
    }
    return (null, companyId, policy?.isEmpty ?? true ? null : policy, share);
  }

  /// INV-<year>-0001, numbered per calendar year, never reused.
  String nextNumber() => nextMoneyNumber(db, 'INV');

  /// Parses a from/to filter (ISO date or date-time, as the app sends
  /// local midnight) into the stored UTC format.
  String? utcParam(String? v) {
    if (v == null || v.isEmpty) return null;
    final t = DateTime.tryParse(v);
    return t == null ? null : sqliteUtc(t);
  }

  router.get('/invoices', (Request request) {
    final denied = guard(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>['1 = 1'];
    final args = <Object?>[];
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('i.pid = ?');
      args.add(q['pid']);
    }
    if (q['status']?.isNotEmpty ?? false) {
      if (q['status'] == 'open') {
        where.add("i.status IN ('unpaid', 'partial')");
      } else {
        where.add('i.status = ?');
        args.add(q['status']);
      }
    }
    final from = utcParam(q['from']);
    final to = utcParam(q['to']);
    if (from != null) {
      where.add('i.created_at >= ?');
      args.add(from);
    }
    if (to != null) {
      where.add('i.created_at < ?');
      args.add(to);
    }
    if (q['q']?.isNotEmpty ?? false) {
      where.add('(i.number LIKE ? OR i.pid LIKE ? OR p.p_name LIKE ? OR i.outside_name LIKE ? OR i.outside_phone LIKE ? '
          'OR p.phone LIKE ?)');
      args.addAll(List.filled(6, '%${q['q']}%'));
    }
    // kind=outside: only outside patients' invoices; kind=patients: the others.
    if (q['kind'] == 'outside') where.add('i.is_outside = 1');
    if (q['kind'] == 'patients') where.add('i.is_outside = 0');
    // Paged (was a silent cap of 500): see utils/paging.dart.
    final page = Paging.of(request, defaultLimit: 500);
    final filter = where.join(' AND ');
    final total = db.select('SELECT COUNT(*) AS n FROM ($invoiceSelect WHERE $filter);', args).first['n'] as int;
    final rows = db.select(
        '$invoiceSelect WHERE $filter ORDER BY i.created_at DESC, i.id DESC ${page.sql};', [...args, ...page.args]);
    return page.respond(rows.map(invoiceJson).toList(), total);
  });

  router.get('/invoices/<id>', (Request request, String id) {
    final denied = guard(request);
    if (denied != null) return denied;
    final detail = invoiceDetail(int.tryParse(id) ?? -1);
    if (detail == null) return notFound('Invoice not found', code: 'invoice_not_found');
    return Response.ok(jsonEncode(detail), headers: _json);
  });

  router.post('/invoices', (Request request) async {
    final denied = guard(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    // An outside patient (مراجع خارجي) is not registered: name (required),
    // phone, age, sex and a note are kept on the invoice itself. It never
    // becomes a stay invoice and never appears in the patient lists.
    final outside = body['outside'];
    String? outName, outPhone, outAge, outSex, outNote;
    var pid = (body['pid'] as String? ?? '').trim();
    if (outside is Map) {
      String? text(String k, int max) {
        final v = (outside[k] as String?)?.trim();
        return v == null || v.isEmpty ? null : (v.length > max ? v.substring(0, max) : v);
      }

      outName = text('name', 120);
      if (outName == null) return badRequest('Enter the patient name', code: 'patient_name_required');
      outPhone = text('phone', 30);
      outAge = text('age', 10);
      outSex = text('sex', 1);
      if (outSex != null && !['M', 'F'].contains(outSex)) return badRequest('Sex must be M or F', code: 'invalid_input');
      outNote = text('note', 500);
    } else if (db.select('SELECT 1 FROM patients WHERE pid = ? AND hidden = 0;', [pid]).isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    final items = <_Line>[];
    final err = readItems(body['items'], items);
    if (err != null) return badRequest(err.$2, code: err.$1);
    final discount = body['discount'] ?? 0;
    if (!validAmount(discount)) return badRequest('Discount must be a whole number ≥ 0', code: 'invalid_amount');
    final subtotal = items.fold<int>(0, (s, i) => s + i.qty * i.unitPrice);
    if ((discount as int) > subtotal) return badRequest('Discount cannot exceed the subtotal', code: 'discount_too_high');
    final reason = (body['discountReason'] as String?)?.trim();
    final (discErr, discStatus) = discountStatus(discount, subtotal, reason, userOf(request));
    if (discErr != null) return discErr;
    final (insErr, insurerId, policy, share) = readInsurance(body, subtotal - discount);
    if (insErr != null) return insErr;

    final id = inTransaction(db, () {
      final number = nextNumber();
      if (outName != null) pid = 'OUT-$number';
      db.execute('''
        INSERT INTO invoices (number, pid, discount, notes, created_by, insurance_company_id, policy_number,
          insurance_share, discount_reason, discount_status, is_outside, outside_name, outside_phone, outside_age,
          outside_sex, outside_note) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [number, pid, discount, (body['notes'] as String?)?.trim(), who(request), insurerId, policy, share,
        discount > 0 ? reason : null, discStatus, outName == null ? 0 : 1, outName, outPhone, outAge, outSex, outNote]);
      final id = db.lastInsertRowId;
      writeItems(id, items, who(request));
      recalc(id);
      final total = db.select('SELECT total FROM invoices WHERE id = ?;', [id]).first['total'];
      audit(id, 'Created', '$number · ${items.length} items · total $total', who(request));
      if (discount > 0) {
        audit(id, discStatus == 'pending' ? 'Discount awaiting approval' : 'Discount', '$discount · $reason', who(request));
      }
      if (discStatus == 'pending') {
        notifyRoles(db, 'discount_pending', actor: who(request), pid: outName == null ? pid : null, ref: 'invoice:$id',
            params: {'invoice': id, 'number': number, 'discount': discount, if (outName != null) 'name': outName});
      }
      return id;
    });
    return Response(201, body: jsonEncode(invoiceDetail(id)), headers: _json);
  });

  router.put('/invoices/<id>', (Request request, String id) async {
    final denied = guard(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM invoices WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Invoice not found', code: 'invoice_not_found');
    final inv = rows.first;
    if (inv['status'] == 'cancelled') return badRequest('This invoice is cancelled', code: 'invoice_cancelled');
    // Money taken first has to be reversed (Admin) before the invoice can
    // change; then it can be edited again (it shows in the billing log).
    if ((inv['paid'] as int) != 0) {
      return badRequest('Invoices with payments cannot be edited', code: 'invoice_has_payments');
    }
    final body = jsonDecode(await request.readAsString()) as Map;
    final items = <_Line>[];
    final err = readItems(body['items'], items);
    if (err != null) return badRequest(err.$2, code: err.$1);
    final discount = body['discount'] ?? 0;
    if (!validAmount(discount)) return badRequest('Discount must be a whole number ≥ 0', code: 'invalid_amount');
    final subtotal = items.fold<int>(0, (s, i) => s + i.qty * i.unitPrice);
    if ((discount as int) > subtotal) return badRequest('Discount cannot exceed the subtotal', code: 'discount_too_high');
    final reason = (body['discountReason'] as String?)?.trim();
    // An approved discount that doesn't change stays approved.
    final unchanged = discount == inv['discount'] && reason == inv['discount_reason'] && inv['discount_status'] != 'refused';
    final (discErr, newStatus) = unchanged
        ? (null, inv['discount_status'] as String)
        : discountStatus(discount, subtotal, reason, userOf(request));
    if (discErr != null) return discErr;
    final (insErr, insurerId, policy, share) = readInsurance(body, subtotal - discount);
    if (insErr != null) return insErr;

    final invoiceId = inv['id'] as int;
    inTransaction(db, () {
      writeItems(invoiceId, items, who(request));
      db.execute('''
        UPDATE invoices SET discount = ?, notes = ?, insurance_company_id = ?, policy_number = ?,
          insurance_share = ?, discount_reason = ?, discount_status = ? WHERE id = ?;
      ''', [discount, (body['notes'] as String?)?.trim(), insurerId, policy, share, discount > 0 ? reason : null,
        newStatus, invoiceId]);
      recalc(invoiceId);
      final total = db.select('SELECT total FROM invoices WHERE id = ?;', [invoiceId]).first['total'];
      audit(invoiceId, 'Edited', 'total ${inv['total']} → $total', who(request));
      if (!unchanged && discount > 0) {
        audit(invoiceId, newStatus == 'pending' ? 'Discount awaiting approval' : 'Discount', '$discount · $reason',
            who(request));
        if (newStatus == 'pending') {
          notifyRoles(db, 'discount_pending', actor: who(request), ref: 'invoice:$invoiceId:${DateTime.now().millisecondsSinceEpoch}',
              params: {'invoice': invoiceId, 'number': inv['number'], 'discount': discount});
        }
      }
    });
    return Response.ok(jsonEncode(invoiceDetail(invoiceId)), headers: _json);
  });

  router.post('/invoices/<id>/payments', (Request request, String id) async {
    final denied = guard(request);
    if (denied != null) return denied;
    final rows = db.select('$invoiceSelect WHERE i.id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Invoice not found', code: 'invoice_not_found');
    final inv = invoiceJson(rows.first);
    if (inv['status'] == 'cancelled') return badRequest('This invoice is cancelled', code: 'invoice_cancelled');
    if (inv['isOpen'] == true) {
      return apiError(409, 'invoice_open', 'The stay invoice is still open — finalize it first');
    }
    if (inv['discountStatus'] == 'pending') {
      return apiError(409, 'discount_pending', 'The discount is waiting for Admin\'s approval');
    }
    // 1.17.0: nor while an edit or cancel of it waits for Admin.
    final busy = changePendingError(db, 'invoice:${inv['id']}');
    if (busy != null) return busy;

    final body = jsonDecode(await request.readAsString()) as Map;
    final method = body['method'] as String? ?? '';
    final payer = body['payer'] as String? ?? 'patient';
    if (!payers.contains(payer)) return badRequest('Payer must be patient or insurance');
    late Cash cash;
    final cashErr = readCash(db, body, (c) => cash = c);
    if (cashErr != null) return badRequest(cashErr.$2, code: cashErr.$1);
    // Each side pays against its own share.
    final balance = (payer == 'insurance' ? inv['insuranceBalance'] : inv['patientBalance']) as int;
    if (cash.iqd > balance) {
      return badRequest('Amount is more than the balance ($balance)',
          code: 'amount_over_balance', params: {'balance': balance, 'payer': payer});
    }
    if (!paymentMethods.contains(method)) {
      return badRequest('Method must be one of: ${paymentMethods.join(', ')}');
    }

    final invoiceId = inv['id'] as int;
    final pid = inv['pid'] as String;
    final owedBefore = inv['isOutside'] == true ? 0 : patientMoney(db, pid).net;
    // Payment, new totals/status and the audit line are saved together.
    inTransaction(db, () {
      final shift = openShiftFor(db, who(request));
      db.execute('''
        INSERT INTO payments (invoice_id, amount, method, payer, note, received_by, currency, amount_cur, rate, shift_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [invoiceId, cash.iqd, method, payer, (body['note'] as String?)?.trim(), who(request), cash.currency,
        cash.amountCur, cash.rate, shift]);
      recalc(invoiceId);
      audit(invoiceId, 'Payment',
          '${cash.iqd}${cash.currency == 'USD' ? ' (USD ${(cash.amountCur / 100).toStringAsFixed(2)} × ${cash.rate})' : ''} '
          '($method${payer == 'insurance' ? ', insurance' : ''})',
          who(request));
      // The patient owes nothing any more: Reception can hand over the papers.
      if (owedBefore > 0 && patientMoney(db, pid).net <= 0) {
        notifyRoles(db, 'patient_cleared', actor: who(request), pid: pid);
      }
    });
    return Response(201, body: jsonEncode(invoiceDetail(invoiceId)), headers: _json);
  });

  router.post('/invoices/<id>/cancel', (Request request, String id) async {
    final denied = guard(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM invoices WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Invoice not found', code: 'invoice_not_found');
    final inv = rows.first;
    if (inv['status'] == 'cancelled') return badRequest('This invoice is already cancelled', code: 'invoice_cancelled');
    if ((inv['paid'] as int) > 0) {
      return badRequest('Invoices with payments cannot be cancelled', code: 'invoice_has_payments');
    }
    final body = jsonDecode(await request.readAsString()) as Map;
    final reason = (body['reason'] as String? ?? '').trim();
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');

    inTransaction(db, () {
      db.execute('''
        UPDATE invoices SET status = 'cancelled', cancelled_by = ?, cancel_reason = ?,
          updated_at = datetime('now') WHERE id = ?;
      ''', [who(request), reason, inv['id']]);
      audit(inv['id'] as int, 'Cancelled', reason, who(request));
    });
    return Response.ok(jsonEncode(invoiceDetail(inv['id'] as int)), headers: _json);
  });

  // POST /api/billing/payments/:id/reverse  { reason }  (Admin; 1.24.3: Billing
  // too, waiting for Admin's approval)
  // Undoes a payment by adding its negative — nothing is deleted. The
  // invoice's paid amount goes down; once nothing is paid it can be
  // edited again. Cash given back counts in the Admin's shift.
  router.post('/payments/<id>/reverse', (Request request, String id) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin' && user.role != 'Billing') return forbidden();
    final rows = db.select('SELECT * FROM payments WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Payment not found', code: 'payment_not_found');
    final p = rows.first;
    if ((p['amount'] as int) < 0) return badRequest('A reversal cannot be reversed', code: 'payment_not_reversible');
    if (db.select('SELECT 1 FROM payments WHERE reversal_of = ?;', [p['id']]).isNotEmpty) {
      return badRequest('This payment is already reversed', code: 'payment_already_reversed');
    }
    final body = jsonDecode(await request.readAsString()) as Map;
    final reason = (body['reason'] as String? ?? '').trim();
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');
    final invoiceId = p['invoice_id'] as int;
    inTransaction(db, () {
      final shift = p['method'] == 'deposit' ? null : openShiftFor(db, user.username);
      db.execute('''
        INSERT INTO payments (invoice_id, amount, method, payer, note, received_by, currency, amount_cur, rate, shift_id,
          reversal_of, reason) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [invoiceId, -(p['amount'] as int), p['method'], p['payer'], null, user.username, p['currency'],
        -((p['amount_cur'] as int?) ?? (p['amount'] as int)), p['rate'], shift, p['id'], reason]);
      recalc(invoiceId);
      audit(invoiceId, 'Payment reversed', '${p['amount']} (${p['method']}) · $reason', user.username);
    });
    return Response.ok(jsonEncode(invoiceDetail(invoiceId)), headers: _json);
  });

  // POST /api/billing/invoices/:id/discount  { decision: approve|refuse, note? }  (Admin)
  // A discount over Billing's limit waits here. Refused: the discount is
  // removed and the invoice can be paid in full.
  router.post('/invoices/<id>/discount', (Request request, String id) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final rows = db.select('SELECT * FROM invoices WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Invoice not found', code: 'invoice_not_found');
    final inv = rows.first;
    if (inv['discount_status'] != 'pending') return badRequest('No discount is waiting', code: 'discount_not_pending');
    final body = jsonDecode(await request.readAsString()) as Map;
    final decision = body['decision'];
    if (decision != 'approve' && decision != 'refuse') return badRequest('decision must be approve or refuse');
    final note = (body['note'] as String?)?.trim();
    inTransaction(db, () {
      if (decision == 'approve') {
        db.execute("UPDATE invoices SET discount_status = 'approved' WHERE id = ?;", [inv['id']]);
      } else {
        db.execute("UPDATE invoices SET discount_status = 'refused', discount = 0 WHERE id = ?;", [inv['id']]);
        recalc(inv['id'] as int);
      }
      audit(inv['id'] as int, decision == 'approve' ? 'Discount approved' : 'Discount refused',
          '${inv['discount']}${note == null || note.isEmpty ? '' : ' · $note'}', user.username);
      // The cashier who gave it hears the answer.
      notifyUsers(db, 'discount_decided', [inv['created_by'] as String],
          actor: user.username,
          pid: inv['is_outside'] == 1 ? null : inv['pid'] as String,
          params: {
            'invoice': inv['id'],
            'number': inv['number'],
            'approved': decision == 'approve',
            'discount': inv['discount'],
            if (inv['is_outside'] == 1) 'name': inv['outside_name'],
          });
    });
    return Response.ok(jsonEncode(invoiceDetail(inv['id'] as int)), headers: _json);
  });

  // GET /api/billing/approvals — discounts waiting for Admin.
  router.get('/approvals', (Request request) {
    final denied = guard(request);
    if (denied != null) return denied;
    final rows = db.select("$invoiceSelect WHERE i.discount_status = 'pending' AND i.status != 'cancelled' ORDER BY i.updated_at;");
    return Response.ok(jsonEncode(rows.map(invoiceJson).toList()), headers: _json);
  });

  // -------------------------------------------------------- statement

  // GET /api/billing/statement?pid=  — what a patient was billed, has
  // paid and still owes, invoice by invoice, to print and hand over.
  // Reception may read it too (they collect at the desk). Cancelled
  // invoices and the internal change history are left out.
  router.get('/statement', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!statementRoles.contains(user.role)) return forbidden();
    final pid = request.url.queryParameters['pid'] ?? '';
    final patient = db.select('SELECT pid, p_name, doctor_name, hidden FROM patients WHERE pid = ?;', [pid]);
    if (patient.isEmpty || (patient.first['hidden'] == 1 && user.role != 'Admin')) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    final ids = db.select(
        "SELECT id FROM invoices WHERE pid = ? AND status != 'cancelled' ORDER BY created_at, id;", [pid]);
    final invoices = [
      for (final r in ids) {...invoiceDetail(r['id'] as int)!}..remove('history'),
    ];
    int sum(String key) => invoices.fold<int>(0, (s, i) => s + (i[key] as int));
    return Response.ok(
        jsonEncode({
          'pid': pid,
          'patientName': patient.first['p_name'],
          'doctorName': patient.first['doctor_name'],
          'generatedAt': sqliteUtc(DateTime.now()),
          'invoices': invoices,
          'total': sum('total'),
          'paid': sum('paid'),
          'balance': sum('balance'),
          'insuranceBalance': sum('insuranceBalance'),
          'patientBalance': sum('patientBalance'),
        }),
        headers: _json);
  });

  // ---------------------------------------------------------- reports

  router.get('/report', (Request request) {
    final denied = guard(request);
    if (denied != null) return denied;
    final from = utcParam(request.url.queryParameters['from']);
    final to = utcParam(request.url.queryParameters['to']);

    String range(String col) => [
          if (from != null) '$col >= ?',
          if (to != null) '$col < ?',
        ].map((c) => ' AND $c').join();
    final args = [if (from != null) from, if (to != null) to];

    // Invoices issued in the period, and what is still owed on them.
    final inv = db.select('''
      SELECT COUNT(*) AS n, COALESCE(SUM(total), 0) AS invoiced,
        COALESCE(SUM(total - paid), 0) AS outstanding
      FROM invoices WHERE status != 'cancelled'${range('created_at')};
    ''', args).first;
    final cancelled = db.select(
        "SELECT COUNT(*) AS n FROM invoices WHERE status = 'cancelled'${range('created_at')};",
        args).first['n'];
    // Money actually received in the period (on any invoice).
    final byMethod = db.select('''
      SELECT p.method, COALESCE(SUM(p.amount), 0) AS s FROM payments p
      JOIN invoices i ON i.id = p.invoice_id
      WHERE i.status != 'cancelled'${range('p.received_at')}
      GROUP BY p.method;
    ''', args);
    final methods = {for (final m in paymentMethods) m: 0};
    for (final r in byMethod) {
      methods[r['method'] as String] = r['s'] as int;
    }
    final byItem = db.select('''
      SELECT it.description AS label, SUM(it.qty) AS qty, SUM(it.line_total) AS amount
      FROM invoice_items it JOIN invoices i ON i.id = it.invoice_id
      WHERE i.status != 'cancelled'${range('i.created_at')}
      GROUP BY it.description ORDER BY amount DESC LIMIT 15;
    ''', args);

    // Insurance vs patient, for invoices issued in the period: what each
    // side was billed, has paid, and still owes; and per company.
    const insPaid = "(SELECT COALESCE(SUM(amount), 0) FROM payments WHERE invoice_id = i.id AND payer = 'insurance')";
    final split = db.select('''
      SELECT COALESCE(SUM(i.insurance_share), 0) AS ins_billed,
        COALESCE(SUM($insPaid), 0) AS ins_paid,
        COALESCE(SUM(i.total - i.insurance_share), 0) AS pat_billed,
        COALESCE(SUM(i.paid - $insPaid), 0) AS pat_paid
      FROM invoices i WHERE i.status != 'cancelled'${range('i.created_at')};
    ''', args).first;
    final byInsurer = db.select('''
      SELECT ic.name AS label, COUNT(*) AS n, SUM(i.insurance_share) AS billed, SUM($insPaid) AS paid
      FROM invoices i JOIN insurance_companies ic ON ic.id = i.insurance_company_id
      WHERE i.status != 'cancelled' AND i.insurance_share > 0${range('i.created_at')}
      GROUP BY ic.id ORDER BY billed DESC;
    ''', args);
    Map<String, int> side(String billed, String paid) => {
          'billed': split[billed] as int,
          'paid': split[paid] as int,
          'outstanding': (split[billed] as int) - (split[paid] as int),
        };

    return Response.ok(
        jsonEncode({
          'invoiceCount': inv['n'],
          'cancelledCount': cancelled,
          'invoiced': inv['invoiced'],
          'paid': methods.values.fold<int>(0, (a, b) => a + b),
          'outstanding': inv['outstanding'],
          'insurance': side('ins_billed', 'ins_paid'),
          'patients': side('pat_billed', 'pat_paid'),
          'byInsurer': byInsurer
              .map((r) => {
                    'label': r['label'],
                    'count': r['n'],
                    'billed': r['billed'],
                    'paid': r['paid'],
                    'outstanding': (r['billed'] as int) - (r['paid'] as int),
                  })
              .toList(),
          'byMethod': methods,
          'byItem': byItem
              .map((r) => {'label': r['label'], 'qty': r['qty'], 'amount': r['amount']})
              .toList(),
        }),
        headers: _json);
  });

  // -------------------------------------------------------- insurers

  Map<String, dynamic> insurerJson(Row r) => {'id': r['id'], 'name': r['name'], 'active': r['active'] == 1};

  router.get('/insurers', (Request request) {
    final denied = guard(request);
    if (denied != null) return denied;
    final all = request.url.queryParameters['includeInactive'] == 'true';
    final rows = db.select(
        'SELECT * FROM insurance_companies ${all ? '' : 'WHERE active = 1'} ORDER BY name COLLATE NOCASE;');
    return Response.ok(jsonEncode(rows.map(insurerJson).toList()), headers: _json);
  });

  router.post('/insurers', (Request request) async {
    final denied = guard(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String? ?? '').trim();
    if (name.isEmpty || name.length > 120) return badRequest('Enter a name', code: 'name_required');
    final row = inTransaction(db, () {
      db.execute('INSERT INTO insurance_companies (name) VALUES (?);', [name]);
      final id = db.lastInsertRowId;
      audit(null, 'Insurer added', name, who(request));
      return db.select('SELECT * FROM insurance_companies WHERE id = ?;', [id]).first;
    });
    return Response(201, body: jsonEncode(insurerJson(row)), headers: _json);
  });

  router.put('/insurers/<id>', (Request request, String id) async {
    final denied = guard(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM insurance_companies WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Insurance company not found', code: 'insurer_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = (body['name'] as String?)?.trim();
    final active = body['active'] as bool?;
    if (name != null && (name.isEmpty || name.length > 120)) return badRequest('Enter a name', code: 'name_required');
    db.execute('UPDATE insurance_companies SET name = COALESCE(?, name), active = COALESCE(?, active) WHERE id = ?;',
        [name, active == null ? null : (active ? 1 : 0), rows.first['id']]);
    final row = db.select('SELECT * FROM insurance_companies WHERE id = ?;', [rows.first['id']]).first;
    return Response.ok(jsonEncode(insurerJson(row)), headers: _json);
  });

  router.get('/audit', (Request request) {
    final denied = guard(request);
    if (denied != null) return denied;
    // Paged (was a silent cap of 300).
    final page = Paging.of(request, defaultLimit: 300);
    final total = db.select('SELECT COUNT(*) AS n FROM billing_audit;').first['n'] as int;
    final rows = db.select('''
      SELECT a.*, i.number FROM billing_audit a LEFT JOIN invoices i ON i.id = a.invoice_id
      ORDER BY a.timestamp DESC, a.id DESC ${page.sql};
    ''', page.args);
    return page.respond(
        rows
            .map((r) => {
                  'invoiceId': r['invoice_id'],
                  'number': r['number'],
                  'action': r['action'],
                  'details': r['details'],
                  'username': r['username'],
                  'timestamp': r['timestamp'],
                })
            .toList(),
        total);
  });

  return router;
}

/// One invoice line as sent by the app.
class _Line {
  final int? id;
  final int? serviceId;
  final String description;
  final int qty;
  final int unitPrice;
  _Line(this.id, this.serviceId, this.description, this.qty, this.unitPrice);
}
