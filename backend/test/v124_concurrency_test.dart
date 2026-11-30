import 'package:test/test.dart';

import 'helpers.dart';

/// 1.24.1: several PCs and phones saving at the same moment.
void main() {
  late TestServer s;
  late String cash1, cash2;

  setUp(() async {
    s = await TestServer.start();
    cash1 = await s.makeUser('cash1', 'Billing');
    cash2 = await s.makeUser('cash2', 'Billing');
  });
  tearDown(() => s.close());

  Future<int> invoice(String pid) async {
    await s.addPatient(pid);
    final r = await s.call('POST', '/api/billing/invoices', token: cash1, body: {
      'pid': pid,
      'items': [
        {'description': 'Consultation', 'qty': 1, 'unitPrice': 50000}
      ],
    });
    expect(r.statusCode, 201);
    return (await s.json(r))['id'] as int;
  }

  test('two cashiers taking the same balance at once: one is paid, the other told the balance', () async {
    for (var i = 0; i < 5; i++) {
      final id = await invoice('P$i');
      final rs = await Future.wait([
        for (final t in [cash1, cash2])
          s.call('POST', '/api/billing/invoices/$id/payments', token: t, body: {'amount': 50000, 'method': 'cash'}),
      ]);
      expect(rs.map((r) => r.statusCode).toList()..sort(), [201, 400]);
      final inv = await s.json(await s.call('GET', '/api/billing/invoices/$id', token: s.admin));
      expect([inv['paid'], inv['total']], [50000, 50000]);
    }
  });

  test('a cashier reversing one payment from two PCs reverses it once', () async {
    final id = await invoice('R1');
    final paid = await s.json(await s.call('POST', '/api/billing/invoices/$id/payments',
        token: cash1, body: {'amount': 50000, 'method': 'cash'}));
    final pay = (paid['payments'] as List).single['id'];
    final rs = await Future.wait([
      for (var i = 0; i < 2; i++)
        s.call('POST', '/api/billing/payments/$pay/reverse', token: s.admin, body: {'reason': 'wrong patient'}),
    ]);
    expect(rs.where((r) => r.statusCode < 300).length, 1);
    final inv = await s.json(await s.call('GET', '/api/billing/invoices/$id', token: s.admin));
    expect(inv['paid'], 0);
  });

  test('saves keep working while a change waits for the approval check', () async {
    final rs = await Future.wait([
      for (var i = 0; i < 10; i++) ...[
        s.call('POST', '/api/billing/services', token: cash1, body: {'name': 'Svc $i', 'price': 1000 + i}),
        s.call('POST', '/api/patients', token: s.admin, body: {'pid': 'G$i', 'pName': 'Patient $i'}),
      ],
    ]);
    expect(rs.map((r) => r.statusCode).toSet(), {202, 201});
    expect(s.count("SELECT COUNT(*) FROM patients WHERE pid LIKE 'G%';"), 10);
    expect(s.count('SELECT COUNT(*) FROM change_requests;'), 10);
    expect(s.count("SELECT COUNT(*) FROM billing_services WHERE name LIKE 'Svc %';"), 0);
  });
}
