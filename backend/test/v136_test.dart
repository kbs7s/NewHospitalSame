import 'package:test/test.dart';

import 'helpers.dart';

/// 1.36.0: the changes asked for after the 500-patient journey test.
void main() {
  late TestServer s;
  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  test('a medical admission waits for a room instead of showing "In surgery"', () async {
    final med = await s.call('POST', '/api/patients/register',
        token: s.admin, body: {'patient': {'pid': 'MED1', 'pName': 'Medical', 'inSurgery': false}});
    expect(med.statusCode, 201);
    // Left out: the Surgery board, as before.
    final surg = await s.call('POST', '/api/patients/register',
        token: s.admin, body: {'patient': {'pid': 'SUR1', 'pName': 'Surgical'}});
    expect(surg.statusCode, 201);

    final rows = {
      for (final r in s.appDb.db.select("SELECT pid, in_surgery FROM patients WHERE pid IN ('MED1', 'SUR1');"))
        r['pid']: r['in_surgery']
    };
    expect(rows, {'MED1': 0, 'SUR1': 1});
    final d = await s.json(await s.call('GET', '/api/dashboard/summary', token: s.admin)) as Map;
    expect(d['inSurgeryCount'], 1);
    expect(d['totalActive'], 2);
  });

  test('management: occupancy is counted by beds, extra patients as over the beds', () async {
    s.appDb.db.execute("INSERT INTO rooms (room_number, floor, bed_count) VALUES ('201', '2', 2), ('202', '2', 2);");
    for (final pid in ['B1', 'B2', 'B3']) {
      await s.addPatient(pid, extra: {'roomNumber': '201', 'floor': '2'});
    }
    final m = await s.json(await s.call('GET', '/api/reports/management?months=1', token: s.admin)) as Map;
    final now = m['now'] as Map;
    expect([now['beds'], now['bedsUsed'], now['overBeds'], now['occupancyPct']], [4, 2, 1, 50]);
    expect([now['rooms'], now['roomsUsed']], [2, 1]);
  });
}
