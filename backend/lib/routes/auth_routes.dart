import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/passwords.dart';
import '../utils/sessions.dart';
import '../utils/notify.dart';

const _json = {'content-type': 'application/json'};

/// After this many wrong passwords in a row for one username, sign-in
/// for that username is refused for [lockoutDuration].
const maxFailedLogins = 5;
const lockoutDuration = Duration(minutes: 15);

Router authRoutes(Database db, SessionStore sessions) {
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

  // POST /api/login  { "username": "...", "password": "..." }
  router.post('/login', (Request request) async {
    final body = jsonDecode(await request.readAsString()) as Map;
    final username = (body['username'] as String? ?? '').trim();
    final password = body['password'] as String? ?? '';
    final now = DateTime.now().toUtc();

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
      'SELECT id, username, role, password_hash, must_change_password, disabled FROM users WHERE username = ?;',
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

    if (!loginOk) {
      audit(username, 'FAILED');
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
        notifyRoles(db, 'account_locked', ref: 'lock:$username:${sqliteUtc(lockUntil)}', params: {'username': username});
        return locked(lockUntil);
      }
      return apiError(401, 'invalid_credentials', 'Invalid username or password');
    }

    // 1.12.0: Admin can disable an account (right password, no entry).
    if (rows.first['disabled'] == 1) {
      audit(username, 'DISABLED');
      return apiError(403, 'account_disabled', 'This account is disabled - ask the Admin');
    }
    audit(username, 'SUCCESS');
    db.execute('DELETE FROM login_attempts WHERE username = ?;', [username]);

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

    final user = AppUser.fromRow(db.select(
        'SELECT id, username, role, must_change_password FROM users WHERE id = ?;',
        [id]).first);
    final token = sessions.createSession(user);

    return Response.ok(jsonEncode({'token': token, 'user': user.toJson()}), headers: _json);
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
    if (token != null) sessions.revoke(token);
    return Response.ok('{"ok":true}', headers: _json);
  });

  return router;
}
