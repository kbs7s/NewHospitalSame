import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'idem.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';

const adminPw = 'admin-test-pw';

/// End-to-end tests of the real API against a throwaway in-memory
/// database. Run with:  dart test
void main() {
  late AppDatabase appDb;
  late SessionStore sessions;
  late Handler handler;

  Future<Response> call(String method, String path, {String? token, Object? body}) async {
    return await handler(Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {
        'content-type': 'application/json',
        ...idem(method),
        if (token != null) 'authorization': 'Bearer $token',
      },
      body: body == null ? null : (body is String ? body : jsonEncode(body)),
    ));
  }

  Future<dynamic> json(Response r) async => jsonDecode(await r.readAsString());

  Future<String> login(String user, String pass) async {
    final r = await call('POST', '/api/login', body: {'username': user, 'password': pass});
    expect(r.statusCode, 200, reason: 'login $user');
    final token = (await json(r))['token'] as String;
    // 1.30.0: step-up right away (these tests reset passwords, delete
    // users and refund); security_test.dart checks the gate itself.
    final up = await call('POST', '/api/security/step-up', token: token, body: {'password': pass});
    expect(up.statusCode, 200, reason: 'step-up $user');
    return token;
  }

  Future<String> makeUser(String admin, String name, String role) async {
    final r = await call('POST', '/api/users',
        token: admin, body: {'username': name, 'password': 'pw', 'role': role});
    expect(r.statusCode, 201);
    return login(name, 'pw');
  }

  Future<void> addPatient(String token, String pid) async {
    final r = await call('POST', '/api/patients',
        token: token, body: {'pid': pid, 'pName': 'Patient $pid', 'surgType': 'Cataract'});
    expect(r.statusCode, 201);
  }

  // Keep hashing fast in tests; real hashes use Passwords.iterations' default.
  setUpAll(() => Passwords.iterations = 1000);

  setUp(() {
    appDb = AppDatabase.open(path: ':memory:');
    appDb.putSetting('sec_passwordMinLength', '1');
    sessions = SessionStore(appDb.db);
    handler = buildHandler(appDb, sessions, logging: false);
    // The seeded admin/admin123 must change password before doing
    // anything; most tests start from an admin who already has.
    appDb.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.hash(adminPw)]);
  });

  tearDown(() => appDb.close());

  group('auth & sessions', () {
    test('admin can log in and /api/me returns the role', () async {
      final t = await login('admin', adminPw);
      final me = await json(await call('GET', '/api/me', token: t));
      expect(me['username'], 'admin');
      expect(me['role'], 'Admin');
    });

    test('sessions survive a "restart" (new SessionStore on same db)', () async {
      final t = await login('admin', adminPw);
      final restarted = buildHandler(appDb, SessionStore(appDb.db), logging: false);
      final r = await restarted(Request('GET', Uri.parse('http://localhost/api/me'),
          headers: {'authorization': 'Bearer $t'}));
      expect(r.statusCode, 200);
    });

    test('deleted user is logged out immediately', () async {
      final admin = await login('admin', adminPw);
      final nurse = await makeUser(admin, 'nurse1', 'Nurse');
      final me = await json(await call('GET', '/api/me', token: nurse));
      await call('DELETE', '/api/users/${me['id']}', token: admin);
      expect((await call('GET', '/api/me', token: nurse)).statusCode, 401);
    });

    test('role change takes effect without re-login', () async {
      final admin = await login('admin', adminPw);
      final u = await makeUser(admin, 'rec1', 'Reception');
      final me = await json(await call('GET', '/api/me', token: u));
      await call('PUT', '/api/users/${me['id']}', token: admin, body: {'role': 'Doctor'});
      expect((await json(await call('GET', '/api/me', token: u)))['role'], 'Doctor');
    });

    test('cannot delete or demote the last admin', () async {
      final admin = await login('admin', adminPw);
      final me = await json(await call('GET', '/api/me', token: admin));
      expect((await call('DELETE', '/api/users/${me['id']}', token: admin)).statusCode, 400);
      expect((await call('PUT', '/api/users/${me['id']}', token: admin, body: {'role': 'Nurse'}))
          .statusCode, 400);
    });

    test('invalid role is rejected with 400', () async {
      final admin = await login('admin', adminPw);
      final r = await call('POST', '/api/users',
          token: admin, body: {'username': 'x', 'password': 'y', 'role': 'Janitor'});
      expect(r.statusCode, 400);
    });

    test('wrong current password returns 400, not 401', () async {
      final admin = await login('admin', adminPw);
      final r = await call('POST', '/api/users/me/password',
          token: admin, body: {'currentPassword': 'nope', 'newPassword': 'new'});
      expect(r.statusCode, 400);
    });
  });

  test('every error has a machine code (for the app to translate) and English text', () async {
    final admin = await login('admin', adminPw);
    final nurse = await makeUser(admin, 'n1', 'Nurse');
    Future<void> expectCode(Future<Response> r, int status, String code, [Map? params]) async {
      final res = await r;
      final body = await json(res) as Map;
      expect(res.statusCode, status, reason: '$body');
      expect(body['code'], code);
      expect(body['error'], isA<String>());
      if (params != null) expect(body['params'], params);
    }

    await expectCode(call('GET', '/api/patients'), 401, 'unauthorized');
    await expectCode(call('GET', '/api/users', token: nurse), 403, 'forbidden');
    await expectCode(
        call('POST', '/api/login', body: {'username': 'admin', 'password': 'x'}), 401, 'invalid_credentials');
    await expectCode(call('POST', '/api/patients', token: admin, body: '{bad'), 400, 'invalid_body');
    await expectCode(call('PUT', '/api/patients/NOPE', token: admin, body: {'pName': 'x'}), 404,
        'patient_not_found');
    await addPatient(admin, 'P1');
    await expectCode(call('POST', '/api/patients', token: admin, body: {'pid': 'P1'}), 409,
        'patient_id_taken', {'pid': 'P1'});
    await expectCode(
        call('POST', '/api/users', token: admin, body: {'username': 'n1', 'password': 'p', 'role': 'Nurse'}),
        409, 'username_taken');
    final me = await json(await call('GET', '/api/me', token: admin));
    await expectCode(call('DELETE', '/api/users/${me['id']}', token: admin), 400, 'cannot_delete_self');
    await expectCode(call('PUT', '/api/users/${me['id']}', token: admin, body: {'role': 'Nurse'}), 400,
        'last_admin');
    final inv = await json(await call('POST', '/api/billing/invoices', token: admin, body: {
      'pid': 'P1',
      'items': [{'description': 'Lab', 'unitPrice': 1000}],
    }));
    await expectCode(
        call('POST', '/api/billing/invoices/${inv['id']}/payments',
            token: admin, body: {'amount': 5000, 'method': 'cash'}),
        400, 'amount_over_balance', {'balance': 1000, 'payer': 'patient'});
    await expectCode(
        call('POST', '/api/billing/invoices', token: admin, body: {'pid': 'P1', 'items': []}), 400, 'no_items');
    for (var i = 0; i < 5; i++) {
      await call('POST', '/api/login', body: {'username': 'ghost', 'password': 'x'});
    }
    final locked = await json(await call('POST', '/api/login', body: {'username': 'ghost', 'password': 'x'}));
    expect([locked['code'], locked['params']['minutes']], ['locked', 15]);
  });

  group('password hashing', () {
    test('PBKDF2-HMAC-SHA256 matches the RFC 7914 test vector', () {
      final out = Passwords.pbkdf2('passwd'.codeUnits, 'salt'.codeUnits, 1, 64);
      expect(out.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
          '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc'
          '49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783');
    });

    test('new hashes are salted per user and store algorithm + iterations', () {
      final a = Passwords.hash('secret');
      final b = Passwords.hash('secret');
      expect(a, isNot(b));
      expect(a, startsWith('pbkdf2_sha256\$1000\$'));
      expect(Passwords.verify('secret', a), isTrue);
      expect(Passwords.verify('Secret', a), isFalse);
      expect(Passwords.needsRehash(a), isFalse);
    });

    test('legacy fixed-salt hashes still verify and are flagged for rehash', () {
      final legacy = Passwords.legacyHash('secret');
      expect(legacy, hasLength(64));
      expect(Passwords.verify('secret', legacy), isTrue);
      expect(Passwords.verify('nope', legacy), isFalse);
      expect(Passwords.needsRehash(legacy), isTrue);
      expect(Passwords.verify('secret', 'garbage'), isFalse);
    });

    test('signing in with a legacy hash silently upgrades it', () async {
      appDb.db.execute("UPDATE users SET password_hash = ? WHERE username = 'admin';",
          [Passwords.legacyHash(adminPw)]);
      await login('admin', adminPw);
      final stored = appDb.db
          .select("SELECT password_hash FROM users WHERE username = 'admin';")
          .first['password_hash'] as String;
      expect(stored, startsWith('pbkdf2_sha256\$'));
      // …and the upgraded hash keeps working.
      await login('admin', adminPw);
    });

    test('no stored hash uses the old fixed-salt format after admin actions', () async {
      final admin = await login('admin', adminPw);
      final nurse = await makeUser(admin, 'n1', 'Nurse');
      await call('POST', '/api/users/me/password',
          token: nurse, body: {'currentPassword': 'pw', 'newPassword': 'better-pw'});
      for (final row in appDb.db.select('SELECT password_hash FROM users;')) {
        expect(row['password_hash'], startsWith('pbkdf2_sha256\$'));
      }
    });
  });

  group('forced password change', () {
    void restoreDefaultAdmin({bool flagged = true}) => appDb.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = ? WHERE username = 'admin';",
        [Passwords.hash('admin123'), flagged ? 1 : 0]);

    test('default admin must change password before anything else', () async {
      restoreDefaultAdmin();
      final r = await call('POST', '/api/login',
          body: {'username': 'admin', 'password': 'admin123'});
      final data = await json(r);
      expect(data['user']['mustChangePassword'], isTrue);
      final t = data['token'] as String;

      final blocked = await call('GET', '/api/patients', token: t);
      expect(blocked.statusCode, 403);
      expect((await json(blocked))['code'], 'password_change_required');
      expect((await call('GET', '/api/me', token: t)).statusCode, 200);

      final same = await call('POST', '/api/users/me/password',
          token: t, body: {'currentPassword': 'admin123', 'newPassword': 'admin123'});
      expect(same.statusCode, 400);
      expect((await json(same))['code'], 'same_password');

      final ok = await call('POST', '/api/users/me/password',
          token: t, body: {'currentPassword': 'admin123', 'newPassword': 'n3w-pass'});
      expect(ok.statusCode, 200);
      expect((await json(await call('GET', '/api/me', token: t)))['mustChangePassword'], isFalse);
      expect((await call('GET', '/api/patients', token: t)).statusCode, 200);
    });

    test('an old database whose admin still uses admin123 is flagged at login', () async {
      restoreDefaultAdmin(flagged: false);
      final r = await call('POST', '/api/login',
          body: {'username': 'admin', 'password': 'admin123'});
      expect((await json(r))['user']['mustChangePassword'], isTrue);
    });

    test('admin password reset forces the user to change it', () async {
      final admin = await login('admin', adminPw);
      final nurse = await makeUser(admin, 'n1', 'Nurse');
      final id = (await json(await call('GET', '/api/me', token: nurse)))['id'];
      expect((await json(await call('GET', '/api/me', token: nurse)))['mustChangePassword'],
          isFalse);

      await call('PUT', '/api/users/$id', token: admin, body: {'password': 'temp1234'});
      final r = await call('POST', '/api/login', body: {'username': 'n1', 'password': 'temp1234'});
      final data = await json(r);
      expect(data['user']['mustChangePassword'], isTrue);
      final t = data['token'] as String;
      expect((await call('GET', '/api/patients', token: t)).statusCode, 403);

      appDb.putSetting('sec_passwordMinLength', '4');
      final weak = await call('POST', '/api/users/me/password',
          token: t, body: {'currentPassword': 'temp1234', 'newPassword': 'ab'});
      expect((await json(weak))['code'], 'too_short');
      final wrong = await call('POST', '/api/users/me/password',
          token: t, body: {'currentPassword': 'nope', 'newPassword': 'mine-now'});
      expect((await json(wrong))['code'], 'wrong_current');

      await call('POST', '/api/users/me/password',
          token: t, body: {'currentPassword': 'temp1234', 'newPassword': 'mine-now'});
      expect((await call('GET', '/api/patients', token: t)).statusCode, 200);
    });
  });

  group('login lockout', () {
    Future<Response> attempt(String user, String pass) =>
        call('POST', '/api/login', body: {'username': user, 'password': pass});

    List<String> auditFor(String user) => appDb.db
        .select('SELECT status FROM login_audit WHERE username = ? ORDER BY audit_id;', [user])
        .map((r) => r['status'] as String)
        .toList();

    test('5 wrong passwords lock the username for 15 minutes', () async {
      for (var i = 0; i < 4; i++) {
        expect((await attempt('admin', 'wrong')).statusCode, 401);
      }
      final fifth = await attempt('admin', 'wrong');
      expect(fifth.statusCode, 429);
      final body = await json(fifth);
      expect(body['code'], 'locked');
      expect(body['retryAfterSeconds'], inInclusiveRange(14 * 60, 15 * 60));
      expect(fifth.headers['retry-after'], isNotNull);

      // Even the right password is refused while locked.
      expect((await attempt('admin', adminPw)).statusCode, 429);
      expect(auditFor('admin'), ['FAILED', 'FAILED', 'FAILED', 'FAILED', 'FAILED', 'LOCKED', 'LOCKED']);

      // Other usernames are unaffected.
      expect((await attempt('someone-else', 'x')).statusCode, 401);

      // Once the 15 minutes have passed, the right password works again.
      appDb.db.execute(
          "UPDATE login_attempts SET locked_until = datetime('now', '-1 minute') WHERE username = 'admin';");
      expect((await attempt('admin', adminPw)).statusCode, 200);
      expect(auditFor('admin').last, 'SUCCESS');
      expect(appDb.db.select("SELECT * FROM login_attempts WHERE username = 'admin';"), isEmpty);
    });

    test('a successful sign-in resets the failure count', () async {
      for (var i = 0; i < 4; i++) {
        await attempt('admin', 'wrong');
      }
      expect((await attempt('admin', adminPw)).statusCode, 200);
      for (var i = 0; i < 4; i++) {
        expect((await attempt('admin', 'wrong')).statusCode, 401);
      }
    });

    test('old failures (over 15 minutes ago) do not count', () async {
      for (var i = 0; i < 4; i++) {
        await attempt('admin', 'wrong');
      }
      appDb.db.execute(
          "UPDATE login_attempts SET last_failed_at = datetime('now', '-16 minutes');");
      expect((await attempt('admin', 'wrong')).statusCode, 401);
    });

    test('unknown usernames lock out the same way (no account enumeration)', () async {
      for (var i = 0; i < 4; i++) {
        expect((await attempt('ghost', 'x')).statusCode, 401);
      }
      expect((await attempt('ghost', 'x')).statusCode, 429);
    });
  });

  group('session expiry', () {
    test('sessions expire after 12 hours of inactivity', () async {
      final t = await login('admin', adminPw);
      void idle(String ago) => appDb.db.execute(
          "UPDATE sessions SET last_seen = datetime('now', ?) WHERE token = ?;", [ago, SessionStore.hashToken(t)]);

      idle('-11 hours');
      expect((await call('GET', '/api/me', token: t)).statusCode, 200);
      // That request counted as activity, so the clock restarted.
      idle('-13 hours');
      expect((await call('GET', '/api/me', token: t)).statusCode, 401);
    });

    test('background auto-refresh does not keep a session alive', () async {
      final t = await login('admin', adminPw);
      appDb.db.execute(
          "UPDATE sessions SET last_seen = datetime('now', '-11 hours') WHERE token = ?;", [SessionStore.hashToken(t)]);
      final r = await handler(Request('GET', Uri.parse('http://localhost/api/patients'),
          headers: {'authorization': 'Bearer $t', 'x-background-refresh': '1'}));
      expect(r.statusCode, 200);
      final lastSeen = appDb.db.select(
          "SELECT last_seen < datetime('now', '-10 hours') AS stale FROM sessions WHERE token = ?;",
          [SessionStore.hashToken(t)]).first['stale'];
      expect(lastSeen, 1);
    });

    test('purgeExpired removes idle sessions', () async {
      final t = await login('admin', adminPw);
      appDb.db.execute(
          "UPDATE sessions SET last_seen = datetime('now', '-13 hours') WHERE token = ?;", [SessionStore.hashToken(t)]);
      sessions.purgeExpired();
      expect(appDb.db.select('SELECT * FROM sessions;'), isEmpty);
    });
  });

  group('patients', () {
    test('malformed JSON gives 400, not 500', () async {
      final admin = await login('admin', adminPw);
      final r = await call('POST', '/api/patients', token: admin, body: '{not json');
      expect(r.statusCode, 400);
    });

    test('duplicate patient ID gives 409', () async {
      final admin = await login('admin', adminPw);
      await addPatient(admin, 'P1');
      final r = await call('POST', '/api/patients', token: admin, body: {'pid': 'P1'});
      expect(r.statusCode, 409);
    });

    test('editing an unknown patient gives 404', () async {
      final admin = await login('admin', adminPw);
      final r = await call('PUT', '/api/patients/NOPE', token: admin, body: {'pName': 'x'});
      expect(r.statusCode, 404);
    });

    test('role enforcement: doctor cannot register patients', () async {
      final admin = await login('admin', adminPw);
      final doc = await makeUser(admin, 'doc1', 'Doctor');
      final r = await call('POST', '/api/patients', token: doc, body: {'pid': 'X'});
      expect(r.statusCode, 403);
    });

    test('discharge removes patient from surgery board, bed and dashboard', () async {
      final admin = await login('admin', adminPw);
      await call('POST', '/api/rooms',
          token: admin, body: {'roomNumber': '12', 'floor': '3', 'bedCount': 1});
      await addPatient(admin, 'P1');
      await call('POST', '/api/patients/P1/assign-floor',
          token: admin, body: {'roomNumber': '12', 'floor': '3'});

      var rooms = await json(await call('GET', '/api/rooms', token: admin)) as List;
      expect(rooms.first['occupied'], 1);

      await call('POST', '/api/patients/P1/discharge', token: admin);

      final surgery =
          await json(await call('GET', '/api/patients?inSurgery=true', token: admin)) as List;
      expect(surgery, isEmpty);

      rooms = await json(await call('GET', '/api/rooms', token: admin)) as List;
      expect(rooms.first['occupied'], 0);

      final dash = await json(await call('GET', '/api/dashboard/summary', token: admin));
      expect(dash['totalActive'], 0);
      expect(dash['inSurgeryCount'], 0);
      expect(dash['occupiedRooms'], 0);
      expect(dash['todayAdmissions'], 1); // still counts as admitted today

      // …but stays visible in All Patients.
      final all = await json(await call('GET', '/api/patients', token: admin)) as List;
      expect(all.single['discharged'], true);
    });
  });

  group('branding', () {
    test('defaults are generic and readable without login', () async {
      final b = await json(await call('GET', '/api/settings/branding'));
      expect(b['nameEn'], 'Hospital');
      expect(b['nameAr'], 'المستشفى');
      // 1.15.0: "Clinic blue" is the default look.
      expect(b['brandColor'], 'clinic');
      expect(b['logoBase64'], isNull);
    });

    test('admin can set name, colour and logo; others cannot', () async {
      final admin = await login('admin', adminPw);
      final nurse = await makeUser(admin, 'n1', 'Nurse');
      expect((await call('PUT', '/api/settings/branding',
              token: nurse, body: {'nameEn': 'X'}))
          .statusCode, 403);

      final r = await call('PUT', '/api/settings/branding',
          token: admin,
          body: {'nameEn': 'City General', 'nameAr': 'مستشفى المدينة', 'brandColor': 'blue'});
      expect(r.statusCode, 200);
      expect((await json(r))['nameAr'], 'مستشفى المدينة');

      expect((await call('PUT', '/api/settings/branding',
              token: admin, body: {'brandColor': 'pink'}))
          .statusCode, 400);

      final png = base64Encode([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
      expect((await call('PUT', '/api/settings/logo',
              token: admin, body: {'mime': 'image/png', 'dataBase64': png}))
          .statusCode, 200);
      expect((await json(await call('GET', '/api/settings/branding')))['logoBase64'], png);

      expect((await call('PUT', '/api/settings/logo',
              token: admin, body: {'mime': 'image/gif', 'dataBase64': png}))
          .statusCode, 400);

      await call('DELETE', '/api/settings/logo', token: admin);
      expect((await json(await call('GET', '/api/settings/branding')))['logoBase64'], isNull);
    });
  });

  test('upgrading an old database backfills created_at (no SQLite localtime needed)', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_old_');
    final path = '${dir.path}/old.db';
    // Simulate a hospital.db from before created_at existed, with a
    // patient checked in today.
    final old = sqlite3.open(path);
    old.execute('CREATE TABLE patients (pid TEXT PRIMARY KEY, p_name TEXT, '
        'time_in TEXT, room_number TEXT, floor TEXT, '
        'hidden INTEGER NOT NULL DEFAULT 0);');
    old.execute('INSERT INTO patients (pid, p_name, time_in) VALUES (?, ?, ?);',
        ['OLD1', 'Legacy', DateTime.now().toIso8601String()]);
    old.close();

    final db = AppDatabase.open(path: path);
    final row = db.db.select('SELECT created_at FROM patients WHERE pid = ?;', ['OLD1']).first;
    expect(row['created_at'], isNotNull);

    // An account carried over with the old fixed-salt hash (as the
    // Access migration script writes) still signs in.
    db.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.legacyHash('old-pass')]);
    final s = SessionStore(db.db);
    final h = buildHandler(db, s, logging: false);
    final loginRes = await h(Request('POST', Uri.parse('http://localhost/api/login'),
        body: jsonEncode({'username': 'admin', 'password': 'old-pass'})));
    expect(loginRes.statusCode, 200);
    final token = (jsonDecode(await loginRes.readAsString()) as Map)['token'];
    final dash = await h(Request('GET', Uri.parse('http://localhost/api/dashboard/summary'),
        headers: {'authorization': 'Bearer $token'}));
    expect((jsonDecode(await dash.readAsString()) as Map)['todayAdmissions'], 1);

    db.close();
    await dir.delete(recursive: true);
  });

  test('sqliteUtc matches SQLite datetime() format', () {
    expect(sqliteUtc(DateTime.utc(2026, 1, 2, 3, 4, 5)), '2026-01-02 03:04:05');
  });

  test('backup keeps only the newest N files', () async {
    // Backups need a real file, not :memory:.
    final dir = await Directory.systemTemp.createTemp('hospital_test_');
    final db = AppDatabase.open(path: '${dir.path}/h.db', keepBackups: 2);
    for (var i = 0; i < 4; i++) {
      await db.createBackup();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(db.listBackups().length, 2);
    db.close();
    await dir.delete(recursive: true);
  });
}
