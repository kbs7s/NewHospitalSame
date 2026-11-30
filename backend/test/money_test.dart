import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/money.dart';

import 'helpers.dart';

/// 1.9.0, stage A: the patient account during a stay — deposits,
/// automatic charges, discharge clearance, reversals, discount control
/// and cashier shifts.
void main() {
  late TestServer s;
  late String billing, reception, nurse;
  setUp(() async {
    s = await TestServer.start();
    billing = await s.makeUser('cashier', 'Billing');
    reception = await s.makeUser('desk', 'Reception');
    nurse = await s.makeUser('nurse', 'Nurse');
  });
  tearDown(() => s.close());

  Future<Map<String, dynamic>> ok(dynamic call, [int status = 200]) async {
    final r = await call;
    final body = await s.json(r);
    expect(r.statusCode, status, reason: '$body');
    return (body as Map).cast<String, dynamic>();
  }

  Future<String> code(dynamic call, int status) async {
    final r = await call;
    final body = await s.json(r) as Map;
    expect(r.statusCode, status, reason: '$body');
    return body['code'] as String;
  }

  Future<Map<String, dynamic>> account(String pid) => ok(s.call('GET', '/api/money/patients/$pid/account', token: billing));

  /// Moves every "Room assigned" of [pid] back by [days].
  void ageRoom(String pid, int days, {int? movementIndex}) {
    final ids = [for (final r in s.appDb.db.select(
        "SELECT id FROM patient_movements WHERE pid = ? AND action = 'Room assigned' ORDER BY id;", [pid])) r['id']];
    for (final id in movementIndex == null ? ids : [ids[movementIndex]]) {
      s.appDb.db.execute("UPDATE patient_movements SET timestamp = datetime(timestamp, '-$days days') WHERE id = ?;", [id]);
    }
  }

  Future<int> room(String number, int rate) async {
    final r = await ok(s.call('POST', '/api/rooms', token: s.admin,
        body: {'roomNumber': number, 'floor': '1', 'bedCount': 2, 'dailyRate': rate}), 201);
    return r['id'] as int;
  }

  Future<Map<String, dynamic>> invoice(String pid, {int price = 100000, int discount = 0, String? reason, String? token}) =>
      ok(s.call('POST', '/api/billing/invoices', token: token ?? billing, body: {
        'pid': pid,
        'items': [
          {'description': 'Consultation', 'qty': 1, 'unitPrice': price}
        ],
        if (discount > 0) 'discount': discount,
        if (reason != null) 'discountReason': reason,
      }), 201);

  Future<Map<String, dynamic>> pay(int invoiceId, Object amount,
          {String currency = 'IQD', String method = 'cash', String? token, int status = 201}) =>
      ok(s.call('POST', '/api/billing/invoices/$invoiceId/payments',
          token: token ?? billing, body: {'amount': amount, 'currency': currency, 'method': method}), status);

  group('deposits and refunds', () {
    test('Reception takes a numbered deposit; the account shows it; only money roles refund', () async {
      await s.addPatient('D1');
      final dep = await ok(s.call('POST', '/api/money/patients/D1/deposits',
          token: reception, body: {'amount': 500000, 'method': 'cash'}), 201);
      expect(dep['number'], 'DEP-${DateTime.now().year}-0001');
      expect([dep['amount'], dep['currency'], dep['receivedBy']], [500000, 'IQD', 'desk']);
      expect((await account('D1'))['depositBalance'], 500000);
      expect((await account('D1'))['net'], -500000);

      for (final t in [nurse, await s.makeUser('lab1', 'Lab')]) {
        expect((await s.call('POST', '/api/money/patients/D1/deposits', token: t, body: {'amount': 1})).statusCode, 403);
      }
      expect((await s.call('POST', '/api/money/patients/D1/refunds',
              token: reception, body: {'amount': 1, 'reason': 'x'})).statusCode, 403);
      expect(await code(s.call('POST', '/api/money/patients/D1/refunds', token: billing, body: {'amount': 100}), 400),
          'reason_required');
      expect(await code(s.call('POST', '/api/money/patients/D1/refunds',
          token: billing, body: {'amount': 600000, 'reason': 'leaving'}), 400), 'deposit_too_low');
      // 1.17.0: a refund waits for Admin's approval.
      final rfd = await ok(s.approved(s.call('POST', '/api/money/patients/D1/refunds',
          token: billing, body: {'amount': 200000, 'reason': 'Left early', 'method': 'cash'})), 201);
      expect(rfd['number'], 'RFD-${DateTime.now().year}-0001');
      expect((await account('D1'))['depositBalance'], 300000);
    });

    test('1.24.2: a refund only gives back what the patient does not owe', () async {
      await s.addPatient('D9');
      await ok(s.call('POST', '/api/money/patients/D9/deposits',
          token: reception, body: {'amount': 500000, 'method': 'cash'}), 201);
      await invoice('D9', price: 100000);
      // The whole deposit while 100,000 is unpaid: refused, for Admin too.
      for (final t in [billing, s.admin]) {
        final r = await s.call('POST', '/api/money/patients/D9/refunds',
            token: t, body: {'amount': 500000, 'reason': 'leaving'});
        final b = await s.json(r) as Map;
        expect([r.statusCode, b['code'], b['params']['available'], b['params']['owed']],
            [400, 'refund_over_credit', 400000, 100000]);
      }
      await ok(s.approved(s.call('POST', '/api/money/patients/D9/refunds',
          token: billing, body: {'amount': 400000, 'reason': 'leaving', 'method': 'cash'})), 201);
      final a = await account('D9');
      expect([a['depositBalance'], a['owed'], a['net']], [100000, 100000, 0]);
    });

    test('a deposit pays an invoice; USD is converted at Admin\'s rate', () async {
      await s.addPatient('D2');
      expect(await code(s.call('POST', '/api/money/patients/D2/deposits',
          token: billing, body: {'amount': 100.5, 'currency': 'USD'}), 400), 'usd_rate_missing');
      await ok(s.call('PUT', '/api/money/settings', token: s.admin, body: {'usdRate': 1310}));
      final usd = await ok(s.call('POST', '/api/money/patients/D2/deposits',
          token: billing, body: {'amount': 100.5, 'currency': 'USD', 'method': 'cash'}), 201);
      expect([usd['currency'], usd['amountCur'], usd['rate'], usd['amount']], ['USD', 10050, 1310, 131655]);
      expect(await code(s.call('POST', '/api/money/patients/D2/deposits',
          token: billing, body: {'amount': 1.005, 'currency': 'USD'}), 400), 'invalid_amount');

      final inv = await invoice('D2', price: 100000);
      expect(await code(s.call('POST', '/api/money/patients/D2/apply-deposit',
          token: billing, body: {'invoiceId': inv['id'], 'amount': 120000}), 400), 'amount_over_balance');
      final acc = await ok(s.call('POST', '/api/money/patients/D2/apply-deposit',
          token: billing, body: {'invoiceId': inv['id'], 'amount': 100000}));
      expect([acc['owed'], acc['depositBalance'], acc['net']], [0, 31655, -31655]);
      final detail = await ok(s.call('GET', '/api/billing/invoices/${inv['id']}', token: billing));
      expect([detail['status'], (detail['payments'] as List).single['method']], ['paid', 'deposit']);
    });
  });

  group('automatic stay charges', () {
    test('room nights, split by room, at least one night, never twice', () async {
      await room('10', 50000);
      await room('20', 80000);
      await s.addPatient('S1');
      await s.call('POST', '/api/patients/S1/assign-floor', token: s.admin, body: {'roomNumber': '10', 'floor': '1'});
      var acc = await account('S1');
      expect(acc['openInvoiceId'], isNotNull);
      expect([for (final l in acc['openLines'] as List) [l['qty'], l['unitPrice'], l['auto']]], [
        [1, 50000, true]
      ], reason: 'a same-day stay counts as one night');

      ageRoom('S1', 3);
      await account('S1');
      await account('S1'); // syncing again changes nothing
      acc = await account('S1');
      expect([for (final l in acc['openLines'] as List) l['qty']], [3]);

      // Moved to room 20 one day ago: 2 nights in 10, then 1 in 20.
      await s.call('POST', '/api/patients/S1/assign-floor', token: s.admin, body: {'roomNumber': '20', 'floor': '1'});
      ageRoom('S1', 1, movementIndex: 1);
      acc = await account('S1');
      expect([for (final l in acc['openLines'] as List) [l['qty'], l['unitPrice']]], [
        [2, 50000],
        [1, 80000]
      ]);
      expect(acc['charges'], 180000);
      expect(s.count("SELECT COUNT(*) FROM invoice_items WHERE auto_source LIKE 'room:%';"), 2);
    });

    test('lab tests and operations linked to prices; Billing edits and removals stick', () async {
      s.appDb.db.execute("INSERT INTO lab_tests (name) VALUES ('CBC');");
      final testId = s.appDb.db.lastInsertRowId;
      final cbc = await ok(s.call('POST', '/api/billing/services',
          token: s.admin, body: {'name': 'CBC test', 'price': 15000, 'labTestId': testId}), 201);
      expect(cbc['labTestId'], testId);
      await ok(s.call('POST', '/api/billing/services', token: s.admin, body: {
        'name': 'Appendectomy', 'price': 1000000, 'operationName': 'appendectomy',
      }), 201);
      await s.addPatient('S2');
      final orders = await s.json(await s.call('POST', '/api/lab/orders',
          token: s.admin, body: {'pid': 'S2', 'testIds': [testId, testId]})) as List;
      var acc = await account('S2');
      expect([for (final l in acc['openLines'] as List) l['description']], ['CBC test', 'CBC test']);

      // A cancelled test leaves the open invoice.
      await ok(s.call('POST', '/api/lab/orders/${orders.last['id']}/cancel', token: s.admin));
      acc = await account('S2');
      expect(acc['openLines'], hasLength(1));

      // A finished operation is charged.
      s.appDb.db.execute("INSERT INTO operating_rooms (name) VALUES ('OR 1');");
      s.appDb.db.execute('''
        INSERT INTO or_bookings (or_room_id, pid, surgeon, surgery_type, start_at, end_at, status, created_by)
        VALUES (1, 'S2', 'Dr Saad', 'Appendectomy', datetime('now'), datetime('now', '+1 hour'), 'in_progress', 'admin');
      ''');
      await ok(s.call('POST', '/api/patients/S2/finish-surgery', token: s.admin));
      final invoiceId = (await account('S2'))['openInvoiceId'] as int;
      var detail = await ok(s.call('GET', '/api/billing/invoices/$invoiceId', token: billing));
      final op = (detail['items'] as List).firstWhere((l) => l['description'] == 'Appendectomy');
      // 1.10.0: no surgeon share on the line any more.
      expect([op['unitPrice'], op['auto'], op.containsKey('doctorShare')], [1000000, true, false]);
      // Payments wait until the stay invoice is final.
      expect(await code(s.call('POST', '/api/billing/invoices/$invoiceId/payments',
          token: billing, body: {'amount': 1000, 'method': 'cash'}), 409), 'invoice_open');

      // Billing lowers the CBC price and removes the operation line.
      final items = [
        for (final l in detail['items'] as List)
          if (l['description'] != 'Appendectomy')
            {'id': l['id'], 'description': l['description'], 'qty': l['qty'], 'unitPrice': 10000}
      ];
      await ok(s.approved(s.call('PUT', '/api/billing/invoices/$invoiceId', token: billing, body: {'items': items})));
      await account('S2');
      detail = await ok(s.call('GET', '/api/billing/invoices/$invoiceId', token: billing));
      expect([for (final l in detail['items'] as List) [l['unitPrice'], l['autoEdited']]], [
        [10000, true]
      ], reason: 'the edited line stays as Billing left it; the removed one never comes back');
      expect(s.count('SELECT COUNT(*) FROM billing_auto_skips;'), 1);

      final fin = await ok(s.call('POST', '/api/money/patients/S2/finalize', token: billing));
      expect(fin['openInvoiceId'], isNull);
      await pay(invoiceId, 10000);
    });
  });

  group('discharge clearance', () {
    Future<void> owe(String pid, int amount) async {
      await s.addPatient(pid);
      await invoice(pid, price: amount);
    }

    test('a patient who owes needs Billing\'s approval to leave; then the nurse discharges', () async {
      await owe('C1', 100000);
      expect(await code(s.call('POST', '/api/patients/C1/discharge', token: nurse), 409), 'discharge_blocked');
      expect(s.count("SELECT discharged FROM patients WHERE pid = 'C1';"), 0);
      expect((await s.call('POST', '/api/money/patients/C1/discharge-approval', token: nurse, body: {'reason': 'x'}))
          .statusCode, 403);
      expect(await code(s.call('POST', '/api/money/patients/C1/discharge-approval', token: billing, body: {}), 400),
          'reason_required');
      await ok(s.call('POST', '/api/money/patients/C1/discharge-approval',
          token: billing, body: {'reason': 'Family pays tomorrow'}));
      await ok(s.call('POST', '/api/patients/C1/discharge', token: nurse));
      expect(s.count("SELECT COUNT(*) FROM discharge_approvals WHERE pid = 'C1' AND used_at IS NOT NULL;"), 1);
      expect(s.count("SELECT COUNT(*) FROM billing_audit WHERE action = 'Discharge approved with balance';"), 1);
    });

    test('Admin approves while discharging; a deposit or an insurer\'s balance doesn\'t block; the setting turns it off',
        () async {
      await owe('C2', 100000);
      await ok(s.call('POST', '/api/patients/C2/discharge', token: s.admin, body: {'approvalReason': 'Charity case'}));

      await owe('C3', 100000);
      await ok(s.call('POST', '/api/money/patients/C3/deposits', token: billing, body: {'amount': 100000}), 201);
      await ok(s.call('POST', '/api/patients/C3/discharge', token: nurse));

      await s.addPatient('C4');
      final inv = await ok(s.call('POST', '/api/billing/invoices', token: billing, body: {
        'pid': 'C4',
        'items': [{'description': 'Surgery', 'qty': 1, 'unitPrice': 100000}],
        'insuranceCompanyId': await () async {
          return (await ok(s.call('POST', '/api/billing/insurers', token: billing, body: {'name': 'Ins'}), 201))['id'];
        }(),
        'insuranceShare': 100000,
      }), 201);
      expect(inv['patientBalance'], 0);
      await ok(s.call('POST', '/api/patients/C4/discharge', token: nurse));

      await owe('C5', 5000);
      await ok(s.call('PUT', '/api/money/settings', token: s.admin, body: {'blockDischarge': false}));
      await ok(s.call('POST', '/api/patients/C5/discharge', token: nurse));
    });

    test('discharge makes the stay invoice final; the clearance slip says when nothing is owed', () async {
      await room('30', 40000);
      await s.addPatient('C6');
      await s.call('POST', '/api/patients/C6/assign-floor', token: s.admin, body: {'roomNumber': '30', 'floor': '1'});
      ageRoom('C6', 2);
      await ok(s.call('POST', '/api/money/patients/C6/deposits', token: reception, body: {'amount': 100000}), 201);
      var clear = await ok(s.call('GET', '/api/money/patients/C6/clearance', token: billing));
      expect([clear['owed'], clear['cleared']], [80000, true]);
      await ok(s.call('POST', '/api/patients/C6/discharge', token: nurse));
      final acc = await account('C6');
      expect([acc['openInvoiceId'], (acc['invoices'] as List).single['isOpen']], [null, false]);
      // After discharge nothing more is added.
      ageRoom('C6', 5);
      expect((await account('C6'))['charges'], 80000);
      clear = await ok(s.call('GET', '/api/money/patients/C6/clearance', token: billing));
      expect(clear['net'], -20000);
    });
  });

  group('corrections and discounts', () {
    test('Admin reverses a payment: nothing is deleted; the invoice can be edited again', () async {
      await s.addPatient('R1');
      final inv = await invoice('R1', price: 50000);
      var d = await pay(inv['id'] as int, 50000);
      final paymentId = (d['payments'] as List).single['id'];
      expect(await code(s.call('PUT', '/api/billing/invoices/${inv['id']}',
          token: billing, body: {'items': [{'description': 'x', 'qty': 1, 'unitPrice': 1}]}), 400), 'invoice_has_payments');
      // 1.24.3: a cashier asks; it waits for Admin (refused here, so Admin reverses it below).
      final asked = await s.call('POST', '/api/billing/payments/$paymentId/reverse', token: billing, body: {'reason': 'x'});
      final change = (await s.json(asked))['change'] as Map;
      expect([asked.statusCode, change['kind'], change['details']['amount']], [202, 'payment_reverse', 50000]);
      await ok(s.call('POST', '/api/changes/${change['id']}/decide', token: s.admin, body: {'decision': 'refuse'}));
      expect((await s.call('POST', '/api/billing/payments/$paymentId/reverse', token: reception, body: {'reason': 'x'}))
          .statusCode, 403);
      expect(await code(s.call('POST', '/api/billing/payments/$paymentId/reverse', token: s.admin, body: {}), 400),
          'reason_required');
      d = await ok(s.call('POST', '/api/billing/payments/$paymentId/reverse', token: s.admin, body: {'reason': 'Wrong patient'}));
      expect([d['paid'], d['status']], [0, 'unpaid']);
      final payments = d['payments'] as List;
      expect([for (final p in payments) p['amount']], [50000, -50000]);
      expect(payments.first['reversed'], true);
      expect(await code(s.call('POST', '/api/billing/payments/$paymentId/reverse', token: s.admin, body: {'reason': 'again'}), 400),
          'payment_already_reversed');
      d = await ok(s.approved(s.call('PUT', '/api/billing/invoices/${inv['id']}',
          token: billing, body: {'items': [{'description': 'Consultation', 'qty': 1, 'unitPrice': 40000}]})));
      expect(d['total'], 40000);
      expect(s.count('SELECT COUNT(*) FROM payments;'), 2);
      expect((d['history'] as List).map((h) => h['action']), containsAll(['Payment reversed', 'Edited']));
    });

    test('discounts need a reason; above Billing\'s limit they wait for Admin', () async {
      await s.addPatient('X1');
      expect(await code(s.call('POST', '/api/billing/invoices', token: billing, body: {
        'pid': 'X1', 'items': [{'description': 'a', 'qty': 1, 'unitPrice': 100000}], 'discount': 5000,
      }), 400), 'discount_reason_required');
      final small = await invoice('X1', discount: 10000, reason: 'Staff family');
      expect(small['discountStatus'], 'approved');
      final big = await invoice('X1', discount: 15000, reason: 'Poor family');
      expect(big['discountStatus'], 'pending');
      expect(await code(s.call('POST', '/api/billing/invoices/${big['id']}/payments',
          token: billing, body: {'amount': 1000, 'method': 'cash'}), 409), 'discount_pending');
      final waiting = await s.json(await s.call('GET', '/api/billing/approvals', token: s.admin)) as List;
      expect([for (final w in waiting) w['id']], [big['id']]);
      expect((await s.call('POST', '/api/billing/invoices/${big['id']}/discount',
              token: billing, body: {'decision': 'approve'}))
          .statusCode, 403);
      final approved = await ok(s.call('POST', '/api/billing/invoices/${big['id']}/discount',
          token: s.admin, body: {'decision': 'approve'}));
      expect(approved['discountStatus'], 'approved');
      await pay(big['id'] as int, 85000);

      // Admin's own discount needs no approval; a refused one is removed.
      expect((await invoice('X1', discount: 90000, reason: 'Charity', token: s.admin))['discountStatus'], 'approved');
      final other = await invoice('X1', discount: 50000, reason: 'Asked');
      final refused = await ok(s.call('POST', '/api/billing/invoices/${other['id']}/discount',
          token: s.admin, body: {'decision': 'refuse'}));
      expect([refused['discountStatus'], refused['discount'], refused['total']], ['refused', 0, 100000]);

      await ok(s.call('PUT', '/api/money/settings', token: s.admin, body: {'discountLimitPct': 20}));
      expect((await invoice('X1', discount: 15000, reason: 'ok'))['discountStatus'], 'approved');
    });
  });

  group('cashier shifts', () {
    test('every money action belongs to the open shift; closing stores the count and the difference', () async {
      await ok(s.call('PUT', '/api/money/settings', token: s.admin, body: {'usdRate': 1300}));
      await s.addPatient('Z1');
      final inv = await invoice('Z1', price: 200000);
      await pay(inv['id'] as int, 100000);
      await pay(inv['id'] as int, 50000, method: 'card');
      // 1.24.2: a refund only goes to a patient who owes nothing.
      await s.addPatient('Z2');
      await ok(s.call('POST', '/api/money/patients/Z2/deposits',
          token: billing, body: {'amount': 20, 'currency': 'USD', 'method': 'cash'}), 201);
      await ok(s.approved(s.call('POST', '/api/money/patients/Z2/refunds',
          token: billing, body: {'amount': 5000, 'method': 'cash', 'reason': 'change'})), 201);
      final current = await ok(s.call('GET', '/api/money/shifts/current', token: billing));
      final shift = current['shift'] as Map;
      expect([shift['expectedIqd'], shift['expectedUsdCents']], [95000, 2000]);
      expect((current['entries'] as List), hasLength(4));

      final closed = await ok(s.call('POST', '/api/money/shifts/close',
          token: billing, body: {'countedIqd': 94000, 'countedUsd': 20}));
      final c = closed['shift'] as Map;
      expect([c['countedIqd'], c['differenceIqd'], c['differenceUsdCents']], [94000, -1000, 0]);
      expect(await code(s.call('POST', '/api/money/shifts/close', token: billing, body: {'countedIqd': 1}), 400),
          'no_open_shift');
      // The closed shift doesn't change: the next payment opens a new one.
      await pay(inv['id'] as int, 10000);
      final shifts = await s.json(await s.call('GET', '/api/money/shifts', token: billing)) as List;
      expect(shifts, hasLength(2));
      expect(s.count('SELECT counted_iqd FROM cash_shifts WHERE id = ?;', [c['id']]), 94000);
      // Admin sees everyone's shifts; Reception only their own.
      await ok(s.call('POST', '/api/money/patients/Z1/deposits', token: reception, body: {'amount': 1000}), 201);
      expect((await s.json(await s.call('GET', '/api/money/shifts', token: s.admin)) as List), hasLength(3));
      expect((await s.json(await s.call('GET', '/api/money/shifts', token: reception)) as List), hasLength(1));
      expect((await s.call('GET', '/api/money/shifts/${c['id']}', token: reception)).statusCode, 404);
    });

    test('a USD payment on an invoice is converted, and can\'t be more than the balance', () async {
      await ok(s.call('PUT', '/api/money/settings', token: s.admin, body: {'usdRate': 1310}));
      await s.addPatient('U1');
      final inv = await invoice('U1', price: 131000);
      expect(await code(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': 101, 'currency': 'USD', 'method': 'cash'}), 400), 'amount_over_balance');
      final d = await pay(inv['id'] as int, 100, currency: 'USD');
      final p = (d['payments'] as List).single;
      expect([p['amount'], p['currency'], p['amountCur'], p['rate'], d['status']], [131000, 'USD', 10000, 1310, 'paid']);
    });
  });

  test('a failure part way keeps nothing (deposit, payment)', () async {
    await s.addPatient('F1');
    s.failNext('billing_audit');
    expect((await s.call('POST', '/api/money/patients/F1/deposits', token: billing, body: {'amount': 1000})).statusCode, 409);
    expect(s.count('SELECT COUNT(*) FROM deposits;'), 0);
    expect(s.count('SELECT COUNT(*) FROM cash_shifts;'), 0);
  });

  test('Reception sees the account card; Nurse, Lab and Writer get 403', () async {
    await s.addPatient('P1');
    expect((await s.call('GET', '/api/money/patients/P1/account', token: reception)).statusCode, 200);
    for (final role in ['Nurse', 'Lab', 'Writer']) {
      final t = await s.makeUser('u$role', role);
      expect((await s.call('GET', '/api/money/patients/P1/account', token: t)).statusCode, 403, reason: role);
      expect((await s.call('GET', '/api/billing/invoices', token: t)).statusCode, 403, reason: role);
    }
    expect((await s.call('POST', '/api/money/patients/P1/finalize', token: reception)).statusCode, 403);
  });

  test('settings: only Admin changes them, and values are checked', () async {
    expect((await ok(s.call('GET', '/api/money/settings', token: billing))),
        {'usdRate': 0, 'discountLimitPct': 10, 'blockDischarge': true});
    expect((await s.call('PUT', '/api/money/settings', token: billing, body: {'usdRate': 1})).statusCode, 403);
    expect((await s.call('PUT', '/api/money/settings', token: s.admin, body: {'discountLimitPct': 120})).statusCode, 400);
  });

  test('payments from before 1.9.0 are kept and count as IQD', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_pay_');
    final path = '${dir.path}/old.db';
    AppDatabase.open(path: path).close();
    final raw = sqlite3.open(path);
    raw.execute('PRAGMA foreign_keys = OFF;');
    raw.execute('DROP TABLE payments;');
    raw.execute('''
      CREATE TABLE payments (id INTEGER PRIMARY KEY AUTOINCREMENT, invoice_id INTEGER NOT NULL REFERENCES invoices(id),
        amount INTEGER NOT NULL CHECK (amount > 0), method TEXT NOT NULL CHECK (method IN ('cash', 'card', 'transfer')),
        payer TEXT NOT NULL DEFAULT 'patient', note TEXT, received_by TEXT NOT NULL,
        received_at TEXT NOT NULL DEFAULT (datetime('now')));
    ''');
    raw.execute("INSERT INTO invoices (id, number, pid, total, insurance_share, paid, status, created_by) VALUES (1, 'INV-1', 'P', 5000, 5000, 5000, 'paid', 'a');");
    raw.execute("INSERT INTO payments (invoice_id, amount, method, payer, received_by) VALUES (1, 5000, 'card', 'insurance', 'a');");
    raw.dispose();
    final db = AppDatabase.open(path: path);
    final p = db.db.select('SELECT * FROM payments;').single;
    expect([p['amount'], p['method'], p['payer'], p['currency'], p['amount_cur']], [5000, 'card', 'insurance', 'IQD', 5000]);
    expect(patientMoney(db.db, 'P').owed, 0);
    db.close();
    await dir.delete(recursive: true);
  });
}
