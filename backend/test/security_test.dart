import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'helpers.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/security/audit_chain.dart';
import 'package:hospital_backend/security/crypto_box.dart';
import 'package:hospital_backend/security/security.dart';
import 'package:hospital_backend/security/totp.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';
import 'package:hospital_backend/utils/web_app.dart';

/// 1.30.0 security tests. Each names the OWASP ASVS 4.0 chapter or
/// OWASP Top 10 (2021) item it checks. They run on test databases only.

class _Conn implements HttpConnectionInfo {
  @override
  final InternetAddress remoteAddress;
  _Conn(String ip) : remoteAddress = InternetAddress(ip);
  @override
  int get remotePort => 50000;
  @override
  int get localPort => 8080;
}

class Srv {
  final AppDatabase appDb;
  final Handler handler;
  final Directory dir;
  late String admin;
  Srv._(this.appDb, this.handler, this.dir);

  Security get sec => securityOf[appDb]!;

  /// A real database file (backups need one), with the real security
  /// defaults (8-character passwords, step-up on).
  static Future<Srv> start({WebApp? web}) async {
    Passwords.iterations = 1000;
    final dir = await Directory.systemTemp.createTemp('pf_sec_');
    final appDb = AppDatabase.open(path: '${dir.path}/h.db');
    ensureAdmin(appDb);
    final s = Srv._(appDb, buildHandler(appDb, SessionStore(appDb.db), logging: false, web: web), dir);
    s.sec.loginThrottle.step = Duration.zero;
    appDb.db.execute("UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.hash('admin-pass-1')]);
    s.admin = await s.login('admin', 'admin-pass-1');
    return s;
  }

  Future<void> close() async {
    sec.dispose();
    appDb.close();
    await dir.delete(recursive: true);
  }

  Future<Response> call(String method, String path,
          {String? token, Object? body, Map<String, String> headers = const {}, String? ip}) async =>
      handler(Request(method, Uri.parse('http://localhost$path'),
          headers: {
            'content-type': 'application/json',
            'x-app-version': '1.30.0',
            if (token != null) 'authorization': 'Bearer $token',
            ...headers,
          },
          body: body == null ? null : jsonEncode(body),
          context: {if (ip != null) 'shelf.io.connection_info': _Conn(ip)}));

  Future<(int, dynamic, Response)> j(String method, String path,
      {String? token, Object? body, Map<String, String> headers = const {}, String? ip}) async {
    final r = await call(method, path, token: token, body: body, headers: headers, ip: ip);
    final t = await r.readAsString();
    dynamic v;
    try {
      v = t.isEmpty ? null : jsonDecode(t);
    } catch (_) {
      v = t;
    }
    return (r.statusCode, v, r);
  }

  Future<String> login(String u, String p, {String? ip}) async {
    final (c, b, _) = await j('POST', '/api/login', body: {'username': u, 'password': p}, ip: ip);
    expect(c, 200, reason: 'login $u: $b');
    return b['token'] as String;
  }

  Future<void> stepUp(String token, String password, {String? code}) async {
    final (c, b, _) = await j('POST', '/api/security/step-up', token: token, body: {'password': password, if (code != null) 'code': code});
    expect(c, 200, reason: 'step-up $b');
  }

  Future<String> user(String name, String role, {String password = 'long-pass-1'}) async {
    await stepUp(admin, 'admin-pass-1');
    final (c, b, _) = await j('POST', '/api/users', token: admin, body: {'username': name, 'password': password, 'role': role});
    expect(c, 201, reason: 'create $name: $b');
    return login(name, password);
  }

  Future<void> patient(String pid) async {
    final (c, b, _) = await j('POST', '/api/patients', token: admin, body: {'pid': pid, 'pName': 'Patient $pid'});
    expect(c, 201, reason: '$b');
  }

  int count(String sql, [List<Object?> a = const []]) => appDb.db.select(sql, a).first.values.first as int;
}

void main() {
  late Srv s;
  setUp(() async => s = await Srv.start());
  tearDown(() => s.close());

  group('V3 session management', () {
    test('tokens are stored only as SHA-256; old plain tokens are converted without signing anyone out', () async {
      final rows = s.appDb.db.select('SELECT token, hashed FROM sessions;');
      expect(rows.every((r) => r['hashed'] == 1), isTrue);
      expect(rows.any((r) => r['token'] == s.admin), isFalse, reason: 'raw token must not be in the database');
      expect(rows.any((r) => r['token'] == sha256.convert(utf8.encode(s.admin)).toString()), isTrue);

      // A session written by 1.29 (plain token) still works after the upgrade.
      final uid = s.appDb.db.select("SELECT id FROM users WHERE username = 'admin';").first['id'];
      s.appDb.db.execute('INSERT INTO sessions (token, user_id, hashed) VALUES (?, ?, 0);', ['old-plain-token', uid]);
      final store = SessionStore(s.appDb.db);
      expect(store.plainTokenCount, 0);
      expect(store.userFor('old-plain-token')?.username, 'admin');
      expect(s.count("SELECT COUNT(*) FROM sessions WHERE token = 'old-plain-token';"), 0);
    });

    test('absolute lifetime: a session used all the time still ends after 72 h', () async {
      expect((await s.j('GET', '/api/me', token: s.admin)).$1, 200);
      s.appDb.db.execute("UPDATE sessions SET created_at = datetime('now', '-73 hours'), last_seen = datetime('now');");
      expect((await s.j('GET', '/api/me', token: s.admin)).$1, 401);
    });

    test('a user sees their devices and signs one out; others cannot touch it', () async {
      final nurse1 = await s.user('nina', 'Nurse');
      final nurse2 = await s.login('nina', 'long-pass-1', ip: '10.0.0.7');
      final (c, list, _) = await s.j('GET', '/api/security/sessions', token: nurse1);
      expect(c, 200);
      expect((list as List).length, 2);
      final other = list.firstWhere((x) => x['current'] != true);
      expect(other['ip'], '10.0.0.7');
      final doc = await s.user('dan', 'Doctor');
      expect((await s.j('DELETE', '/api/security/sessions/${other['id']}', token: doc)).$1, 404);
      expect((await s.j('DELETE', '/api/security/sessions/${other['id']}', token: nurse1)).$1, 200);
      expect((await s.j('GET', '/api/me', token: nurse2)).$1, 401);
      expect((await s.j('GET', '/api/me', token: nurse1)).$1, 200);
    });
  });

  group('V2 authentication', () {
    test('new passwords need 8 characters by default (Admin-made and own)', () async {
      await s.stepUp(s.admin, 'admin-pass-1');
      final (c, b, _) = await s.j('POST', '/api/users', token: s.admin, body: {'username': 'x', 'password': 'short', 'role': 'Nurse'});
      expect([c, b['code'], b['params']['min']], [400, 'password_too_short', 8]);
      final t = await s.user('y', 'Nurse');
      final (c2, b2, _) = await s.j('POST', '/api/users/me/password', token: t, body: {'currentPassword': 'long-pass-1', 'newPassword': 'abc'});
      expect([c2, b2['code']], [400, 'too_short']);
    });

    test('brute force from one device: growing delay, then blocked for a while; the account is never locked for good', () async {
      expect(s.sec.loginThrottle.failures('10.1.1.1'), 0);
      final throttle = LoginThrottle()..step = const Duration(milliseconds: 250);
      for (var i = 0; i < 3; i++) {
        throttle.fail('a');
      }
      expect(throttle.delayFor('a'), const Duration(milliseconds: 250));
      for (var i = 0; i < 20; i++) {
        throttle.fail('a');
      }
      expect(throttle.delayFor('a'), const Duration(milliseconds: 5000), reason: 'capped');

      // Many usernames from one address (password spraying).
      for (var i = 0; i < 20; i++) {
        final (c, _, _) = await s.j('POST', '/api/login', body: {'username': 'u$i', 'password': 'nope'}, ip: '10.1.1.1');
        expect(c, 401);
      }
      final (c, b, r) = await s.j('POST', '/api/login', body: {'username': 'admin', 'password': 'admin-pass-1'}, ip: '10.1.1.1');
      expect([c, b['code']], [429, 'ip_throttled']);
      expect(r.headers['retry-after'], isNotNull);
      // Another device is not affected (no denial of service for everyone).
      await s.login('admin', 'admin-pass-1', ip: '10.1.1.2');

      // Per username: locked 15 minutes, then works again.
      for (var i = 0; i < 5; i++) {
        await s.j('POST', '/api/login', body: {'username': 'admin', 'password': 'bad'}, ip: '10.2.0.$i');
      }
      expect((await s.j('POST', '/api/login', body: {'username': 'admin', 'password': 'admin-pass-1'}, ip: '10.3.0.1')).$2['code'], 'locked');
      s.appDb.db.execute("UPDATE login_attempts SET locked_until = datetime('now', '-1 second');");
      await s.login('admin', 'admin-pass-1', ip: '10.3.0.1');
      expect(s.count("SELECT COUNT(*) FROM security_audit WHERE action = 'ACCOUNT_LOCKED';"), 1);
    });

    test('TOTP matches the RFC 4226 / 6238 test vectors', () {
      final key = utf8.encode('12345678901234567890');
      expect([for (var c = 0; c < 4; c++) Totp.hotp(key, c)], ['755224', '287082', '359152', '969429']);
      final secret = Totp.base32Encode(key);
      expect(secret, 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');
      expect(Totp.codeAt(secret, DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true)), '287082');
      expect(Totp.codeAt(secret, DateTime.fromMillisecondsSinceEpoch(1111111109 * 1000, isUtc: true)), '081804');
      expect(Totp.base32Decode(secret), key);
    });

    test('two-step sign-in: setup, sign-in with a code, replayed code refused, recovery codes once each', () async {
      await s.stepUp(s.admin, 'admin-pass-1');
      final (c1, setup, _) = await s.j('POST', '/api/security/2fa/setup', token: s.admin);
      expect(c1, 200);
      final secret = setup['secret'] as String;
      expect(setup['uri'], startsWith('otpauth://totp/'));
      // Stored sealed, never as the plain secret.
      final stored = s.appDb.db.select("SELECT totp_secret FROM users WHERE username = 'admin';").first['totp_secret'] as String;
      expect(stored.contains(secret), isFalse);
      expect((await s.j('POST', '/api/security/2fa/enable', token: s.admin, body: {'code': '000000'})).$2['code'], 'two_factor_invalid');
      final now = DateTime.now();
      final (c2, en, _) = await s.j('POST', '/api/security/2fa/enable', token: s.admin, body: {'code': Totp.codeAt(secret, now)});
      expect(c2, 200);
      final codes = (en['recoveryCodes'] as List).cast<String>();
      expect(codes, hasLength(10));
      expect(s.count('SELECT COUNT(*) FROM user_recovery_codes WHERE code_hash = ?;', [codes.first]), 0, reason: 'hashed');

      // The password alone is not enough now.
      final (c3, ch, _) = await s.j('POST', '/api/login', body: {'username': 'admin', 'password': 'admin-pass-1'});
      expect([c3, ch['twoFactorRequired'], ch['token']], [200, true, null]);
      expect((await s.j('POST', '/api/login/2fa', body: {'challenge': ch['challenge'], 'code': '123456'})).$2['code'], 'two_factor_invalid');
      // The code used to enable is spent (same 30 s step): next step's code works.
      final next = Totp.codeAt(secret, now.add(const Duration(seconds: 30)));
      final (c4, ok, _) = await s.j('POST', '/api/login/2fa', body: {'challenge': ch['challenge'], 'code': next});
      expect(c4, 200, reason: '$ok');
      expect(ok['token'], isNotNull);
      // The same code again (replay) is refused.
      final ch2 = (await s.j('POST', '/api/login', body: {'username': 'admin', 'password': 'admin-pass-1'})).$2;
      expect((await s.j('POST', '/api/login/2fa', body: {'challenge': ch2['challenge'], 'code': next})).$1, 401);
      // A recovery code works once.
      final (c5, rec, _) = await s.j('POST', '/api/login/2fa', body: {'challenge': ch2['challenge'], 'recoveryCode': codes[3].toLowerCase()});
      expect(c5, 200, reason: '$rec');
      final ch3 = (await s.j('POST', '/api/login', body: {'username': 'admin', 'password': 'admin-pass-1'})).$2;
      expect((await s.j('POST', '/api/login/2fa', body: {'challenge': ch3['challenge'], 'recoveryCode': codes[3]})).$1, 401);
      // Five wrong codes end the challenge.
      for (var i = 0; i < 5; i++) {
        await s.j('POST', '/api/login/2fa', body: {'challenge': ch3['challenge'], 'code': '00000$i'});
      }
      expect((await s.j('POST', '/api/login/2fa', body: {'challenge': ch3['challenge'], 'code': next})).$2['code'],
          anyOf('two_factor_challenge_expired', 'locked'));
    });

    test('2FA can be required for Admin: until set up, an Admin can only set it up', () async {
      await s.stepUp(s.admin, 'admin-pass-1');
      expect((await s.j('PUT', '/api/security/settings', token: s.admin, body: {'require2faAdmin': true})).$1, 200);
      final (c, b, _) = await s.j('GET', '/api/patients', token: s.admin);
      expect([c, b['code']], [403, 'two_factor_setup_required']);
      expect((await s.j('GET', '/api/security/me', token: s.admin)).$1, 200);
      expect((await s.j('POST', '/api/security/2fa/setup', token: s.admin)).$1, 200);
    });
  });

  group('V4 access control', () {
    test('step-up: dangerous actions need the password again within 5 minutes', () async {
      final fresh = await s.login('admin', 'admin-pass-1');
      final (c, b, _) = await s.j('POST', '/api/users', token: fresh, body: {'username': 'z', 'password': 'long-pass-1', 'role': 'Nurse'});
      expect([c, b['code']], [403, 'step_up_required']);
      expect((await s.j('POST', '/api/security/step-up', token: fresh, body: {'password': 'wrong'})).$1, 403);
      await s.stepUp(fresh, 'admin-pass-1');
      expect((await s.j('POST', '/api/users', token: fresh, body: {'username': 'z', 'password': 'long-pass-1', 'role': 'Nurse'})).$1, 201);
      s.appDb.db.execute("UPDATE sessions SET step_up_at = datetime('now', '-6 minutes');");
      expect((await s.j('DELETE', '/api/users/2', token: fresh)).$2['code'], 'step_up_required');
      for (final (m, p) in [
        ('POST', 'api/backup/restore'), ('DELETE', 'api/patients/P1'), ('POST', 'api/money/patients/P1/refunds'),
        ('PUT', 'api/admin/roles/Nurse/access'), ('POST', 'api/security/lockdown'), ('POST', 'api/security/keys/rotate'),
      ]) {
        expect(Security.needsStepUp(m, p), isTrue, reason: '$m $p');
      }
    });

    test('break-glass: a reason opens patient records for 30 minutes, read only, each opening logged', () async {
      await s.patient('P1');
      final theatre = await s.user('tom', 'Theatre');
      expect((await s.j('GET', '/api/patients/P1', token: theatre)).$1, 403);
      expect((await s.j('POST', '/api/security/break-glass', token: theatre, body: {'reason': 'short'})).$2['code'], 'break_glass_reason_required');
      final (c, b, _) = await s.j('POST', '/api/security/break-glass', token: theatre, body: {'reason': 'Cardiac arrest in OR 2, need allergies', 'pid': 'P1'});
      expect(c, 200, reason: '$b');
      expect((await s.j('GET', '/api/patients/P1', token: theatre)).$1, 200);
      expect((await s.j('PUT', '/api/patients/P1', token: theatre, body: {'pName': 'x'})).$1, 403);
      expect(s.count("SELECT COUNT(*) FROM security_audit WHERE action = 'BREAK_GLASS_ACCESS' AND target = 'api/patients/P1';"), 1);
      expect(s.count("SELECT COUNT(*) FROM notifications WHERE type = 'security_alert';"), greaterThan(0));
      // It ends: by time or by hand.
      s.appDb.db.execute("UPDATE sessions SET break_glass_until = datetime('now', '-1 second');");
      expect((await s.j('GET', '/api/patients/P1', token: theatre)).$1, 403);
      // Not for a TV board or the letters writer.
      final display = await s.user('tv', 'Display');
      expect((await s.j('POST', '/api/security/break-glass', token: display, body: {'reason': 'Just looking around here'})).$2['code'], 'break_glass_not_allowed');
    });

    test('emergency lockdown stops money and admin changes but not clinical work', () async {
      await s.patient('P1');
      final billing = await s.user('bill', 'Billing');
      final doctor = await s.user('doc', 'Doctor');
      await s.stepUp(s.admin, 'admin-pass-1');
      expect((await s.j('POST', '/api/security/lockdown', token: s.admin, body: {'on': true, 'reason': 'Stolen password suspected'})).$1, 200);
      final (c, b, _) = await s.j('POST', '/api/billing/invoices', token: billing, body: {'pid': 'P1', 'items': [{'description': 'Lab', 'unitPrice': 1000}]});
      expect([c, b['code']], [423, 'lockdown']);
      expect((await s.j('GET', '/api/billing/invoices', token: billing)).$1, 200, reason: 'reading continues');
      expect((await s.j('POST', '/api/tasks', token: doctor, body: {'pid': 'P1', 'type': 'note', 'text': 'Keep NPO'})).$1, 201, reason: 'care continues');
      expect(s.count("SELECT COUNT(*) FROM security_audit WHERE action = 'LOCKDOWN_BLOCKED';"), 1);
      expect((await s.j('POST', '/api/security/lockdown', token: s.admin, body: {'on': false})).$1, 200);
      expect((await s.j('POST', '/api/billing/invoices', token: billing, headers: {'idempotency-key': 'inv-after-lockdown-1'},
          body: {'pid': 'P1', 'items': [{'description': 'Lab', 'unitPrice': 1000}]})).$1, anyOf(201, 202));
    });

    test('A01 IDOR: a user cannot read Admin security data or sign out others', () async {
      final nurse = await s.user('nn', 'Nurse');
      for (final p in ['/api/security/status', '/api/security/audit', '/api/security/keys', '/api/security/sessions?all=1']) {
        expect((await s.j('GET', p, token: nurse)).$1, 403, reason: p);
      }
      expect((await s.j('GET', '/api/security/status')).$1, 401);
    });
  });

  group('V13 API and V14 configuration', () {
    test('security headers on API answers and on the web files', () async {
      final webDir = Directory('${s.dir.path}/web')..createSync();
      File('${webDir.path}/index.html').writeAsStringSync('<!doctype html><title>x</title>');
      final w = await Srv.start(web: WebApp(webDir));
      try {
        final api = await w.call('GET', '/api/me', token: w.admin);
        expect(api.headers['content-security-policy'], "default-src 'none'; frame-ancestors 'none'");
        expect(api.headers['x-content-type-options'], 'nosniff');
        expect(api.headers['cache-control'], 'no-store');
        expect(api.headers['permissions-policy'], contains('camera=()'));
        final page = await w.call('GET', '/');
        expect(page.statusCode, 200);
        final csp = page.headers['content-security-policy']!;
        expect(csp, contains("script-src 'self'"));
        expect(csp, contains("frame-ancestors 'self'"));
        expect(csp, isNot(contains('unsafe-eval')));
        expect(page.headers['x-frame-options'], 'SAMEORIGIN');
        expect(page.headers['strict-transport-security'], isNull, reason: 'only with HTTPS');
      } finally {
        await w.close();
      }
    });

    test('CORS: only the own origin (and listed ones); changes from another site are refused', () async {
      final evil = {'origin': 'http://evil.example'};
      final pre = await s.call('OPTIONS', '/api/patients', headers: evil);
      expect(pre.statusCode, 403);
      expect(pre.headers['access-control-allow-origin'], isNull);
      final (c, b, _) = await s.j('POST', '/api/patients', token: s.admin, headers: evil, body: {'pid': 'X', 'pName': 'X'});
      expect([c, b['code']], [403, 'origin_not_allowed']);
      final read = await s.call('GET', '/api/me', token: s.admin, headers: evil);
      expect(read.headers['access-control-allow-origin'], isNull, reason: 'the browser will not hand the answer to that site');
      final own = await s.call('POST', '/api/patients', token: s.admin, headers: {'origin': 'http://localhost'}, body: {'pid': 'Y', 'pName': 'Y'});
      expect(own.statusCode, 201);
      await s.stepUp(s.admin, 'admin-pass-1');
      expect((await s.j('PUT', '/api/security/settings', token: s.admin, body: {'allowedOrigins': ['https://desk.hospital.lan']})).$1, 200);
      final listed = await s.call('GET', '/api/me', token: s.admin, headers: {'origin': 'https://desk.hospital.lan'});
      expect(listed.headers['access-control-allow-origin'], 'https://desk.hospital.lan');
      // 1.37.0: Chrome's private-network check is answered only for a listed origin.
      final pna = {'access-control-request-private-network': 'true', 'access-control-request-method': 'POST'};
      final hosted = await s.call('OPTIONS', '/api/patients', headers: {'origin': 'https://desk.hospital.lan', ...pna});
      expect([hosted.statusCode, hosted.headers['access-control-allow-private-network']], [204, 'true']);
      final other = await s.call('OPTIONS', '/api/patients', headers: {...evil, ...pna});
      expect([other.statusCode, other.headers['access-control-allow-private-network']], [403, null]);
    });

    test('rate limits answer 429 with Retry-After', () async {
      await s.stepUp(s.admin, 'admin-pass-1');
      expect((await s.j('PUT', '/api/security/settings', token: s.admin, body: {'rateUserPerMinute': 120})).$1, 200);
      s.sec.limiter.clear();
      var limited = 0;
      for (var i = 0; i < 125; i++) {
        final r = await s.call('GET', '/api/me', token: s.admin);
        if (r.statusCode == 429) {
          limited++;
          expect(r.headers['retry-after'], isNotNull);
        }
      }
      expect(limited, 5);
      expect((await s.j('PUT', '/api/security/settings', token: s.admin, body: {'rateUserPerMinute': 5})).$1, 429);
      expect(SecurityPolicy(s.appDb).update({'rateUserPerMinute': 5}), contains('between'));
    });

    test('idempotency: a repeated or replayed money request runs once', () async {
      await s.patient('D1');
      final web = {'x-app-platform': 'web'};
      final (c0, b0, _) = await s.j('POST', '/api/money/patients/D1/deposits', token: s.admin, headers: web, body: {'amount': 1000, 'method': 'cash'});
      expect([c0, b0['code']], [428, 'idempotency_key_required']);
      final k = {...web, 'idempotency-key': 'dep-0001-abcdef'};
      final (c1, b1, _) = await s.j('POST', '/api/money/patients/D1/deposits', token: s.admin, headers: k, body: {'amount': 1000, 'method': 'cash'});
      expect(c1, 201, reason: '$b1');
      final (c2, b2, r2) = await s.j('POST', '/api/money/patients/D1/deposits', token: s.admin, headers: k, body: {'amount': 1000, 'method': 'cash'});
      expect([c2, b2['number'], r2.headers['idempotent-replayed']], [201, b1['number'], '1']);
      expect(s.count('SELECT COUNT(*) FROM deposits;'), 1);
      final (c3, b3, _) = await s.j('POST', '/api/money/patients/D1/deposits', token: s.admin, headers: k, body: {'amount': 9000, 'method': 'cash'});
      expect([c3, b3['code']], [422, 'idempotency_key_reused']);
      expect(s.count("SELECT COUNT(*) FROM security_audit WHERE action = 'REPLAY_BLOCKED';"), 1);
    });
  });

  group('V5 input handling (A03 injection)', () {
    test('SQL injection in search and sign-in does nothing', () async {
      await s.patient('P1');
      final (c, list, _) = await s.j('GET', "/api/patients/lookup?q=${Uri.encodeComponent("' OR 1=1 --")}", token: s.admin);
      expect(c, 200);
      expect(list, isEmpty);
      expect((await s.j('POST', '/api/login', body: {'username': "admin' --", 'password': 'x'})).$1, 401);
      expect((await s.j('GET', "/api/patients/${Uri.encodeComponent("P1'; DROP TABLE patients; --")}", token: s.admin)).$1, 404);
      expect(s.count('SELECT COUNT(*) FROM patients;'), 1);
    });

    test('stored script text comes back as JSON data, never as a page', () async {
      final (c, _, _) = await s.j('POST', '/api/patients', token: s.admin, body: {'pid': 'X1', 'pName': '<script>alert(1)</script>'});
      expect(c, 201);
      final r = await s.call('GET', '/api/patients/X1', token: s.admin);
      expect(r.headers['content-type'], startsWith('application/json'));
      expect(r.headers['content-security-policy'], contains("default-src 'none'"));
      expect(jsonDecode(await r.readAsString())['pName'], '<script>alert(1)</script>');
    });

    test('path traversal in a backup name is refused', () async {
      await s.stepUp(s.admin, 'admin-pass-1');
      for (final name in ['../h.db', '..\\h.db', '/etc/passwd', 'hospital_backup_x.db/../../h.db']) {
        final (c, b, _) = await s.j('POST', '/api/backup/restore', token: s.admin, body: {'name': name, 'confirm': true});
        expect([c, b['code']], [400, 'backup_not_found'], reason: name);
      }
    });
  });

  group('V7 logging (tamper-evident audit)', () {
    test('the chain verifies; rows cannot be changed or deleted; tampering is found', () async {
      await s.j('POST', '/api/login', body: {'username': 'admin', 'password': 'wrong-pass'});
      final (c, v, _) = await s.j('GET', '/api/security/audit/verify', token: s.admin);
      expect([c, v['ok']], [200, true]);
      expect(v['count'], greaterThan(1));
      // No secrets in the log.
      final all = s.appDb.db.select('SELECT * FROM security_audit;').map((r) => '$r').join();
      expect(all.contains('admin-pass-1') || all.contains('wrong-pass') || all.contains(s.admin), isFalse);

      expect(() => s.appDb.db.execute("UPDATE security_audit SET actor = 'x' WHERE id = 1;"), throwsA(isA<SqliteException>()));
      expect(() => s.appDb.db.execute('DELETE FROM security_audit WHERE id = 1;'), throwsA(isA<SqliteException>()));

      // Someone with the file drops the triggers and edits a row: found.
      s.appDb.db.execute('DROP TRIGGER security_audit_no_update;');
      s.appDb.db.execute("UPDATE security_audit SET actor = 'nobody' WHERE id = 2;");
      final bad = SecurityAudit.verify(s.appDb.db);
      expect([bad['ok'], bad['brokenAt'], bad['reason']], [false, 2, 'row changed']);
      s.appDb.db.execute('DROP TRIGGER security_audit_no_delete;');
      s.appDb.db.execute('DELETE FROM security_audit WHERE id = 1;');
      expect(SecurityAudit.verify(s.appDb.db)['ok'], isFalse);
    });
  });

  group('V6 data protection: encrypted, verified backups and recovery', () {
    test('a backup is encrypted, checked, and restore-tested; a changed byte is caught', () async {
      final path = await s.appDb.createBackup();
      expect(path, endsWith('.db.enc'));
      final bytes = File(path).readAsBytesSync();
      expect(ascii.decode(bytes.sublist(0, 6)), 'PFENC1');
      expect(latin1.decode(bytes).contains('SQLite format 3'), isFalse);
      final side = jsonDecode(File('$path.json').readAsStringSync()) as Map;
      expect([side['encrypted'], side['integrity'], side['keyId']], [true, 'ok', s.sec.keyring.currentId]);
      // The key is not in the backup folder.
      expect(Directory(s.appDb.backupDirPath).listSync().any((f) => f.path.contains('keyring')), isFalse);

      final (c, t, _) = await s.j('POST', '/api/security/backup-test', token: s.admin);
      expect([c, t['ok'], t['patients']], [200, true, 0]);
      expect(t['ms'], isA<int>());

      // One changed byte in the middle.
      bytes[bytes.length ~/ 2] ^= 1;
      File(path).writeAsBytesSync(bytes);
      final res = await s.appDb.restoreTest();
      expect([res['ok'], res['code']], [false, 'backup_tampered']);
      File('$path.json').deleteSync();
      expect((await s.appDb.restoreTest())['code'], 'backup_tampered', reason: 'the tag catches it without the checksum file');
    });

    test('key rotation: new backups use the new key, old ones still restore; export/import moves keys to a new PC', () async {
      await s.patient('P1');
      final old = await s.appDb.createBackup(label: 'old');
      await s.stepUp(s.admin, 'admin-pass-1');
      final (c, k, _) = await s.j('POST', '/api/security/keys/rotate', token: s.admin);
      expect(c, 200);
      expect(k['current'], startsWith('k2-'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final fresh = await s.appDb.createBackup(label: 'new');
      expect(CryptoBox.keyIdOf(old), startsWith('k1-'));
      expect(CryptoBox.keyIdOf(fresh), k['current']);
      expect((await s.appDb.restoreTest(name: File(old).uri.pathSegments.last))['ok'], isTrue);
      final keysView = await s.j('GET', '/api/security/keys', token: s.admin);
      expect('${keysView.$2}'.contains(base64.encode(s.sec.keyring.current)), isFalse, reason: 'keys never listed');

      final exported = (await s.call('POST', '/api/security/keys/export', token: s.admin));
      final text = await exported.readAsString();
      expect(s.sec.keyring.currentExported, isTrue);

      // A new server PC with only the backup files: refused until the keys are imported.
      final other = await Srv.start();
      try {
        other.appDb.setBackupDir(s.appDb.backupDirPath);
        expect((await other.appDb.restoreTest(name: File(old).uri.pathSegments.last))['code'], 'backup_key_missing');
        await other.stepUp(other.admin, 'admin-pass-1');
        final (ci, imp, _) = await other.j('POST', '/api/security/keys/import', token: other.admin, body: {'text': text});
        expect(ci, 200, reason: '$imp');
        expect(imp['added'], hasLength(2));
        expect((await other.appDb.restoreTest(name: File(old).uri.pathSegments.last))['ok'], isTrue);
        expect((await other.appDb.restoreTest(name: File(fresh).uri.pathSegments.last))['ok'], isTrue);
        final (cr, rr, _) = await other.j('POST', '/api/backup/restore', token: other.admin, body: {'name': File(fresh).uri.pathSegments.last, 'confirm': true});
        expect(cr, 200, reason: '$rr');
        expect(other.count('SELECT COUNT(*) FROM patients;'), 1);
        expect(other.count("SELECT COUNT(*) FROM security_audit WHERE action = 'BACKUP_RESTORED';"), 1);
      } finally {
        await other.close();
      }
    });

    test('a delete takes a safety backup first', () async {
      await s.patient('P9');
      await s.stepUp(s.admin, 'admin-pass-1');
      final (c, b, _) = await s.j('DELETE', '/api/patients/P9', token: s.admin);
      expect(c, anyOf(200, 204), reason: '$b');
      expect(s.appDb.listBackups().any((x) => (x['name'] as String).contains('_before-delete')), isTrue);
      expect(s.count("SELECT COUNT(*) FROM security_audit WHERE action = 'BACKUP_PRE_DESTRUCTIVE';"), 1);
    });

    test('the Security Center reports real states', () async {
      final (c, st, _) = await s.j('GET', '/api/security/status', token: s.admin);
      expect(c, 200);
      final items = {for (final i in st['items'] as List) i['id']: i['status']};
      expect(items['sessions'], 'protected');
      expect(items['transport'], 'warning');
      expect(items['two_factor'], 'not_configured');
      expect(items['backup_encryption'], 'warning', reason: 'key not exported yet');
      expect(items['restore_test'], 'not_tested');
      expect(items['audit_log'], 'not_tested');
      expect(items['ai'], 'not_applicable');
      await s.appDb.createBackup();
      await s.j('POST', '/api/security/backup-test', token: s.admin);
      await s.j('GET', '/api/security/audit/verify', token: s.admin);
      final after = {for (final i in (await s.j('GET', '/api/security/status', token: s.admin)).$2['items'] as List) i['id']: i['status']};
      expect([after['restore_test'], after['audit_log'], after['backups']], ['protected', 'protected', 'protected']);
    });
  });
}
