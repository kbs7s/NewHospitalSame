import 'dart:convert';

import 'package:test/test.dart';

import 'helpers.dart';

/// 1.12.0, stage B: the Admin dashboard by role — cards, users (disable,
/// sign out now), access switches enforced by the server, and a
/// read-only "view as this role".
void main() {
  late TestServer s;
  late Map<String, String> t;
  const roles = ['Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'RoomManager', 'Radiology', 'Accountant'];
  setUp(() async {
    s = await TestServer.start();
    t = {'Admin': s.admin};
    for (final r in roles) {
      t[r] = await s.makeUser('u${r.toLowerCase()}', r);
    }
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String? token, String m, String path, [Object? body]) async {
    final r = await s.call(m, path, token: token, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  Future<int> userId(String name) async =>
      ((await call(s.admin, 'GET', '/api/users')).$2 as List).firstWhere((u) => u['username'] == name)['id'] as int;

  test('one card per role: users, online now, today\'s numbers, alerts', () async {
    await s.addPatient('P1');
    final (c, cards) = await call(s.admin, 'GET', '/api/admin/roles');
    expect(c, 200);
    expect([for (final x in cards as List) x['role']],
        // 1.16.0: the resident doctor and the patients screen.
        ['Reception', 'Doctor', 'ResidentDoctor', 'Nurse', 'Lab', 'Radiology', 'Billing', 'Writer', 'RoomManager',
          'Accountant', 'Insurance', 'Theatre', 'Pharmacist', 'Display', 'Admin']);
    final reception = cards.firstWhere((x) => x['role'] == 'Reception') as Map;
    expect([reception['users'], reception['online']], [1, 1]);
    expect(reception['metrics'], containsPair('registrationsToday', 1));
    final lab = cards.firstWhere((x) => x['role'] == 'Lab') as Map;
    expect((lab['metrics'] as Map).keys, containsAll(['pendingOrders', 'resultsToday']));
    final acc = cards.firstWhere((x) => x['role'] == 'Accountant') as Map;
    expect(acc['metrics'], containsPair('sheetsToday', 0));
    final (_, detail) = await call(s.admin, 'GET', '/api/admin/roles/Nurse');
    final u = ((detail as Map)['userList'] as List).single as Map;
    expect([u['username'], u['online'], u['disabled']], ['unurse', true, false]);
    expect([for (final a in detail['access'] as List) a['feature']], containsAll(['tasks', 'lab', 'imaging']));
    expect([for (final n in detail['notifications'] as List) n['type']], contains('medication_due'));
  });

  test('every Admin dashboard route is Admin only (role × route)', () async {
    final id = await userId('unurse');
    for (final role in roles) {
      for (final (m, path, body) in [
        ('GET', '/api/admin/roles', null),
        ('GET', '/api/admin/roles/Nurse', null),
        ('PUT', '/api/admin/roles/Nurse/access', {'lab': false}),
        ('POST', '/api/admin/roles/Nurse/access/reset', null),
        ('POST', '/api/admin/users/$id/disable', {'disabled': true}),
        ('POST', '/api/admin/users/$id/signout', null),
        ('POST', '/api/admin/preview', {'role': 'Nurse'}),
      ]) {
        expect((await call(t[role], m, path, body)).$1, 403, reason: '$role $m $path');
      }
      // Everyone reads their own switches.
      expect((await call(t[role], 'GET', '/api/access')).$1, 200, reason: role);
    }
    expect((await call(null, 'GET', '/api/admin/roles')).$1, 401);
  });

  test('a switch turned off: that role gets 403 there, others do not; reset puts it back; logged', () async {
    expect((await call(t['Nurse'], 'GET', '/api/lab/orders')).$1, 200);
    final (c, acc) = await call(s.admin, 'PUT', '/api/admin/roles/Nurse/access', {'lab': false, 'patient_list': false});
    expect([c, (acc as Map)['lab'], acc['tasks']], [200, false, true]);
    final (c2, b2) = await call(t['Nurse'], 'GET', '/api/lab/orders');
    expect([c2, (b2 as Map)['code'], (b2['params'] as Map)['feature']], [403, 'feature_off', 'lab']);
    expect((await call(t['Nurse'], 'GET', '/api/patients/search?query=x')).$1, 403);
    // The rest of the Nurse's work, other roles, and Admin are untouched.
    expect((await call(t['Nurse'], 'GET', '/api/tasks')).$1, 200);
    expect((await call(t['Doctor'], 'GET', '/api/lab/orders')).$1, 200);
    expect((await call(s.admin, 'GET', '/api/lab/orders')).$1, 200);
    expect(((await call(t['Nurse'], 'GET', '/api/access')).$2 as Map)['features'], containsPair('lab', false));
    // Write-only switch: rooms can still be read without "manage rooms".
    await call(s.admin, 'PUT', '/api/admin/roles/RoomManager/access', {'manage_rooms': false});
    expect((await call(t['RoomManager'], 'GET', '/api/rooms')).$1, 200);
    expect((await call(t['RoomManager'], 'POST', '/api/rooms', {'roomNumber': '9', 'floor': '1'})).$1, 403);
    // Admin can't be restricted; unknown switches are refused.
    expect((await call(s.admin, 'PUT', '/api/admin/roles/Admin/access', {'lab': false})).$2['code'], 'admin_not_restricted');
    expect((await call(s.admin, 'PUT', '/api/admin/roles/Nurse/access', {'letters': false})).$1, 400);
    final (_, d) = await call(s.admin, 'GET', '/api/admin/roles/Nurse');
    expect((d as Map)['restricted'], 2);
    expect([for (final l in d['accessLog'] as List) '${l['feature']}:${l['enabled']}'], containsAll(['lab:false', 'patient_list:false']));
    await call(s.admin, 'POST', '/api/admin/roles/Nurse/access/reset');
    expect((await call(t['Nurse'], 'GET', '/api/lab/orders')).$1, 200);
    expect((await call(s.admin, 'GET', '/api/admin/roles/Nurse')).$2['restricted'], 0);
  });

  test('disable an account and sign it out now', () async {
    final id = await userId('ulab');
    final (c, _) = await call(s.admin, 'POST', '/api/admin/users/$id/signout');
    expect(c, 200);
    expect((await call(t['Lab'], 'GET', '/api/me')).$1, 401);
    final again = await s.login('ulab', 'pw12');
    expect((await call(again, 'GET', '/api/me')).$1, 200);
    expect((await call(s.admin, 'POST', '/api/admin/users/$id/disable', {'disabled': true})).$1, 200);
    expect((await call(again, 'GET', '/api/me')).$1, 401);
    final r = await s.call('POST', '/api/login', body: {'username': 'ulab', 'password': 'pw12'});
    expect([r.statusCode, jsonDecode(await r.readAsString())['code']], [403, 'account_disabled']);
    final card = ((await call(s.admin, 'GET', '/api/admin/roles')).$2 as List).firstWhere((x) => x['role'] == 'Lab') as Map;
    expect(card['disabled'], 1);
    await call(s.admin, 'POST', '/api/admin/users/$id/disable', {'disabled': false});
    expect((await s.call('POST', '/api/login', body: {'username': 'ulab', 'password': 'pw12'})).statusCode, 200);
    // Not yourself, not the last Admin.
    final me = await userId('admin');
    expect((await call(s.admin, 'POST', '/api/admin/users/$me/disable', {'disabled': true})).$2['code'], 'cannot_disable_self');
  });

  test('"view as this role" reads like that role and can change nothing', () async {
    final (c, p) = await call(s.admin, 'POST', '/api/admin/preview', {'role': 'Nurse'});
    expect(c, 200);
    final token = (p as Map)['token'] as String;
    final me = (await call(token, 'GET', '/api/me')).$2 as Map;
    expect([me['role'], me['preview']], ['Nurse', true]);
    expect((await call(token, 'GET', '/api/tasks')).$1, 200);
    expect((await call(token, 'GET', '/api/notifications')).$1, 200);
    // No writes at all, and none of Admin's own tools.
    final (cw, w) = await call(token, 'POST', '/api/patients', {'pid': 'X1', 'pName': 'x'});
    expect([cw, (w as Map)['code']], [403, 'preview_read_only']);
    expect((await call(token, 'PUT', '/api/admin/roles/Nurse/access', {'lab': false})).$1, 403);
    expect((await call(token, 'GET', '/api/admin/roles')).$1, 403);
    expect((await call(token, 'GET', '/api/users')).$1, 403);
    // The Nurse's switches apply to the preview too.
    await call(s.admin, 'PUT', '/api/admin/roles/Nurse/access', {'tasks': false});
    expect((await call(token, 'GET', '/api/tasks')).$1, 403);
    expect((await call(token, 'POST', '/api/logout')).$1, 200);
    expect((await call(token, 'GET', '/api/me')).$1, 401);
    // A preview session doesn't count as the Admin being online as a Nurse.
    final nurse = ((await call(s.admin, 'GET', '/api/admin/roles')).$2 as List).firstWhere((x) => x['role'] == 'Nurse') as Map;
    expect(nurse['online'], 1);
    expect((await call(s.admin, 'POST', '/api/admin/preview', {'role': 'Admin'})).$1, 400);
  });
}
