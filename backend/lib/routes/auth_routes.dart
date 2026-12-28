import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/passwords.dart';
import '../utils/sessions.dart';
import '../utils/notify.dart';
import 'package:uuid/uuid.dart';
import '../security/crypto_box.dart';
import '../security/security.dart';
import '../security/totp.dart';

const _json = {'content-type': 'application/json'};

/// After this many wrong passwords in a row for one username, sign-in
/// for that username is refused for [lockoutDuration].
const maxFailedLogins = 5;
const lockoutDuration = Duration(minutes: 15);

Router authRoutes(Security sec) {
  final db = sec.appDb.db;
  final sessions = sec.sessions;
  final router = Router();

  // Checked when the username doesn't exist, so a wrong username takes
  // as long as a wrong password (no hint about which names are real).
  String? dummyHash;

  void audit(String username, String status) => db.execute(
      'INSERT INTO login_audit (username, status) VALUES (?, ?);', [username, status]);

  Response locked(DateTime until) {
    final seconds = until.difference(DateTime.now().toUtc()).inSeconds.clamp(1, 1 << 30);
    final minutes = (seconds / 60).ceil();
    return Response(429,
        body: jsonEncode({
          'error': 'Too many failed sign-in attempts. Try again in $minutes minute${minutes == 1 ? '' : 's'}.',
          'code': 'locked',
          'params': {'minutes': minutes},
          'retryAfterSeconds': seconds,
        }),
        headers: {..._json, 'retry-after': '$seconds'});
  }

  /// A wrong password or code: counts toward the (temporary) per-username
  /// lockout and the per-device throttle. Returns the answer to send.
  Response failed(Request request, String username, {String code = 'invalid_credentials', String message = 'Invalid username or password'}) {
    final now = DateTime.now().toUtc();
    final ip = clientIp(request);
    if (ip != null) sec.loginThrottle.fail(ip);
    audit(username, 'FAILED');
    sec.audit(request, 'LOGIN_FAILED', actor: username, outcome: 'denied', detail: {'reason': code});
    // Read the count again: other attempts for this name may have been
    // recorded while this one was being checked.
    final attempt = db.select(
        'SELECT failed_count, last_failed_at FROM login_attempts WHERE username = ?;', [username]);
    // A run of failures older than the lockout window starts over.
    final lastFailed = attempt.isEmpty
        ? null
        : DateTime.tryParse('${attempt.first['last_failed_at'] ?? ''}Z');
    final recent = lastFailed != null && now.difference(lastFailed) < lockoutDuration;
    final count = (recent ? attempt.first['failed_count'] as int : 0) + 1;
    final lockUntil = count >= maxFailedLogins ? now.add(lockoutDuration) : null;
    db.execute('''
      INSERT INTO login_attempts (username, failed_count, last_failed_at, locked_until)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(username) DO UPDATE SET failed_count = excluded.failed_count,
        last_failed_at = excluded.last_failed_at, locked_until = excluded.locked_until;
    ''', [username, count, sqliteUtc(now), lockUntil == null ? null : sqliteUtc(lockUntil)]);
    if (lockUntil != null) {
      audit(username, 'LOCKED');
      sec.audit(request, 'ACCOUNT_LOCKED', actor: username, outcome: 'denied', detail: {'minutes': lockoutDuration.inMinutes});
      notifyRoles(db, 'account_locked', ref: 'lock:$username:${sqliteUtc(lockUntil)}', params: {'username': username});
      return locked(lockUntil);
    }
    return apiError(401, code, message);
  }

  /// 1.30.0: too many failures from this device: refuse for a while,
  /// and slow each further try down (0.25 s … 5 s).
  Future<Response?> throttle(Request request) async {
    final ip = clientIp(request);
    if (ip == null) return null;
    final wait = sec.loginThrottle.blockedFor(ip, sec.policy.intOf('loginIpMaxFailures'));
    if (wait != null) {
      final seconds = wait.inSeconds.clamp(1, 1 << 30);
      final minutes = (seconds / 60).ceil();
      sec.audit(request, 'LOGIN_THROTTLED', outcome: 'denied');
      return Response(429,
          body: jsonEncode({
            'error': 'Too many failed sign-ins from this device. Try again in $minutes minutes.',
            'code': 'ip_throttled',
            'params': {'minutes': minutes},
            'retryAfterSeconds': seconds,
          }),
          headers: {..._json, 'retry-after': '$seconds'});
    }
    final delay = sec.loginThrottle.delayFor(ip);
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    return null;
  }

  Response signedIn(Request request, int id) {
    final user = AppUser.fromRow(db.select(
        'SELECT id, username, role, must_change_password, maintenance FROM users WHERE id = ?;',
        [id]).first);
    final token = sessions.createSession(user, ip: clientIp(request), userAgent: request.headers['user-agent']);
    sec.audit(request, 'LOGIN_SUCCESS', actor: user.username);
    return Response.ok(jsonEncode({'token': token, 'user': user.toJson()}), headers: _json);
  }

  // POST /api/login  { "username": "...", "password": "..." }
  router.post('/login', (Request request) async {
    final body = jsonDecode(await request.readAsString()) as Map;
    final username = (body['username'] as String? ?? '').trim();
    final password = body['password'] as String? ?? '';
    final now = DateTime.now().toUtc();

    final throttled = await throttle(request);
    if (throttled != null) return throttled;

    final attempt = db.select(
        'SELECT failed_count, last_failed_at, locked_until FROM login_attempts WHERE username = ?;',
        [username]);
    final lockedUntil = attempt.isEmpty
        ? null
        : DateTime.tryParse('${attempt.first['locked_until'] ?? ''}Z');
    if (lockedUntil != null && lockedUntil.isAfter(now)) {
      audit(username, 'LOCKED');
      return locked(lockedUntil);
    }

    final rows = db.select(
      'SELECT id, username, role, password_hash, must_change_password, disabled, totp_enabled FROM users WHERE username = ?;',
      [username],
    );
    // PBKDF2 runs on a background isolate, so other devices' requests
    // are answered while this password is being checked.
    final bool loginOk;
    if (rows.isEmpty) {
      await Passwords.verifyAsync(password, dummyHash ??= await Passwords.hashAsync('dummy-password'));
      loginOk = false;
    } else {
      loginOk = await Passwords.verifyAsync(password, rows.first['password_hash'] as String);
    }

    if (!loginOk) return failed(request, username);

    // 1.12.0: Admin can disable an account (right password, no entry).
    if (rows.first['disabled'] == 1) {
      audit(username, 'DISABLED');
      sec.audit(request, 'LOGIN_DISABLED', actor: username, outcome: 'denied');
      return apiError(403, 'account_disabled', 'This account is disabled - ask the Admin');
    }

    final row = rows.first;
    final id = row['id'] as int;
    // Upgrade old fixed-salt hashes (incl. accounts migrated from
    // Access) to the per-user salted format now that we know the
    // password.
    if (Passwords.needsRehash(row['password_hash'] as String)) {
      final hash = await Passwords.hashAsync(password);
      db.execute('UPDATE users SET password_hash = ? WHERE id = ?;', [hash, id]);
    }
    // Anyone still using the published default password must pick a
    // new one, including on databases created before this rule.
    if (password == AppDatabase.defaultAdminPassword) {
      db.execute('UPDATE users SET must_change_password = 1 WHERE id = ?;', [id]);
    }

    // 1.30.0: two-step sign-in. The password was right; the session is
    // made only after the authenticator code (or a recovery code).
    if (row['totp_enabled'] == 1) {
      final challenge = const Uuid().v4();
      db.execute('INSERT INTO login_challenges (id, user_id, ip, user_agent) VALUES (?, ?, ?, ?);',
          [SessionStore.hashToken(challenge), id, clientIp(request), request.headers['user-agent']]);
      audit(username, 'PASSWORD_OK_2FA');
      return Response.ok(jsonEncode({'twoFactorRequired': true, 'challenge': challenge}), headers: _json);
    }

    audit(username, 'SUCCESS');
    db.execute('DELETE FROM login_attempts WHERE username = ?;', [username]);
    return signedIn(request, id);
  });

  // POST /api/login/2fa  { challenge, code } or { challenge, recoveryCode }
  router.post('/login/2fa', (Request request) async {
    final throttled = await throttle(request);
    if (throttled != null) return throttled;
    final body = jsonDecode(await request.readAsString()) as Map;
    final key = SessionStore.hashToken('${body['challenge'] ?? ''}');
    final ch = db.select('''
      SELECT c.user_id, c.attempts, u.username, u.totp_secret, u.totp_last_step, u.disabled
      FROM login_challenges c JOIN users u ON u.id = c.user_id
      WHERE c.id = ? AND c.created_at >= datetime('now', '-5 minutes');
    ''', [key]).firstOrNull;
    if (ch == null) return apiError(401, 'two_factor_challenge_expired', 'The sign-in took too long. Sign in again.');
    final username = ch['username'] as String;
    final id = ch['user_id'] as int;
    if (ch['disabled'] == 1) return apiError(403, 'account_disabled', 'This account is disabled - ask the Admin');
    final now = DateTime.now().toUtc();
    final lockRow = db.select('SELECT locked_until FROM login_attempts WHERE username = ?;', [username]).firstOrNull;
    final lockedUntil = DateTime.tryParse('${lockRow?['locked_until'] ?? ''}Z');
    if (lockedUntil != null && lockedUntil.isAfter(now)) return locked(lockedUntil);

    var ok = false;
    var how = 'totp';
    final code = '${body['code'] ?? ''}';
    final recovery = '${body['recoveryCode'] ?? ''}';
    if (recovery.isNotEmpty) {
      how = 'recovery';
      final r = db.select('SELECT id FROM user_recovery_codes WHERE user_id = ? AND code_hash = ? AND used_at IS NULL;',
          [id, Totp.hashRecovery(recovery)]).firstOrNull;
      if (r != null) {
        db.execute("UPDATE user_recovery_codes SET used_at = datetime('now') WHERE id = ?;", [r['id']]);
        ok = true;
      }
    } else if (ch['totp_secret'] != null) {
      try {
        final secret = sec.open(ch['totp_secret'] as String);
        final step = Totp.match(secret, code, lastUsedStep: ch['totp_last_step'] as int?);
        if (step != null) {
          db.execute('UPDATE users SET totp_last_step = ? WHERE id = ?;', [step, id]);
          ok = true;
        }
      } on CryptoException catch (e) {
        sec.audit(request, 'TOTP_KEY_ERROR', actor: username, outcome: 'failed', detail: {'error': e.code});
      }
    }
    if (!ok) {
      db.execute('UPDATE login_challenges SET attempts = attempts + 1 WHERE id = ?;', [key]);
      // Five wrong codes end this sign-in; start again with the password.
      if ((ch['attempts'] as int) + 1 >= 5) db.execute('DELETE FROM login_challenges WHERE id = ?;', [key]);
      return failed(request, username, code: 'two_factor_invalid', message: 'The code is wrong or expired');
    }
    db.execute('DELETE FROM login_challenges WHERE id = ?;', [key]);
    db.execute('DELETE FROM login_attempts WHERE username = ?;', [username]);
    audit(username, 'SUCCESS');
    if (how == 'recovery') {
      final left = db.select('SELECT COUNT(*) AS n FROM user_recovery_codes WHERE user_id = ? AND used_at IS NULL;', [id]).first['n'];
      sec.audit(request, 'RECOVERY_CODE_USED', actor: username, detail: {'left': left});
    }
    return signedIn(request, id);
  });

  // GET /api/me — who am I? Used by the app on startup to restore the
  // signed-in user (and their role) from a saved token.
  router.get('/me', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    return Response.ok(jsonEncode(user.toJson()), headers: _json);
  });

  // POST /api/logout
  router.post('/logout', (Request request) async {
    final token = bearerToken(request);
    if (token != null) {
      if (request.context['user'] != null) sec.audit(request, 'LOGOUT');
      sessions.revoke(token);
    }
    return Response.ok('{"ok":true}', headers: _json);
  });

  return router;
}
