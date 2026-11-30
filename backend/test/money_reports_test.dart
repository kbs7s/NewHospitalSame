import 'package:test/test.dart';

import 'helpers.dart';

/// 1.9.0, stage B: doctor shares and payouts, USD, the billing reports
/// and the Billing dashboard.
void main() {
  late TestServer s;
  late String billing;
  setUp(() async {
    s = await TestServer.start();
    billing = await s.makeUser('cashier', 'Billing');
  });
  tearDown(() => s.close());

  Future<dynamic> ok(dynamic call, [int status = 200]) async {
    final r = await call;
    final body = await s.json(r);
    expect(r.statusCode, status, reason: '$body');
    return body;
  }

  Future<Map<String, dynamic>> invoice(String pid, List<Map<String, dynamic>> items,
          {int discount = 0, String? token}) async =>
      (await ok(
              s.call('POST', '/api/billing/invoices', token: token ?? billing, body: {
                'pid': pid,
                'items': items,
                if (discount > 0) ...{'discount': discount, 'discountReason': 'family'},
              }),
              201) as Map)
          .cast<String, dynamic>();

  Future<void> payAll(Map<String, dynamic> inv) =>
      ok(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': inv['total'], 'method': 'cash'}), 201);

  group('doctor shares (removed in 1.10.0)', () {
    test('the dues and payout endpoints are gone; old shares and payouts stay in the database', () async {
      // Data from 1.9: a line with a doctor share and a payout.
      await s.addPatient('H1');
      final inv = await invoice('H1', [
        {'description': 'Hernia repair', 'qty': 1, 'unitPrice': 800000}
      ]);
      final lineId = s.appDb.db.select('SELECT id FROM invoice_items WHERE invoice_id = ?;', [inv['id']]).single['id'];
      s.appDb.db.execute(
          "UPDATE invoice_items SET doctor_name = 'Dr Ali', doctor_role = 'surgeon', doctor_share = 200000 WHERE id = ?;",
          [lineId]);
      s.appDb.db.execute(
          "INSERT INTO doctor_payouts (number, doctor_name, amount, method, paid_by) VALUES ('DPO-2026-0001', 'Dr Ali', 50000, 'cash', 'x');");
      s.appDb.db.execute("UPDATE billing_services SET share_type = 'percent', share_value = 25;");

      for (final (m, path) in [('GET', '/api/money/doctor-dues'), ('GET', '/api/money/payouts'), ('POST', '/api/money/payouts')]) {
        expect((await s.call(m, path, token: s.admin, body: m == 'POST' ? {'doctorName': 'Dr Ali', 'amount': 1} : null)).statusCode,
            404, reason: '$m $path');
      }
      // Lines no longer show or take a doctor; editing keeps the old values.
      var d = await ok(s.call('GET', '/api/billing/invoices/${inv['id']}', token: billing)) as Map;
      final line = (d['items'] as List).single as Map;
      expect(line.containsKey('doctorName'), isFalse);
      // 1.17.0: Billing's edit waits for Admin's approval.
      d = await ok(s.approved(s.call('PUT', '/api/billing/invoices/${inv['id']}', token: billing, body: {
        'items': [
          {'id': lineId, 'description': 'Hernia repair', 'qty': 1, 'unitPrice': 700000, 'doctorName': 'Dr X', 'doctorShare': 1}
        ]
      }))) as Map;
      final kept = s.appDb.db.select('SELECT * FROM invoice_items WHERE invoice_id = ?;', [inv['id']]).single;
      expect([kept['unit_price'], kept['doctor_name'], kept['doctor_share']], [700000, 'Dr Ali', 200000]);
      expect(s.count('SELECT COUNT(*) FROM doctor_payouts;'), 1);
      // Prices no longer carry a share.
      final prices = await ok(s.call('GET', '/api/billing/services', token: billing)) as List;
      expect(prices.every((p) => !(p as Map).containsKey('shareType')), isTrue);
    });
  });

  group('reports', () {
    test('daily cash by user, method and currency; income by service, by the patient\'s doctor, and outside', () async {
      await ok(s.call('PUT', '/api/money/settings', token: s.admin, body: {'usdRate': 1300}));
      await s.addPatient('R1', extra: {'doctorName': 'Dr Ali'});
      final inv = await invoice('R1', [
        {'description': 'Consultation', 'qty': 2, 'unitPrice': 25000},
        {'description': 'X-ray', 'qty': 1, 'unitPrice': 30000},
      ], discount: 2000);
      await ok(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': 52000, 'method': 'cash'}), 201);
      await ok(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': 20, 'currency': 'USD', 'method': 'card'}), 201);
      await ok(s.call('POST', '/api/money/patients/R1/deposits', token: s.admin, body: {'amount': 10000}), 201);
      await ok(s.call('POST', '/api/money/patients/R1/refunds',
          token: s.admin, body: {'amount': 4000, 'reason': 'change'}), 201);

      final cash = await ok(s.call('GET', '/api/money/reports/daily-cash', token: billing)) as Map;
      expect({for (final r in cash['rows'] as List) r['day']}, {DateTime.now().toIso8601String().substring(0, 10)});
      expect([for (final r in cash['rows'] as List) [r['user'], r['method'], r['currency'], r['inIqd'], r['outIqd'], r['netCur']]], [
        ['admin', 'cash', 'IQD', 10000, 4000, 6000],
        ['cashier', 'card', 'USD', 26000, 0, 2000],
        ['cashier', 'cash', 'IQD', 52000, 0, 52000],
      ]);
      expect([cash['inIqd'], cash['outIqd'], cash['netIqd'], cash['netUsdCents']], [88000, 4000, 84000, 2000]);
      // A range that ends before today has nothing.
      final none = await ok(s.call('GET', '/api/money/reports/daily-cash?to=2020-01-01T00:00:00Z', token: billing)) as Map;
      expect(none['rows'], isEmpty);

      // An outside patient's invoice counts as "Outside".
      await ok(s.call('POST', '/api/billing/invoices', token: billing, body: {
        'outside': {'name': 'Walk-in visitor'},
        'items': [
          {'description': 'X-ray', 'qty': 1, 'unitPrice': 30000}
        ],
      }), 201);
      final income = await ok(s.call('GET', '/api/money/reports/income', token: billing)) as Map;
      expect([for (final r in income['byService'] as List) [r['name'], r['qty'], r['amount']]], [
        ['X-ray', 2, 60000],
        ['Consultation', 2, 50000],
      ]);
      expect([for (final r in income['byDoctor'] as List) [r['doctorName'], r['outside'], r['count'], r['amount']]], [
        ['Dr Ali', false, 1, 80000],
        [null, true, 1, 30000],
      ]);
      expect([income['outsideCount'], income['outsideAmount']], [1, 30000]);
      expect([income['gross'], income['discount'], income['net'], income['paid']], [110000, 2000, 108000, 78000]);
    });

    test('patient balances by age: 0-30, 31-60, 61-90, 90+ days', () async {
      await s.addPatient('A1');
      await s.addPatient('A2');
      for (final (pid, days, amount) in [('A1', 0, 1000), ('A1', 45, 2000), ('A1', 75, 3000), ('A2', 120, 4000), ('A2', 30, 500)]) {
        final inv = await invoice(pid, [
          {'description': 'x', 'qty': 1, 'unitPrice': amount}
        ]);
        s.appDb.db.execute("UPDATE invoices SET created_at = datetime('now', '-$days days', '-1 hour') WHERE id = ?;", [inv['id']]);
      }
      // Fully paid: not owed.
      await payAll(await invoice('A2', [
        {'description': 'paid', 'qty': 1, 'unitPrice': 9999}
      ]));
      final aging = await ok(s.call('GET', '/api/money/reports/aging', token: billing)) as Map;
      expect([for (final p in aging['patients'] as List) [p['pid'], p['d0_30'], p['d31_60'], p['d61_90'], p['d90'], p['total']]], [
        ['A1', 1000, 2000, 3000, 0, 6000],
        ['A2', 500, 0, 0, 4000, 4500],
      ]);
      expect(aging['totals'], {'d0_30': 1500, 'd31_60': 2000, 'd61_90': 3000, 'd90': 4000, 'total': 10500});
    });

    test('money owed per insurer, and an insurer\'s statement', () async {
      final ins = await ok(s.call('POST', '/api/billing/insurers', token: billing, body: {'name': 'Gulf Care'}), 201) as Map;
      await s.addPatient('I1');
      final inv = await ok(s.call('POST', '/api/billing/invoices', token: billing, body: {
        'pid': 'I1',
        'items': [{'description': 'Surgery', 'qty': 1, 'unitPrice': 1000000}],
        'insuranceCompanyId': ins['id'],
        'policyNumber': 'POL-7',
        'insuranceShare': 800000,
      }), 201) as Map;
      await ok(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': 300000, 'method': 'transfer', 'payer': 'insurance'}), 201);
      final list = await ok(s.call('GET', '/api/money/reports/insurers', token: billing)) as Map;
      expect([for (final g in list['insurers'] as List) [g['name'], g['invoices'], g['share'], g['paid'], g['owed']]], [
        ['Gulf Care', 1, 800000, 300000, 500000]
      ]);
      final st = await ok(s.call('GET', '/api/money/reports/insurers/${ins['id']}', token: billing)) as Map;
      expect([st['name'], st['balance'], ((st['invoices'] as List).single as Map)['policyNumber']], ['Gulf Care', 500000, 'POL-7']);
      expect((await s.call('GET', '/api/money/reports/insurers/999', token: billing)).statusCode, 404);
    });

    test('discounts, refunds and reversals by user', () async {
      await s.addPatient('J1');
      final inv = await invoice('J1', [
        {'description': 'x', 'qty': 1, 'unitPrice': 100000}
      ], discount: 5000);
      final paid = await ok(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': 95000, 'method': 'cash'}), 201) as Map;
      await ok(s.call('POST', '/api/billing/payments/${(paid['payments'] as List).single['id']}/reverse',
          token: s.admin, body: {'reason': 'Wrong method'}));
      // 1.24.2: a refund only goes to a patient who owes nothing.
      await s.addPatient('J2');
      await ok(s.call('POST', '/api/money/patients/J2/deposits', token: billing, body: {'amount': 7000}), 201);
      await ok(s.approved(s.call('POST', '/api/money/patients/J2/refunds',
          token: billing, body: {'amount': 7000, 'reason': 'Unused'})), 201);
      final adj = await ok(s.call('GET', '/api/money/reports/adjustments', token: billing)) as Map;
      expect([for (final r in adj['rows'] as List) [r['kind'], r['user'], r['amount'], r['reason']]], [
        ['discount', 'cashier', 5000, 'family'],
        ['refund', 'cashier', 7000, 'Unused'],
        ['reversal', 'admin', 95000, 'Wrong method'],
      ]);
      expect(adj['byUser'], [
        {'user': 'admin', 'discount': 0, 'refund': 0, 'reversal': 95000, 'count': 1},
        {'user': 'cashier', 'discount': 5000, 'refund': 7000, 'reversal': 0, 'count': 2},
      ]);
    });

    test('Billing dashboard: today, open shifts, money owed, approvals', () async {
      await s.addPatient('B1');
      final inv = await invoice('B1', [
        {'description': 'x', 'qty': 1, 'unitPrice': 100000}
      ]);
      await ok(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': 40000, 'method': 'cash'}), 201);
      await invoice('B1', [
        {'description': 'y', 'qty': 1, 'unitPrice': 100000}
      ], discount: 50000); // over Billing's limit: waits
      await ok(s.call('POST', '/api/money/patients/B1/deposits', token: billing, body: {'amount': 20000}), 201);
      final d = await ok(s.call('GET', '/api/money/dashboard', token: billing)) as Map;
      expect([d['todayInIqd'], d['todayOutIqd'], d['owedByPatients'], d['depositsHeld'], d['awaitingApprovals']],
          [60000, 0, 60000 + 50000, 20000, 1]);
      expect([for (final o in d['openShifts'] as List) [o['username'], o['expectedIqd']]], [
        ['cashier', 60000]
      ]);
      for (final role in ['Reception', 'Nurse', 'Lab', 'Writer']) {
        final t = await s.makeUser('r$role', role);
        expect((await s.call('GET', '/api/money/dashboard', token: t)).statusCode, 403, reason: role);
        expect((await s.call('GET', '/api/money/reports/aging', token: t)).statusCode, 403, reason: role);
      }
    });
  });
}
