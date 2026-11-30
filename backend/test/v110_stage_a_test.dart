import 'package:test/test.dart';

import 'helpers.dart';

/// 1.10.0, stage A: the Floor board's surgery filter, the patient's
/// doctor on money screens, price categories and outside patients.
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

  test('each patient carries their surgery state: none, waiting (booked) or done', () async {
    for (final pid in ['N1', 'W1', 'W2', 'D1']) {
      await s.addPatient(pid);
    }
    final db = s.appDb.db;
    db.execute('UPDATE patients SET in_surgery = 0;');
    db.execute("INSERT INTO operating_rooms (name) VALUES ('OR 1');");
    Future<void> book(String pid, String status) async => db.execute('''
      INSERT INTO or_bookings (or_room_id, pid, surgeon, start_at, end_at, status, created_by)
      VALUES (1, ?, 'Dr A', datetime('now'), datetime('now', '+1 hour'), ?, 'admin');
    ''', [pid, status]);
    await book('W1', 'scheduled');
    await book('D1', 'done');
    db.execute("UPDATE patients SET in_surgery = 1 WHERE pid = 'W2';");
    final list = await ok(s.call('GET', '/api/patients', token: s.admin)) as List;
    final state = {for (final p in list) p['pid']: p['surgeryStatus']};
    expect(state, {'N1': 'none', 'W1': 'waiting', 'W2': 'waiting', 'D1': 'done'});

    // Booking through the API moves the patient in the 10-second sync.
    final before = await ok(s.call('GET', '/api/patients/sync', token: s.admin)) as Map;
    await ok(s.call('POST', '/api/or/bookings', token: s.admin, body: {
      'roomId': 1, 'pid': 'N1', 'surgeon': 'Dr B',
      'startAt': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(),
      'endAt': DateTime.now().add(const Duration(days: 1, hours: 1)).toUtc().toIso8601String(),
    }), 201);
    final after = await ok(s.call('GET', '/api/patients/sync?since=${before['cursor']}', token: s.admin)) as Map;
    expect([for (final p in after['patients'] as List) [p['pid'], p['surgeryStatus']]], [
      ['N1', 'waiting']
    ]);
  });

  test('invoices, the stay account and the statement show the patient\'s doctor, room and admission', () async {
    await s.addPatient('P1', extra: {'doctorName': 'Dr Karim', 'phone': '07701234567'});
    s.appDb.db.execute("UPDATE patients SET room_number = '12', floor = '3' WHERE pid = 'P1';");
    final inv = await ok(s.call('POST', '/api/billing/invoices', token: billing, body: {
      'pid': 'P1',
      'items': [{'description': 'Visit', 'qty': 1, 'unitPrice': 1000}],
    }), 201) as Map;
    expect([inv['patientDoctor'], inv['patientRoom'], inv['patientFloor'], inv['patientPhone'], inv['isOutside']],
        ['Dr Karim', '12', '3', '07701234567', false]);
    expect(inv['admittedAt'], isNotNull);
    expect((await ok(s.call('GET', '/api/money/patients/P1/account', token: billing)) as Map)['doctorName'], 'Dr Karim');
    expect((await ok(s.call('GET', '/api/money/patients/P1/clearance', token: billing)) as Map)['doctorName'], 'Dr Karim');
    expect((await ok(s.call('GET', '/api/billing/statement?pid=P1', token: billing)) as Map)['doctorName'], 'Dr Karim');
  });

  test('prices have a category', () async {
    final p = await ok(s.call('POST', '/api/billing/services',
        token: s.admin, body: {'name': 'CBC', 'price': 15000, 'category': 'Lab'}), 201) as Map;
    expect(p['category'], 'Lab');
    final e = await ok(s.call('PUT', '/api/billing/services/${p['id']}', token: s.admin, body: {'category': ''})) as Map;
    expect(e['category'], isNull);
  });

  group('outside patients (مراجع خارجي)', () {
    test('an invoice with just a name; never in the patient lists; found by name or phone', () async {
      await s.addPatient('P1');
      expect((await s.json(await s.call('POST', '/api/billing/invoices', token: billing, body: {
        'outside': {'name': '  '},
        'items': [{'description': 'x', 'qty': 1, 'unitPrice': 1}],
      })) as Map)['code'], 'patient_name_required');
      expect((await s.call('POST', '/api/billing/invoices', token: billing, body: {
        'outside': {'name': 'A', 'sex': 'X'},
        'items': [{'description': 'x', 'qty': 1, 'unitPrice': 1}],
      })).statusCode, 400);
      final inv = await ok(s.call('POST', '/api/billing/invoices', token: billing, body: {
        'outside': {'name': 'Huda Visitor', 'phone': '07809990000', 'age': '33', 'sex': 'F', 'note': 'X-ray only'},
        'items': [{'description': 'X-ray', 'qty': 1, 'unitPrice': 30000}],
      }), 201) as Map;
      expect([inv['isOutside'], inv['patientName'], inv['patientPhone'], inv['outsideAge'], inv['outsideSex'], inv['outsideNote']],
          [true, 'Huda Visitor', '07809990000', '33', 'F', 'X-ray only']);
      expect(inv['pid'], startsWith('OUT-INV-'));

      // Not a patient anywhere.
      final everyone = await ok(s.call('GET', '/api/patients', token: s.admin)) as List;
      expect([for (final p in everyone) p['pid']], ['P1']);
      final sync = await ok(s.call('GET', '/api/patients/sync', token: s.admin)) as Map;
      expect((sync['patients'] as List).length, 1);
      final search = await ok(s.call('GET', '/api/patients/search?q=Huda', token: s.admin));
      expect(search, isEmpty);
      expect(s.count('SELECT COUNT(*) FROM patients;'), 1);
      expect((await s.call('GET', '/api/money/patients/${inv['pid']}/account', token: billing)).statusCode, 404);

      // The invoice list finds it, and filters by kind.
      for (final q in ['Huda', '0780999']) {
        final found = await ok(s.call('GET', '/api/billing/invoices?q=$q', token: billing)) as List;
        expect([for (final i in found) i['id']], [inv['id']], reason: q);
      }
      final outsideOnly = await ok(s.call('GET', '/api/billing/invoices?kind=outside', token: billing)) as List;
      expect([for (final i in outsideOnly) i['id']], [inv['id']]);
      final patientsOnly = await ok(s.call('GET', '/api/billing/invoices?kind=patients', token: billing)) as List;
      expect(patientsOnly, isEmpty);
    });

    test('payments in IQD and USD, shifts and receipts work as normal; it is never a stay invoice', () async {
      await ok(s.call('PUT', '/api/money/settings', token: s.admin, body: {'usdRate': 1300}));
      final inv = await ok(s.call('POST', '/api/billing/invoices', token: billing, body: {
        'outside': {'name': 'Omar'},
        'items': [{'description': 'Consultation', 'qty': 1, 'unitPrice': 39000}],
        'discount': 1000,
        'discountReason': 'Regular visitor',
      }), 201) as Map;
      expect([inv['isOpen'], inv['total']], [false, 38000]);
      await ok(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': 12000, 'method': 'cash'}), 201);
      final paid = await ok(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
          token: billing, body: {'amount': 20, 'currency': 'USD', 'method': 'cash'}), 201) as Map;
      expect([paid['status'], paid['paid']], ['paid', 38000]);
      final shift = (await ok(s.call('GET', '/api/money/shifts/current', token: billing)) as Map)['shift'] as Map;
      expect([shift['expectedIqd'], shift['expectedUsdCents']], [12000, 2000]);
      expect(s.count('SELECT COUNT(*) FROM invoices WHERE is_open = 1;'), 0);
    });
  });
}
