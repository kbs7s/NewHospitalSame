import 'package:test/test.dart';

import 'helpers.dart';

/// 1.24.3: three rules changed at the user's request after the
/// pre-handover test.
void main() {
  late TestServer s;
  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  test('a cashier asks to reverse a payment; Admin approves; it is reversed once', () async {
    final cashier = await s.makeUser('cash1', 'Billing');
    await s.addPatient('P1');
    final inv = await s.json(await s.call('POST', '/api/billing/invoices', token: cashier, body: {
      'pid': 'P1',
      'items': [
        {'description': 'Consultation', 'qty': 1, 'unitPrice': 25000}
      ],
    }));
    final paid = await s.json(await s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
        token: cashier, body: {'amount': 25000, 'method': 'cash'}));
    final pay = (paid['payments'] as List).single['id'];
    final asked = await s.call('POST', '/api/billing/payments/$pay/reverse', token: cashier, body: {'reason': 'wrong patient'});
    expect(asked.statusCode, 202);
    expect((await s.json(await s.call('GET', '/api/billing/invoices/${inv['id']}', token: s.admin)))['paid'], 25000);
    // A second request for the same payment waits behind the first.
    expect((await s.call('POST', '/api/billing/payments/$pay/reverse', token: cashier, body: {'reason': 'again'})).statusCode, 409);
    final id = (await s.json(asked))['change']['id'];
    expect((await s.call('POST', '/api/changes/$id/decide', token: s.admin, body: {'decision': 'approve'})).statusCode, 200);
    final after = await s.json(await s.call('GET', '/api/billing/invoices/${inv['id']}', token: s.admin));
    expect([after['paid'], (after['payments'] as List).length], [0, 2]);
    // Other roles still may not.
    final nurse = await s.makeUser('nurse1', 'Nurse');
    expect((await s.call('POST', '/api/billing/payments/$pay/reverse', token: nurse, body: {'reason': 'x'})).statusCode, 403);
  });

  test('a specialist doctor takes the round and orders lab tests', () async {
    final doc = await s.makeUser('dr1', 'Doctor');
    await s.addPatient('P2');
    expect((await s.call('POST', '/api/rounds', token: doc, body: {'pid': 'P2', 'note': 'stable'})).statusCode, 201);
    final test = await s.json(await s.call('POST', '/api/lab/tests', token: s.admin, body: {'name': 'Hb', 'unit': 'g/dL'}));
    expect((await s.call('POST', '/api/lab/orders', token: doc, body: {'pid': 'P2', 'testIds': [test['id']]})).statusCode, 201);
  });

  test('discharge clears the room; the room stays in the history and frees the bed', () async {
    await s.call('POST', '/api/rooms', token: s.admin, body: {'roomNumber': '101', 'floor': '1', 'bedCount': 1});
    await s.makeUser('nurse3', 'Nurse');
    await s.addPatient('P3');
    expect((await s.call('POST', '/api/patients/P3/assign-floor', token: s.admin, body: {'roomNumber': '101', 'floor': '1'}))
        .statusCode, 200);
    expect((await s.call('POST', '/api/patients/P3/discharge', token: s.admin, body: {})).statusCode, 200);
    final p = await s.json(await s.call('GET', '/api/patients/P3', token: s.admin));
    expect([p['roomNumber'], p['floor'], p['discharged']], [null, null, true]);
    final moves = await s.json(await s.call('GET', '/api/patients/P3/movements', token: s.admin)) as List;
    final out = moves.firstWhere((m) => m['action'] == 'Discharged');
    expect(out['details'], 'Room 101 · Floor 1');
    expect(s.count("SELECT COUNT(*) FROM notifications WHERE type = 'bed_to_clean';"), greaterThan(0));
  });
}
