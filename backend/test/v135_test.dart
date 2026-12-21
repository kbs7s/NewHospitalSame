import 'package:test/test.dart';

import 'helpers.dart';

/// 1.35.0: found by the 500-patient journey test.
void main() {
  late TestServer s;
  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  test('search: an exact file number comes first, before longer numbers that contain it', () async {
    for (var i = 1; i <= 120; i++) {
      await s.addPatient('J-$i');
    }
    final r = await s.json(await s.call('GET', '/api/patients/search?q=J-1&limit=5&offset=0', token: s.admin)) as List;
    expect(r.first['pid'], 'J-1');
    expect(r.length, 5); // still the other matches after it
  });

  test('management: the wards\' lab requests count with the lab\'s samples', () async {
    final doc = await s.makeUser('doc1', 'Doctor');
    await s.call('POST', '/api/lab/tests/catalog', token: s.admin, body: {});
    final tests = await s.json(await s.call('GET', '/api/lab/tests', token: s.admin)) as List;
    await s.addPatient('P1');
    await s.addPatient('P2');
    // Two tests ordered together = one request; another patient = another.
    expect((await s.call('POST', '/api/lab/orders', token: doc, body: {'pid': 'P1', 'testIds': [tests[0]['id'], tests[1]['id']]})).statusCode, 201);
    expect((await s.call('POST', '/api/lab/orders', token: doc, body: {'pid': 'P2', 'testIds': [tests[0]['id']]})).statusCode, 201);
    final m = await s.json(await s.call('GET', '/api/reports/management?months=1', token: s.admin)) as Map;
    expect((m['months'] as List).last['lab'], 2);
  });

  test('a save does not wait for "Back up now" to check and encrypt its copy', () async {
    await s.addPatient('B1');
    var backupDone = false;
    final backup = s.call('POST', '/api/backup/create', token: s.admin, body: {}).then((r) {
      backupDone = true;
      return r;
    });
    final saved = await s.call('PUT', '/api/patients/B1', token: s.admin, body: {'phone': '07701234567'});
    expect(saved.statusCode, 200);
    expect(backupDone, isFalse, reason: 'the save answered while the backup was still working');
    expect((await backup).statusCode, 200);
  });
}
