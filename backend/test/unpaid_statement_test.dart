import 'package:test/test.dart';

import 'helpers.dart';

/// The "unpaid" mark on patients, who sees the amount, and the printable
/// account statement.
void main() {
  late TestServer s;

  setUp(() async {
    s = await TestServer.start();
    await s.addPatient('P1');
    await s.addPatient('P2');
  });
  tearDown(() => s.close());

  Future<int> invoice(String pid, int price) async {
    final r = await s.call('POST', '/api/billing/invoices', token: s.admin, body: {
      'pid': pid,
      'items': [
        {'description': 'Room', 'qty': 1, 'unitPrice': price}
      ],
    });
    expect(r.statusCode, 201);
    return (await s.json(r))['id'] as int;
  }

  Future<void> pay(int id, int amount) async => expect(
      (await s.call('POST', '/api/billing/invoices/$id/payments',
              token: s.admin, body: {'amount': amount, 'method': 'cash'}))
          .statusCode,
      201);

  Future<Map> patient(String pid, String token) async =>
      (await s.json(await s.call('GET', '/api/patients/$pid', token: token))) as Map;

  test('patients with money owed are marked unpaid; paid or cancelled ones are not', () async {
    final a = await invoice('P1', 1000);
    expect((await patient('P1', s.admin))['unpaid'], true);
    expect((await patient('P2', s.admin))['unpaid'], false);

    await pay(a, 400);
    expect([(await patient('P1', s.admin))['unpaid'], (await patient('P1', s.admin))['balanceDue']], [true, 600]);
    await pay(a, 600);
    expect((await patient('P1', s.admin))['unpaid'], false);

    final b = await invoice('P2', 500);
    await s.call('POST', '/api/billing/invoices/$b/cancel', token: s.admin, body: {'reason': 'dup'});
    expect((await patient('P2', s.admin))['unpaid'], false);

    // The list carries it too.
    await invoice('P2', 300);
    final list = await s.json(await s.call('GET', '/api/patients', token: s.admin)) as List;
    final byPid = {for (final p in list) p['pid']: p};
    expect([byPid['P1']['unpaid'], byPid['P2']['unpaid'], byPid['P2']['balanceDue']], [false, true, 300]);
  });

  test('everyone sees the mark; only Admin, Billing and Reception see the amount', () async {
    await invoice('P1', 1000);
    for (final role in ['Nurse', 'Doctor', 'Lab', 'Member']) {
      final t = await s.makeUser('u$role', role);
      final p = await patient('P1', t);
      expect(p['unpaid'], true, reason: role);
      expect(p.containsKey('balanceDue'), false, reason: role);
    }
    for (final role in ['Billing', 'Reception']) {
      final t = await s.makeUser('u$role', role);
      expect((await patient('P1', t))['balanceDue'], 1000, reason: role);
    }
  });

  test('the statement lists open and paid invoices with totals, without cancelled ones or history', () async {
    final a = await invoice('P1', 1000);
    final b = await invoice('P1', 250);
    final c = await invoice('P1', 99);
    await pay(a, 400);
    await pay(b, 250);
    await s.call('POST', '/api/billing/invoices/$c/cancel', token: s.admin, body: {'reason': 'x'});

    final st = await s.json(await s.call('GET', '/api/billing/statement?pid=P1', token: s.admin));
    expect((st['invoices'] as List).map((i) => i['id']), [a, b]);
    expect([st['total'], st['paid'], st['balance'], st['patientBalance']], [1250, 650, 600, 600]);
    expect((st['invoices'] as List).first.containsKey('history'), false);
    expect((st['invoices'] as List).first['payments'], hasLength(1));
    expect(st['patientName'], 'Patient P1');
  });

  test('who may get a statement', () async {
    final rec = await s.makeUser('rec', 'Reception');
    final billing = await s.makeUser('cash', 'Billing');
    expect((await s.call('GET', '/api/billing/statement?pid=P1', token: rec)).statusCode, 200);
    expect((await s.call('GET', '/api/billing/statement?pid=P1', token: billing)).statusCode, 200);
    for (final role in ['Nurse', 'Doctor', 'Lab']) {
      final t = await s.makeUser('x$role', role);
      expect((await s.call('GET', '/api/billing/statement?pid=P1', token: t)).statusCode, 403, reason: role);
    }
    expect((await s.call('GET', '/api/billing/statement?pid=NOPE', token: rec)).statusCode, 404);
    // Reception still can't use the rest of billing.
    expect((await s.call('GET', '/api/billing/invoices', token: rec)).statusCode, 403);
  });
}
