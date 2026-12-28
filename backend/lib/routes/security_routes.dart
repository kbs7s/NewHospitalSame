import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../db.dart';
import '../models/user.dart';
import '../security/audit_chain.dart';
import '../security/crypto_box.dart';
import '../security/security.dart';
import '../security/totp.dart';
import '../utils/notify.dart';
import '../utils/passwords.dart';
import '../utils/sessions.dart';
import '../version.dart';
import '../utils/local_ca.dart' show tlsInfo;
import '../app.dart' show cloudOf;

const _json = {'content-type': 'application/json'};

/// 1.30.0: `/api/security/*`.
///
/// Everyone (their own account):
///   GET    /me                      2FA on?, recovery codes left, my devices, break-glass
///   POST   /step-up                 { password, code? }  re-enter to unlock dangerous actions for a few minutes
///   POST   /2fa/setup               new secret + otpauth link (QR)          [step-up]
///   POST   /2fa/enable              { code } → turns 2FA on, returns 10 recovery codes [step-up]
///   POST   /2fa/disable                                                     [step-up]
///   POST   /2fa/recovery-codes      new recovery codes (old ones stop working) [step-up]
///   GET    /sessions                my devices
///   DELETE /sessions/:id            sign out one of my devices (Admin: anyone's)
///   POST   /break-glass             { reason, pid? }  30 minutes of emergency read access to patient records
///   DELETE /break-glass             end it
///
/// Admin (Security Center):
///   GET    /status                  every protection with its real state
///   GET/PUT /settings               the policy                              [PUT: step-up]
///   POST   /lockdown                { on, reason, signOutOthers }          [step-up]
///   GET    /sessions?all=1          everyone's devices
///   POST   /sessions/revoke-all     sign out everyone except me             [step-up]
///   POST   /users/:id/2fa/reset     a user lost their phone                  [step-up]
///   GET    /audit                   the security log (?action=&actor=&limit=&offset=)
///   GET    /audit/verify            recompute the hash chain
///   GET    /audit/export            the whole log as JSON                    [step-up]
///   GET    /keys                    the backup keyring (ids and dates, never the keys)
///   POST   /keys/rotate | /keys/export | /keys/import { text }               [step-up]
///   POST   /backup-test             restore test of the newest backup (changes nothing)
Router securityRoutes(Security sec) {
  final db = sec.appDb.db;
  final appDb = sec.appDb;
  final router = Router();

  AppUser? me(Request r) => r.context['user'] as AppUser?;
  Response ok(Object? body, [int status = 200]) => Response(status, body: jsonEncode(body), headers: _json);
  Future<Map> body(Request r) async {
    final t = await r.readAsString();
    if (t.trim().isEmpty) return {};
    final v = jsonDecode(t);
    return v is Map ? v : {};
  }

  Response? adminOnly(Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    if (u.role != 'Admin' || u.preview) return forbidden();
    return null;
  }

  int recoveryLeft(int userId) =>
      db.select('SELECT COUNT(*) AS n FROM user_recovery_codes WHERE user_id = ? AND used_at IS NULL;', [userId]).first['n'] as int;

  List<String> newRecoveryCodes(int userId) {
    final codes = Totp.recoveryCodes();
    db.execute('DELETE FROM user_recovery_codes WHERE user_id = ?;', [userId]);
    for (final c in codes) {
      db.execute('INSERT INTO user_recovery_codes (user_id, code_hash) VALUES (?, ?);', [userId, Totp.hashRecovery(c)]);
    }
    return codes;
  }

  // ---- own account -------------------------------------------------

  router.get('/me', (Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    final s = Security.sessionOf(r)!;
    final row = db.select('SELECT totp_enabled, totp_enabled_at FROM users WHERE id = ?;', [u.id]).first;
    return ok({
      'twoFactor': row['totp_enabled'] == 1,
      'twoFactorSince': row['totp_enabled_at'],
      'recoveryCodesLeft': recoveryLeft(u.id),
      'twoFactorRequired': u.role == 'Admin' && sec.policy.boolOf('require2faAdmin'),
      'breakGlassUntil': s.breakGlassActive ? s.breakGlassUntil!.toIso8601String() : null,
      'breakGlassAllowed': _breakGlassRoles.contains(u.role),
      'stepUpMinutes': sec.policy.intOf('stepUpMinutes'),
      'passwordMinLength': sec.policy.intOf('passwordMinLength'),
      'lockdown': sec.policy.lockdown,
      'sessions': sec.sessions.list(userId: u.id, currentToken: bearerToken(r)),
    });
  });

  router.post('/step-up', (Request r) async {
    final u = me(r);
    if (u == null) return unauthorized();
    final b = await body(r);
    final ip = clientIp(r);
    if (ip != null) {
      final wait = sec.loginThrottle.blockedFor(ip, sec.policy.intOf('loginIpMaxFailures'));
      if (wait != null) {
        return apiError(429, 'ip_throttled', 'Too many failed tries from this device', {'minutes': (wait.inSeconds / 60).ceil()});
      }
    }
    final row = db.select('SELECT password_hash, totp_enabled, totp_secret, totp_last_step FROM users WHERE id = ?;', [u.id]).first;
    var good = await Passwords.verifyAsync('${b['password'] ?? ''}', row['password_hash'] as String);
    if (good && row['totp_enabled'] == 1) {
      good = false;
      final rc = '${b['recoveryCode'] ?? ''}';
      if (rc.isNotEmpty) {
        final hit = db.select('SELECT id FROM user_recovery_codes WHERE user_id = ? AND code_hash = ? AND used_at IS NULL;',
            [u.id, Totp.hashRecovery(rc)]).firstOrNull;
        if (hit != null) {
          db.execute("UPDATE user_recovery_codes SET used_at = datetime('now') WHERE id = ?;", [hit['id']]);
          good = true;
        }
      } else {
        try {
          final step = Totp.match(sec.open(row['totp_secret'] as String), '${b['code'] ?? ''}',
              lastUsedStep: row['totp_last_step'] as int?);
          if (step != null) {
            db.execute('UPDATE users SET totp_last_step = ? WHERE id = ?;', [step, u.id]);
            good = true;
          }
        } on CryptoException {
          good = false;
        }
      }
    }
    if (!good) {
      if (ip != null) sec.loginThrottle.fail(ip);
      sec.audit(r, 'STEP_UP', outcome: 'denied');
      return apiError(403, row['totp_enabled'] == 1 ? 'two_factor_invalid' : 'wrong_current',
          'The password or code is not right');
    }
    sec.sessions.markStepUp(bearerToken(r)!);
    sec.audit(r, 'STEP_UP');
    return ok({'ok': true, 'minutes': sec.policy.intOf('stepUpMinutes')});
  });

  router.post('/2fa/setup', (Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    if (u.preview) return forbidden();
    final secret = Totp.newSecret();
    // Saved now (sealed with the server key) but off until a code proves
    // the phone has it.
    db.execute('UPDATE users SET totp_secret = ?, totp_enabled = 0, totp_last_step = NULL WHERE id = ?;', [sec.seal(secret), u.id]);
    final issuer = (appDb.setting('hospital_name_en') ?? 'PatientFlow').trim();
    sec.audit(r, '2FA_SETUP_STARTED');
    return ok({'secret': secret, 'uri': Totp.uri(secret, u.username, issuer.isEmpty ? 'PatientFlow' : issuer)});
  });

  router.post('/2fa/enable', (Request r) async {
    final u = me(r);
    if (u == null) return unauthorized();
    final b = await body(r);
    final row = db.select('SELECT totp_secret FROM users WHERE id = ?;', [u.id]).first;
    if (row['totp_secret'] == null) return badRequest('Start the setup first', code: 'two_factor_not_started');
    final step = Totp.match(sec.open(row['totp_secret'] as String), '${b['code'] ?? ''}');
    if (step == null) {
      sec.audit(r, '2FA_ENABLE', outcome: 'denied');
      return apiError(400, 'two_factor_invalid', 'The code is wrong or expired');
    }
    db.execute("UPDATE users SET totp_enabled = 1, totp_last_step = ?, totp_enabled_at = datetime('now') WHERE id = ?;", [step, u.id]);
    final codes = newRecoveryCodes(u.id);
    // Other devices signed in before 2FA: sign them out.
    sec.sessions.revokeAllFor(u.id, exceptToken: bearerToken(r));
    sec.audit(r, '2FA_ENABLED');
    return ok({'ok': true, 'recoveryCodes': codes});
  });

  router.post('/2fa/disable', (Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    if (u.role == 'Admin' && sec.policy.boolOf('require2faAdmin')) {
      return badRequest('Two-step sign-in is required for Admin accounts', code: 'two_factor_required');
    }
    db.execute('UPDATE users SET totp_enabled = 0, totp_secret = NULL, totp_last_step = NULL, totp_enabled_at = NULL WHERE id = ?;', [u.id]);
    db.execute('DELETE FROM user_recovery_codes WHERE user_id = ?;', [u.id]);
    sec.audit(r, '2FA_DISABLED');
    return ok({'ok': true});
  });

  router.post('/2fa/recovery-codes', (Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    if (!sec.userHas2fa(u.id)) return badRequest('Two-step sign-in is off', code: 'two_factor_off');
    final codes = newRecoveryCodes(u.id);
    sec.audit(r, 'RECOVERY_CODES_RENEWED');
    return ok({'recoveryCodes': codes});
  });

  router.get('/sessions', (Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    final all = r.url.queryParameters['all'] == '1';
    if (all && (u.role != 'Admin' || u.preview)) return forbidden();
    return ok(sec.sessions.list(userId: all ? null : u.id, currentToken: bearerToken(r), hideMaintenance: !u.maintenance));
  });

  router.delete('/sessions/<id>', (Request r, String id) {
    final u = me(r);
    if (u == null) return unauthorized();
    final admin = u.role == 'Admin' && !u.preview;
    final done = sec.sessions.revokeById(int.tryParse(id) ?? -1, userId: admin ? null : u.id, keepMaintenance: !u.maintenance);
    if (!done) return notFound('No such session', code: 'session_not_found');
    sec.audit(r, 'SESSION_REVOKED', target: 'session:$id');
    return ok({'ok': true});
  });

  router.post('/sessions/revoke-all', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final n = sec.sessions.revokeEveryone(exceptToken: bearerToken(r));
    sec.audit(r, 'SESSIONS_REVOKED_ALL', detail: {'count': n});
    return ok({'ok': true, 'signedOut': n});
  });

  // ---- break-glass -------------------------------------------------

  router.post('/break-glass', (Request r) async {
    final u = me(r);
    if (u == null) return unauthorized();
    if (u.preview || !_breakGlassRoles.contains(u.role)) {
      return apiError(403, 'break_glass_not_allowed', 'Emergency access is not available for this account');
    }
    final b = await body(r);
    final reason = '${b['reason'] ?? ''}'.trim();
    if (reason.length < 10 || reason.length > 500) {
      return badRequest('Write why you need emergency access (10 to 500 characters)', code: 'break_glass_reason_required');
    }
    final pid = '${b['pid'] ?? ''}'.trim();
    sec.sessions.setBreakGlass(bearerToken(r)!, breakGlassLength, reason);
    sec.audit(r, 'BREAK_GLASS_START', target: pid.isEmpty ? null : 'patient:$pid', detail: {'reason': reason, 'minutes': breakGlassLength.inMinutes});
    notifyRoles(db, 'security_alert', actor: u.username, pid: pid.isEmpty ? null : pid,
        ref: 'bg:${u.id}:${DateTime.now().millisecondsSinceEpoch}', params: {'event': 'break_glass', 'reason': reason});
    return ok({'ok': true, 'until': DateTime.now().toUtc().add(breakGlassLength).toIso8601String()});
  });

  router.delete('/break-glass', (Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    sec.sessions.setBreakGlass(bearerToken(r)!, null, null);
    sec.audit(r, 'BREAK_GLASS_END');
    return ok({'ok': true});
  });

  // ---- Admin: Security Center --------------------------------------

  router.get('/status', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    return ok(securityStatus(sec, r));
  });

  router.get('/settings', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    return ok(sec.policy.toJson());
  });

  router.put('/settings', (Request r) async {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final b = await body(r);
    final before = sec.policy.toJson();
    final err = sec.policy.update(b);
    if (err != null) return badRequest(err, code: 'invalid_input');
    sec.applySessionPolicy();
    final after = sec.policy.toJson();
    sec.audit(r, 'SECURITY_SETTINGS', detail: {
      for (final k in after.keys)
        if ('${before[k]}' != '${after[k]}') k: {'from': before[k], 'to': after[k]}
    });
    return ok(after);
  });

  router.post('/lockdown', (Request r) async {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final b = await body(r);
    if (b['on'] == true) {
      final reason = '${b['reason'] ?? ''}'.trim();
      if (reason.length < 5) return badRequest('Write the reason for the lockdown', code: 'invalid_input');
      sec.startLockdown(r, reason, signOutOthers: b['signOutOthers'] == true);
    } else {
      sec.endLockdown(r);
    }
    return ok({'lockdown': sec.policy.lockdown});
  });

  router.post('/users/<id>/2fa/reset', (Request r, String id) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final uid = int.tryParse(id) ?? -1;
    final u = db.select('SELECT username FROM users WHERE id = ?${me(r)!.maintenance ? '' : ' AND maintenance = 0'};', [uid]).firstOrNull;
    if (u == null) return notFound('User not found', code: 'user_not_found');
    db.execute('UPDATE users SET totp_enabled = 0, totp_secret = NULL, totp_last_step = NULL, totp_enabled_at = NULL WHERE id = ?;', [uid]);
    db.execute('DELETE FROM user_recovery_codes WHERE user_id = ?;', [uid]);
    sec.sessions.revokeAllFor(uid);
    sec.audit(r, '2FA_RESET_BY_ADMIN', target: 'user:${u['username']}');
    return ok({'ok': true});
  });

  router.get('/audit', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final q = r.url.queryParameters;
    return ok(SecurityAudit.list(db,
        action: q['action'], actor: q['actor'], limit: int.tryParse(q['limit'] ?? '') ?? 200, offset: int.tryParse(q['offset'] ?? '') ?? 0));
  });

  router.get('/audit/verify', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final v = SecurityAudit.verify(db);
    appDb.putSetting('sec_last_audit_verify', jsonEncode({...v, 'at': DateTime.now().toUtc().toIso8601String()}));
    if (v['ok'] != true) {
      notifyRoles(db, 'security_alert', ref: 'audit-broken:${v['brokenAt']}', params: {'event': 'audit_broken', 'reason': '${v['reason']} at ${v['brokenAt']}'});
    }
    sec.audit(r, 'AUDIT_VERIFIED', outcome: v['ok'] == true ? 'ok' : 'failed', detail: {'count': v['count'], 'brokenAt': v['brokenAt']});
    return ok(v);
  });

  router.get('/audit/export', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    sec.audit(r, 'AUDIT_EXPORTED');
    final rows = db.select('SELECT * FROM security_audit ORDER BY id;');
    return Response.ok(
        const JsonEncoder.withIndent(' ').convert({
          'server': serverVersion,
          'exportedAt': DateTime.now().toUtc().toIso8601String(),
          'verify': SecurityAudit.verify(db),
          'rows': [for (final x in rows) Map<String, Object?>.from(x)],
        }),
        headers: {..._json, 'content-disposition': 'attachment; filename="security-audit.json"'});
  });

  router.get('/keys', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    return ok({'current': sec.keyring.currentId, 'keys': sec.keyring.describe(), 'exported': sec.keyring.currentExported});
  });

  router.post('/keys/rotate', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final id = sec.keyring.rotate();
    sec.audit(r, 'KEY_ROTATED', target: id);
    return ok({'current': id, 'keys': sec.keyring.describe()});
  });

  router.post('/keys/export', (Request r) {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final text = sec.keyring.export();
    sec.audit(r, 'KEYRING_EXPORTED');
    return Response.ok(text, headers: {..._json, 'content-disposition': 'attachment; filename="patientflow-keyring.json"'});
  });

  router.post('/keys/import', (Request r) async {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    final b = await body(r);
    try {
      final added = sec.keyring.import('${b['text'] ?? ''}');
      sec.audit(r, 'KEYRING_IMPORTED', detail: {'added': added});
      return ok({'added': added, 'keys': sec.keyring.describe()});
    } on FormatException catch (e) {
      return badRequest(e.message, code: 'invalid_input');
    }
  });

  router.post('/backup-test', (Request r) async {
    final denied = adminOnly(r);
    if (denied != null) return denied;
    try {
      final res = await appDb.restoreTest();
      sec.audit(r, 'RESTORE_TEST', target: '${res['name']}', outcome: res['ok'] == true ? 'ok' : 'failed', detail: {'ms': res['ms']});
      return ok(res);
    } on BackupException catch (e) {
      return badRequest(e.message, code: e.code);
    }
  });

  return router;
}

/// Roles that can open break-glass: clinical staff. Not Display (a TV
/// board), Writer (letters), Admin (already sees everything).
const _breakGlassRoles = {
  'Nurse', 'Doctor', 'ResidentDoctor', 'Lab', 'Radiology', 'Theatre', 'Pharmacist', 'Reception', 'RoomManager',
};
const breakGlassLength = Duration(minutes: 30);

/// 1.31.0: the Firebase add-on in the Security Center.
List<Map<String, Object?>> cloudItems(Security sec) {
  final cloud = cloudOf[sec.appDb];
  if (cloud == null) return const [];
  final o = cloud.offsiteStatus;
  final last = o['lastUpload'] as Map?;
  final err = o['lastError'] as Map?;
  final lastAt = DateTime.tryParse('${last?['at'] ?? ''}');
  final String status;
  final String detail;
  if (o['configured'] != true || o['enabled'] != true) {
    status = 'not_configured';
    detail = 'No copy outside the hospital: a fire, theft or ransomware on the server PC can take the backups too. Set up Firebase (Admin tools → Firebase).';
  } else if (err != null) {
    status = 'vulnerable';
    detail = 'The last off-site copy FAILED: ${err['error']}';
  } else if (lastAt == null) {
    status = 'not_tested';
    detail = 'Turned on; no copy sent yet. Press "Copy now" in Firebase settings.';
  } else if (DateTime.now().toUtc().difference(lastAt) > const Duration(hours: 50)) {
    status = 'warning';
    detail = 'The newest off-site copy is from ${last!['at']} (older than 2 days).';
  } else {
    status = 'protected';
    detail = 'Encrypted copies in Firebase Storage: ${o['copies']}. Newest: ${last!['uploaded']} at ${last['at']}. Waiting: ${o['pending']}.';
  }
  final pushOn = cloud.settings['pushEnabled'] == true && cloud.account != null;
  final devices = sec.appDb.db.select('SELECT COUNT(*) AS n FROM push_devices;').first['n'];
  return [
    {'id': 'offsite_backup', 'status': status, 'detail': detail},
    {
      'id': 'push',
      'status': pushOn ? 'protected' : 'not_configured',
      'detail': pushOn
          ? 'Phone/browser alerts on; $devices device(s). Alerts carry only the kind ("New lab result"), never a patient\'s name or details.'
          : 'Phone/browser alerts are off.',
    },
  ];
}

/// Every protection with its real state, read from the running server.
/// Status: `protected`, `warning`, `vulnerable`, `not_configured`, `not_tested`.
Map<String, Object?> securityStatus(Security sec, Request r) {
  final db = sec.appDb.db;
  final appDb = sec.appDb;
  final p = sec.policy;
  int n(String sql, [List<Object?> a = const []]) => db.select(sql, a).first.values.first as int;
  Map<String, Object?> item(String id, String status, String detail, [Map<String, Object?> data = const {}]) =>
      {'id': id, 'status': status, 'detail': detail, ...data};

  final https = r.requestedUri.scheme == 'https';
  final admins = n("SELECT COUNT(*) FROM users WHERE role = 'Admin' AND COALESCE(disabled, 0) = 0;");
  final admins2fa = n("SELECT COUNT(*) FROM users WHERE role = 'Admin' AND COALESCE(disabled, 0) = 0 AND totp_enabled = 1;");
  final users2fa = n('SELECT COUNT(*) FROM users WHERE totp_enabled = 1 AND COALESCE(disabled, 0) = 0;');
  final usersAll = n('SELECT COUNT(*) FROM users WHERE COALESCE(disabled, 0) = 0;');
  final mustChange = n('SELECT COUNT(*) FROM users WHERE must_change_password = 1 AND COALESCE(disabled, 0) = 0;');
  final backup = appDb.backupStatus();
  final backups = appDb.listBackups();
  final newest = backups.isEmpty ? null : backups.first;
  final verifyRaw = appDb.setting('sec_last_audit_verify');
  final verify = verifyRaw == null ? null : jsonDecode(verifyRaw) as Map;
  final testRaw = appDb.setting('last_restore_test');
  final rtest = testRaw == null ? null : jsonDecode(testRaw) as Map;
  final testAge = rtest == null ? null : DateTime.now().toUtc().difference(DateTime.parse(rtest['at'] as String));
  final ld = p.lockdown;
  final failed24 = n("SELECT COUNT(*) FROM security_audit WHERE action = 'LOGIN_FAILED' AND at >= ?;",
      [DateTime.now().toUtc().subtract(const Duration(days: 1)).toIso8601String()]);
  final bg = n("SELECT COUNT(*) FROM sessions WHERE break_glass_until > datetime('now');");

  return {
    'version': serverVersion,
    'checkedAt': DateTime.now().toUtc().toIso8601String(),
    'lockdown': ld,
    'counts': {'failedSignIns24h': failed24, 'breakGlassActive': bg, 'auditRows': n('SELECT COUNT(*) FROM security_audit;')},
    'items': [
      item('transport', https ? 'protected' : 'warning',
          https
              ? 'This device uses HTTPS; browsers are told to keep using it (HSTS).'
              : tlsInfo != null
                  ? 'HTTPS is ready on port ${tlsInfo!.httpsPort} with the hospital certificate, but THIS device still uses plain HTTP. On each device, trust the hospital certificate once (page /secure.html), then use https://…:${tlsInfo!.httpsPort}.'
                  : 'Plain HTTP: anyone on the same network can read the traffic. HTTPS is off (start the server without --https-port 0, or with --cert).'),
      item('sessions', sec.sessions.plainTokenCount == 0 ? 'protected' : 'vulnerable',
          'Tokens stored only as SHA-256; ${p.intOf('sessionIdleHours')} h idle and ${p.intOf('sessionAbsoluteHours')} h absolute limit; each device listed and can be signed out.',
          {'plainTokens': sec.sessions.plainTokenCount, 'active': n("SELECT COUNT(*) FROM sessions;")}),
      item('two_factor', admins2fa == admins && admins > 0 ? (p.boolOf('require2faAdmin') ? 'protected' : 'warning') : (admins2fa == 0 ? 'not_configured' : 'warning'),
          '$admins2fa of $admins Admin accounts and $users2fa of $usersAll accounts use two-step sign-in.${p.boolOf('require2faAdmin') ? ' Required for Admin.' : ' Not yet required for Admin.'}',
          {'admins': admins, 'admins2fa': admins2fa, 'users2fa': users2fa, 'users': usersAll}),
      item('passwords', mustChange == 0 && p.intOf('passwordMinLength') >= 8 ? 'protected' : 'warning',
          'PBKDF2-SHA256, 100,000 rounds, per-user salt; new passwords at least ${p.intOf('passwordMinLength')} characters.${mustChange > 0 ? ' $mustChange account(s) still have a default or reset password.' : ''}'),
      item('brute_force', 'protected',
          '5 wrong passwords lock that username for 15 minutes (never for good); ${p.intOf('loginIpMaxFailures')} failures from one device block it for 15 minutes, with a growing delay. $failed24 failed sign-ins in the last 24 h.'),
      item('rate_limit', 'protected', '${p.intOf('rateUserPerMinute')} requests/minute per account, ${p.intOf('rateIpPerMinute')} per device address; then 429.'),
      item('step_up', 'protected', 'Restore, accounts and roles, patient delete, refunds, security settings, keys and lockdown need the password again (within ${p.intOf('stepUpMinutes')} minutes).'),
      item('idempotency', p.boolOf('requireIdempotencyMoney') ? 'protected' : 'warning',
          p.boolOf('requireIdempotencyMoney')
              ? 'Money requests from the browser carry a one-time key; a repeated or replayed request is answered from the first result and not run twice.'
              : 'Money requests without a key are accepted: a double-click or replay can run twice.'),
      item('headers', 'protected', 'Content-Security-Policy, nosniff, frame and referrer rules, Permissions-Policy and no-store on every answer.'),
      item('cors', 'protected',
          p.allowedOrigins.isEmpty ? 'Only this server\'s own pages can call the API; changes from other web sites are refused.' : 'Own pages plus: ${p.allowedOrigins.join(', ')}.'),
      item('backup_encryption',
          !p.boolOf('backupEncryption') ? 'vulnerable' : (sec.keyring.currentExported ? 'protected' : 'warning'),
          !p.boolOf('backupEncryption')
              ? 'New backups are NOT encrypted.'
              : sec.keyring.currentExported
                  ? 'New backups are encrypted (AES-256-CTR + HMAC-SHA256) with key ${sec.keyring.currentId}; the key is saved outside this PC.'
                  : 'New backups are encrypted with key ${sec.keyring.currentId}, but the key has not been exported yet: if this PC is lost, the backups cannot be opened. Export it now.',
          {'keyId': sec.keyring.currentId, 'keyExported': sec.keyring.currentExported}),
      item('backups', backup['failed'] == true ? 'vulnerable' : (backup['stale'] == true || appDb.autoBackupHours <= 0 ? 'warning' : 'protected'),
          backup['failed'] == true
              ? 'The last backup FAILED: ${backup['lastError']}'
              : newest == null
                  ? 'No backup yet.'
                  : 'Newest: ${newest['name']} (${newest['encrypted'] == true ? 'encrypted' : 'not encrypted'}, ${newest['verified'] == true ? 'checked' : 'not checked'}). ${appDb.autoBackupHours > 0 ? 'Every ${appDb.autoBackupHours} h' : 'Automatic backups are OFF'}, keep ${appDb.keepBackups}.',
          {'lastSuccessAt': backup['lastSuccessAt'], 'count': backups.length}),
      item('restore_test',
          rtest == null ? 'not_tested' : (rtest['ok'] != true ? 'vulnerable' : (testAge! > const Duration(days: 31) ? 'warning' : 'protected')),
          rtest == null
              ? 'No restore test yet. Run one: it changes nothing.'
              : rtest['ok'] == true
                  ? 'Last test ${rtest['at']}: ${rtest['name']} opened in ${rtest['ms']} ms (${rtest['patients']} patients).'
                  : 'Last test FAILED: ${rtest['error']}',
          {'lastTest': rtest}),
      item('audit_log', verify == null ? 'not_tested' : (verify['ok'] == true ? 'protected' : 'vulnerable'),
          verify == null
              ? 'Hash-chained and append-only. Not verified yet.'
              : verify['ok'] == true
                  ? 'Chain verified at ${verify['at']}: ${verify['count']} rows intact.'
                  : 'TAMPERING FOUND at row ${verify['brokenAt']} (${verify['reason']}).',
          {'lastVerify': verify}),
      item('lockdown', ld == null ? 'protected' : 'warning',
          ld == null ? 'Ready. Not active.' : 'ACTIVE since ${ld['at']} by ${ld['by']}: ${ld['reason']}'),
      item('break_glass', 'protected', 'Emergency access to patient records with a written reason, 30 minutes, every record opened is logged; Admin is told. Active now: $bg.'),
      ...cloudItems(sec),
      item('ai', 'not_applicable', 'The program uses no AI service: no AI cost abuse or prompt injection is possible.'),
      item('dependencies', 'warning', 'Checked for 1.30.0: all current except the SQLite package (2.9.4; 3.x needs compatibility testing). Dependabot watches for updates.'),
    ],
  };
}
