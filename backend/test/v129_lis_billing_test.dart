import 'dart:convert';

import 'package:test/test.dart';

import 'helpers.dart';

/// 1.29.0: the lab's prices come from the price list, and a sample gets its
/// invoice at once (patient-linked, or an outside patient's); ward orders
/// are never billed twice.
void main() {
  late TestServer s;
  late String tech;
  setUp(() async {
    s = await TestServer.start();
    tech = await s.makeUser('tech1', 'Lab');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, [Object? body, String? token]) async {
    final r = await s.call(m, path, token: token ?? tech, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  Future<int> labTest(String code, String name) async {
    final (c, t) = await call('POST', '/api/lab/tests', {'name': name, 'code': code, 'unit': 'mg/dL', 'refLow': 1, 'refHigh': 2, 'dept': 'Chemistry'}, s.admin);
    expect(c, 201, reason: '$t');
    return t['id'] as int;
  }

  Future<void> price(String name, int amount, int testId) async {
    final (c, p) = await call('POST', '/api/billing/services', {'name': name, 'price': amount, 'labTestId': testId}, s.admin);
    expect(c, 201, reason: '$p');
  }

  test('an outside patient\'s sample is priced and invoiced at once; Billing sees it', () async {
    final glu = await labTest('fbs', 'Glucose');
    final urea = await labTest('urea', 'Urea');
    final free = await labTest('x', 'Not priced');
    await price('Glucose test', 5000, glu);
    await price('Urea test', 6000, urea);
    expect((await call('GET', '/api/lis/prices')).$2, {'$glu': 5000, '$urea': 6000});
    final p = (await call('POST', '/api/lis/patients', {'nameEn': 'Walk-in', 'phone': '0770', 'gender': 'Female'})).$2 as Map;
    final (c, smp) = await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [glu, urea, free]});
    expect(c, 201, reason: '$smp');
    expect(smp['fee'], 11000);
    expect(smp['invoiceNumber'], startsWith('INV-'));
    expect(smp['invoiceTotal'], 11000);
    expect(smp['paid'], false);
    final inv = (await call('GET', '/api/billing/invoices/${smp['invoiceId']}', null, s.admin)).$2;
    expect(inv['isOutside'], true);
    expect(inv['patientName'], 'Walk-in');
    expect(inv['outsideSex'], 'F');
    expect([for (final i in inv['items']) i['description']], ['Glucose test', 'Urea test']);
    // Once invoiced, Billing takes the payment; the lab cannot mark it paid, nor invoice twice.
    expect((await call('PUT', '/api/lis/samples/${smp['id']}/billing', {'paid': true})).$2['code'], 'lis_invoiced');
    expect((await call('POST', '/api/lis/samples/${smp['id']}/invoice')).$2['code'], 'lis_cannot_invoice');
    final (pc, pay) = await call('POST', '/api/billing/invoices/${smp['invoiceId']}/payments', {'amount': 11000, 'method': 'cash'}, s.admin);
    expect(pc, anyOf(200, 201), reason: '$pay');
    expect((await call('GET', '/api/lis/samples/${smp['id']}')).$2['paid'], true);
  });

  test('a linked hospital patient gets a patient invoice; ward orders and auto-invoice off are not invoiced', () async {
    final glu = await labTest('fbs', 'Glucose');
    await price('Glucose test', 5000, glu);
    await s.addPatient('P-9');
    final p = (await call('POST', '/api/lis/patients', {'nameEn': 'Linked', 'pid': 'P-9'})).$2 as Map;
    final smp = (await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [glu]})).$2 as Map;
    final inv = (await call('GET', '/api/billing/invoices/${smp['invoiceId']}', null, s.admin)).$2;
    expect(inv['pid'], 'P-9');

    final ward = (await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [glu], 'orderIds': [12345]})).$2 as Map;
    expect(ward['invoiceId'], isNull);
    expect(ward['fee'], isNull);
    expect((await call('POST', '/api/lis/samples/${ward['id']}/invoice')).$2['code'], 'lis_cannot_invoice');

    expect((await call('PUT', '/api/lis/settings', {'autoInvoice': false}, s.admin)).$2['autoInvoice'], false);
    final later = (await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [glu]})).$2 as Map;
    expect(later['invoiceId'], isNull);
    expect(later['fee'], 5000);
    final (c, done) = await call('POST', '/api/lis/samples/${later['id']}/invoice');
    expect(c, 200, reason: '$done');
    expect(done['invoiceTotal'], 5000);
  });
  test('1.29.1: samples by a period of days', () async {
    final glu = await labTest('fbs', 'Glucose');
    final p = (await call('POST', '/api/lis/patients', {'nameEn': 'Period'})).$2 as Map;
    await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [glu]});
    final now = DateTime.now();
    String d(DateTime t) => '${t.year}-${'${t.month}'.padLeft(2, '0')}-${'${t.day}'.padLeft(2, '0')}';
    expect((await call('GET', '/api/lis/samples?from=${d(now)}&to=${d(now)}')).$2.length, 1);
    expect((await call('GET', '/api/lis/samples?to=2000-01-01')).$2, isEmpty);
    expect((await call('GET', '/api/lis/samples?from=bad')).$1, 400);
    final brief = (await call('GET', '/api/lis/samples?from=${d(now)}&brief=1')).$2 as List;
    expect(brief.single.containsKey('results'), false);
    expect(brief.single['tests'], [glu]);
  });
}
