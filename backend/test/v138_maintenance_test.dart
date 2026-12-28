import 'dart:io';

import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// 1.38.0: the maintenance account.
void main() {
  late TestServer s;
  late String maint;
  late int maintId;
  setUp(() async {
    s = await TestServer.start();
    s.appDb.db.execute("UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'maintenance';",
        [Passwords.hash('m-pw')]);
    maintId = s.appDb.db.select("SELECT id FROM users WHERE username = 'maintenance';").first['id'] as int;
    maint = await s.login('maintenance', 'm-pw');
  });
  tearDown(() => s.close());

  test('a new database starts with only the maintenance account, which must change its password', () {
    final dir = Directory.systemTemp.createTempSync('pf_maint_');
    try {
      final db = AppDatabase.open(path: '${dir.path}/h.db');
      final rows = db.db.select('SELECT username, role, must_change_password, maintenance FROM users;');
      expect(rows.length, 1);
      expect(Map.of(rows.first), {'username': 'maintenance', 'role': 'Admin', 'must_change_password': 1, 'maintenance': 1});
      db.close();
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  test('the maintenance account creates the hospital Admin and sees everything', () async {
    final r = await s.call('POST', '/api/users', token: maint, body: {'username': 'director', 'password': 'pw12', 'role': 'Admin'});
    expect(r.statusCode, 201);
    final director = await s.login('director', 'pw12');
    // Sees patients and the Admin pages like any Admin.
    expect((await s.call('GET', '/api/patients', token: maint)).statusCode, 200);
    expect((await s.call('GET', '/api/security/status', token: maint)).statusCode, 200);
    // Sees itself in the user list; the login answer says it is maintenance.
    final mine = (await s.json(await s.call('GET', '/api/users', token: maint)) as List).map((u) => u['username']);
    expect(mine, containsAll(['maintenance', 'director']));
    final me = await s.json(await s.call('GET', '/api/me', token: maint)) as Map;
    expect(me['maintenance'], true);
    final dm = await s.json(await s.call('GET', '/api/me', token: director)) as Map;
    expect(dm.containsKey('maintenance'), false);
  });

  test('other Admins cannot see, change, disable, sign out or delete it', () async {
    final other = s.admin; // an ordinary Admin
    final list = (await s.json(await s.call('GET', '/api/users', token: other)) as List).map((u) => u['username']);
    expect(list, isNot(contains('maintenance')));
    final role = await s.json(await s.call('GET', '/api/admin/roles/Admin', token: other)) as Map;
    expect((role['userList'] as List).map((u) => u['username']), isNot(contains('maintenance')));
    final devices = (await s.json(await s.call('GET', '/api/security/sessions?all=1', token: other)) as List).map((d) => d['username']);
    expect(devices, isNot(contains('maintenance')));

    for (final (m, p, b) in [
      ('PUT', '/api/users/$maintId', {'password': 'stolen-pw'}),
      ('PUT', '/api/users/$maintId', {'role': 'Nurse'}),
      ('DELETE', '/api/users/$maintId', null),
      ('POST', '/api/admin/users/$maintId/disable', {'disabled': true}),
      ('POST', '/api/admin/users/$maintId/signout', null),
      ('POST', '/api/security/users/$maintId/2fa/reset', null),
    ]) {
      expect((await s.call(m, p, token: other, body: b)).statusCode, 404, reason: '$m $p');
    }
    final sid = s.appDb.db.select('SELECT rowid AS id FROM sessions WHERE user_id = ?;', [maintId]).first['id'];
    expect((await s.call('DELETE', '/api/security/sessions/$sid', token: other)).statusCode, 404);
    // Still signed in, password unchanged.
    expect((await s.call('GET', '/api/me', token: maint)).statusCode, 200);
    await s.login('maintenance', 'm-pw');
    // It cannot be turned into a non-Admin, even by itself.
    final self = await s.call('PUT', '/api/users/$maintId', token: maint, body: {'role': 'Nurse'});
    expect(self.statusCode, 400);
  });

  test('maintenance pages are for the maintenance account only', () async {
    for (final (m, p) in [('GET', '/api/maintenance/info'), ('GET', '/api/maintenance/log'), ('POST', '/api/maintenance/check'), ('POST', '/api/maintenance/optimize')]) {
      expect((await s.call(m, p, token: s.admin)).statusCode, 403, reason: 'Admin $p');
      expect((await s.call(m, p, token: maint)).statusCode, 200, reason: 'maintenance $p');
    }
    final info = await s.json(await s.call('GET', '/api/maintenance/info', token: maint)) as Map;
    expect(info['server'], isNotEmpty);
    expect((info['tables'] as List).any((t) => t['name'] == 'patients'), true);
    final check = await s.json(await s.call('POST', '/api/maintenance/check', token: maint)) as Map;
    expect(check['ok'], true);
    // The security log still records what it did.
    expect(s.count("SELECT COUNT(*) FROM security_audit WHERE action = 'MAINTENANCE_DB_CHECK' AND actor = 'maintenance';"), 2);
  });

  test('an older database: an Admin claims it once; it can be handed to another Admin', () async {
    s.appDb.db.execute('UPDATE users SET maintenance = 0;');
    final st = await s.json(await s.call('GET', '/api/maintenance/status', token: s.admin)) as Map;
    expect(st, {'exists': false, 'me': false});
    expect((await s.call('POST', '/api/maintenance/claim', token: s.admin)).statusCode, 200);
    expect((await s.call('POST', '/api/maintenance/claim', token: maint)).statusCode, 409);
    final adminId = s.appDb.db.select("SELECT id FROM users WHERE username = 'admin';").first['id'];
    expect(s.count('SELECT maintenance FROM users WHERE id = ?;', [adminId]), 1);
    // Hand it back to the "maintenance" user.
    final t = await s.call('POST', '/api/maintenance/transfer', token: s.admin, body: {'userId': maintId});
    expect(t.statusCode, 200);
    expect(s.count('SELECT COUNT(*) FROM users WHERE maintenance = 1;'), 1);
    expect(s.count('SELECT maintenance FROM users WHERE id = ?;', [maintId]), 1);
  });
}
