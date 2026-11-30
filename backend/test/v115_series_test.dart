import 'dart:convert';

import 'package:test/test.dart';

import 'helpers.dart';

/// 1.15.0: the 14 days behind the cards' numbers (counts only).
void main() {
  test('home, role cards and department homes carry 14-day series for the "today" numbers', () async {
    final s = await TestServer.start();
    addTearDown(s.close);
    final rec = await s.makeUser('desk', 'Reception');
    await s.addPatient('P1');
    await s.addPatient('P2');
    final home = await s.json(await s.call('GET', '/api/home-stats', token: rec)) as Map;
    final reg = (home['series'] as Map)['registrationsToday'] as List;
    expect(reg.length, 14);
    expect(reg.last, 2);
    expect((home['series'] as Map).containsKey('inHospital'), isFalse);
    final cards = await s.json(await s.call('GET', '/api/admin/roles', token: s.admin)) as List;
    final r = cards.firstWhere((c) => c['role'] == 'Reception') as Map;
    expect(((r['series'] as Map)['registrationsToday'] as List).last, 2);
    final dept = await s.json(await s.call('GET', '/api/dept/patients', token: rec)) as Map;
    expect(((dept['series'] as Map)['registrationsToday'] as List).last, 2);
    expect(jsonEncode(dept), isNot(contains('P1')));
  });
}
