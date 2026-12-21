import 'package:test/test.dart';

import 'helpers.dart';

/// 1.33.0: the management dashboard's numbers match what was done.
void main() {
  late TestServer s;
  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  test('this month: admissions, discharges and stay, invoiced and collected, lab, and the hospital now', () async {
    s.appDb.db.execute("INSERT INTO rooms (room_number, floor) VALUES ('101', 1), ('102', 1), ('103', 1), ('104', 1);");
    await s.addPatient('M1', extra: {'roomNumber': '101'});
    await s.addPatient('M2');
    await s.addPatient('M3');
    // M3 went home after 3 days.
    s.appDb.db.execute("UPDATE patients SET discharged = 1, time_in = datetime('now', 'localtime', '-3 days'), "
        "time_out = strftime('%Y-%m-%dT%H:%M:%S', 'now', 'localtime') WHERE pid = 'M3';");
    final inv = await s.json(await s.call('POST', '/api/billing/invoices', token: s.admin,
        body: {'pid': 'M1', 'items': [{'description': 'Ward', 'unitPrice': 50000}]})) as Map;
    expect((await s.call('POST', '/api/billing/invoices/${inv['id']}/payments', token: s.admin, body: {'amount': 20000, 'method': 'cash'})).statusCode, anyOf(200, 201));
    expect((await s.call('POST', '/api/money/patients/M2/deposits', token: s.admin, body: {'amount': 10000, 'method': 'cash'})).statusCode, 201);
    expect((await s.call('POST', '/api/money/patients/M2/refunds', token: s.admin, body: {'amount': 4000, 'method': 'cash', 'reason': 'test'})).statusCode, anyOf(200, 201));
    final lab = await s.makeUser('lab1', 'Lab');
    final lp = await s.json(await s.call('POST', '/api/lis/patients', token: lab, body: {'nameEn': 'Walk-in', 'phone': '0770', 'gender': 'Male'})) as Map;
    final t = await s.json(await s.call('POST', '/api/lab/tests', token: s.admin, body: {'name': 'Glucose', 'code': 'glu'})) as Map;
    expect((await s.call('POST', '/api/lis/samples', token: lab, body: {'labPatientId': lp['id'], 'tests': [t['id']]})).statusCode, 201);

    final r = await s.call('GET', '/api/reports/management?months=6', token: s.admin);
    expect(r.statusCode, 200);
    final d = await s.json(r) as Map;
    final months = d['months'] as List;
    expect(months, hasLength(6));
    final m = months.last as Map;
    final now = DateTime.now();
    expect(m['month'], '${now.year}-${now.month.toString().padLeft(2, '0')}');
    expect([m['admissions'], m['discharges']], [3, 1]);
    expect(m['avgStayDays'], closeTo(3, 0.1));
    expect(m['invoiced'], 50000);
    expect(m['collected'], 20000 + 10000 - 4000);
    expect(m['lab'], 1);
    expect((months.first as Map)['admissions'], 0);
    expect(d['now'], containsPair('inHospital', 2));
    expect(d['now'], containsPair('rooms', 4));
    expect(d['now'], containsPair('roomsUsed', 1));
    expect(d['now'], containsPair('beds', 4));
    expect(d['now'], containsPair('bedsUsed', 1));
    expect(d['now'], containsPair('occupancyPct', 25));
    expect(d['now'], containsPair('outstanding', 30000));
  });

  test('only Admin and the Accountant see it', () async {
    final acc = await s.makeUser('acc', 'Accountant');
    final nurse = await s.makeUser('nn', 'Nurse');
    expect((await s.call('GET', '/api/reports/management', token: acc)).statusCode, 200);
    expect((await s.call('GET', '/api/reports/management', token: nurse)).statusCode, 403);
    expect((await s.call('GET', '/api/reports/management')).statusCode, 401);
  });
}
