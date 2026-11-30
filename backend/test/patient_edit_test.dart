import 'package:test/test.dart';

import 'helpers.dart';

/// PUT /api/patients/:pid: partial updates, no hiding, and conflict
/// detection with updatedAt.
void main() {
  late TestServer s;

  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  Future<Map<String, dynamic>> get(String pid) async =>
      (await s.json(await s.call('GET', '/api/patients/$pid', token: s.admin))) as Map<String, dynamic>;

  test('patients carry updatedAt', () async {
    final p = await s.addPatient('P1');
    expect(p['updatedAt'], isA<String>());
  });

  test('only the fields in the body change', () async {
    await s.addPatient('P1', extra: {'phone': '0770', 'notes': 'allergic', 'surgType': 'Cataract'});
    final r = await s.call('PUT', '/api/patients/P1', token: s.admin, body: {'pName': 'Ali Hasan'});
    expect(r.statusCode, 200);
    final p = await get('P1');
    expect([p['pName'], p['phone'], p['notes'], p['surgType']], ['Ali Hasan', '0770', 'allergic', 'Cataract']);

    // A field sent as null is cleared; an empty body changes nothing.
    await s.call('PUT', '/api/patients/P1', token: s.admin, body: {'notes': null});
    expect((await get('P1'))['notes'], isNull);
    expect((await s.call('PUT', '/api/patients/P1', token: s.admin, body: {})).statusCode, 200);
    expect((await get('P1'))['pName'], 'Ali Hasan');
  });

  test('editing cannot hide a patient, or move them', () async {
    await s.addPatient('P1');
    await s.call('POST', '/api/patients/P1/assign-floor', token: s.admin, body: {'roomNumber': '12', 'floor': '3'});
    final r = await s.call('PUT', '/api/patients/P1',
        token: s.admin, body: {'hidden': true, 'roomNumber': '99', 'inSurgery': false, 'discharged': true});
    expect(r.statusCode, 200);
    final p = await get('P1');
    expect([p['hidden'], p['roomNumber'], p['inSurgery'], p['discharged']], [false, '12', true, false]);
    final moves = await s.json(await s.call('GET', '/api/patients/P1/movements', token: s.admin)) as List;
    expect(moves.map((m) => m['details']), contains('Room 12 · Floor 3'));
    final list = await s.json(await s.call('GET', '/api/patients', token: s.admin)) as List;
    expect(list.map((e) => e['pid']), contains('P1'));

    // Hiding still works on its own (Admin only).
    final rec = await s.makeUser('rec', 'Reception');
    expect((await s.call('DELETE', '/api/patients/P1', token: rec)).statusCode, 403);
    expect((await s.call('DELETE', '/api/patients/P1', token: s.admin)).statusCode, 200);
    expect((await get('P1'))['hidden'], true);
  });

  test('a stale updatedAt is refused with patient_changed, and nothing is saved', () async {
    final loaded = await s.addPatient('P1', extra: {'phone': '0770'});
    final rec = await s.makeUser('rec', 'Reception');

    // Someone else saves first.
    final first = await s.call('PUT', '/api/patients/P1',
        token: rec, body: {'phone': '0771', 'updatedAt': loaded['updatedAt']});
    expect(first.statusCode, 200);
    final afterFirst = await s.json(first);
    expect(afterFirst['updatedAt'], isNot(loaded['updatedAt']));

    // The second device still has the old version.
    final stale = await s.call('PUT', '/api/patients/P1',
        token: s.admin, body: {'phone': '0999', 'updatedAt': loaded['updatedAt']});
    expect(stale.statusCode, 409);
    final err = await s.json(stale);
    expect([err['code'], err['params']['pid']], ['patient_changed', 'P1']);
    expect((await get('P1'))['phone'], '0771');

    // With the fresh version it goes through.
    final fresh = await s.call('PUT', '/api/patients/P1',
        token: s.admin, body: {'phone': '0999', 'updatedAt': afterFirst['updatedAt']});
    expect(fresh.statusCode, 200);
    expect((await get('P1'))['phone'], '0999');
  });

  test('saves are stamped to the millisecond, so saves in the same second differ', () async {
    final loaded = await s.addPatient('P1');
    final edited = await s.json(await s.call('PUT', '/api/patients/P1', token: s.admin, body: {'phone': '1'}));
    expect(edited['updatedAt'], matches(RegExp(r'^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}$')));
    final stale = await s.call('PUT', '/api/patients/P1',
        token: s.admin, body: {'phone': '3', 'updatedAt': loaded['updatedAt']});
    expect(stale.statusCode, 409);
  });

  test('a room assignment by a nurse also counts as a change', () async {
    final loaded = await s.addPatient('P1');
    final nurse = await s.makeUser('nina', 'Nurse');
    await s.call('POST', '/api/patients/P1/assign-floor', token: nurse, body: {'roomNumber': '5', 'floor': '1'});
    final r = await s.call('PUT', '/api/patients/P1',
        token: s.admin, body: {'pName': 'X', 'updatedAt': loaded['updatedAt']});
    expect(r.statusCode, 409);
  });

  test('older apps that do not send updatedAt keep working', () async {
    await s.addPatient('P1');
    await s.call('PUT', '/api/patients/P1', token: s.admin, body: {'pName': 'A'});
    final r = await s.call('PUT', '/api/patients/P1', token: s.admin, body: {'pName': 'B', 'phone': '07'});
    expect(r.statusCode, 200);
    expect((await get('P1'))['pName'], 'B');
  });

  test('wrong-typed fields are a 400, roles and missing patients as before', () async {
    await s.addPatient('P1');
    expect((await s.json(await s.call('PUT', '/api/patients/P1', token: s.admin, body: {'pName': 5})))['code'],
        'invalid_body');
    final nurse = await s.makeUser('nina', 'Nurse');
    expect((await s.call('PUT', '/api/patients/P1', token: nurse, body: {'pName': 'x'})).statusCode, 403);
    expect((await s.call('PUT', '/api/patients/NOPE', token: s.admin, body: {'pName': 'x'})).statusCode, 404);
  });
}
