import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../models/user.dart';
import '../utils/notify.dart';
import '../utils/server_log.dart';
import '../utils/sessions.dart';
import 'audit_chain.dart';
import 'crypto_box.dart';

/// 1.30.0: the security settings Admin can change (Security Center),
/// kept in `app_settings` as `sec_<name>`.
class SecurityPolicy {
  final AppDatabase appDb;
  SecurityPolicy(this.appDb);

  static const defaults = <String, Object>{
    'sessionIdleHours': 12,
    'sessionAbsoluteHours': 72,
    'stepUpMinutes': 5,
    'require2faAdmin': false,
    'rateUserPerMinute': 1800,
    'rateIpPerMinute': 3600,
    'loginIpMaxFailures': 20,
    'requireIdempotencyMoney': true,
    'backupEncryption': true,
    'allowedOrigins': <String>[],
    'passwordMinLength': 8,
  };

  static const _ranges = <String, (int, int)>{
    'sessionIdleHours': (1, 24),
    'sessionAbsoluteHours': (8, 720),
    'stepUpMinutes': (1, 30),
    'rateUserPerMinute': (120, 100000),
    'rateIpPerMinute': (120, 100000),
    'loginIpMaxFailures': (5, 200),
    'passwordMinLength': (4, 64),
  };

  final _cache = <String, Object>{};

  /// The shortest password allowed for new passwords (read by the user
  /// routes, which only have the database).
  static int passwordMinLengthOf(Database db) {
    final raw = db.select("SELECT value FROM app_settings WHERE key = 'sec_passwordMinLength';").firstOrNull?['value'];
    return int.tryParse('${raw ?? ''}') ?? defaults['passwordMinLength'] as int;
  }

  /// A 400 answer if [password] is too short, else null.
  static Response? checkPassword(Database db, String password, {String code = 'password_too_short'}) {
    final min = passwordMinLengthOf(db);
    if (password.trim().length >= min) return null;
    return Response(400,
        body: jsonEncode({'error': 'The password must be at least $min characters', 'code': code, 'params': {'min': min}}),
        headers: {'content-type': 'application/json'});
  }

  Object get(String name) => _cache[name] ??= () {
        final raw = appDb.setting('sec_$name');
        if (raw == null) return defaults[name]!;
        try {
          final v = jsonDecode(raw);
          if (name == 'allowedOrigins') return [for (final o in v as List) '$o'];
          return v as Object;
        } catch (_) {
          return defaults[name]!;
        }
      }();

  void clearCache() => _cache.clear();

  int intOf(String name) => get(name) as int;
  bool boolOf(String name) => get(name) as bool;
  List<String> get allowedOrigins => (get('allowedOrigins') as List).cast<String>();

  Map<String, Object> toJson() => {for (final k in defaults.keys) k: get(k)};

  /// Checks and saves [changes]; returns an error text or null.
  String? update(Map changes) {
    final clean = <String, Object>{};
    for (final e in changes.entries) {
      final k = '${e.key}';
      if (!defaults.containsKey(k)) return 'Unknown setting $k';
      final d = defaults[k]!;
      final v = e.value;
      if (d is bool) {
        if (v is! bool) return '$k must be true or false';
        clean[k] = v;
      } else if (d is int) {
        if (v is! int) return '$k must be a whole number';
        final (lo, hi) = _ranges[k]!;
        if (v < lo || v > hi) return '$k must be between $lo and $hi';
        clean[k] = v;
      } else {
        if (v is! List) return '$k must be a list';
        final list = <String>[];
        for (final o in v) {
          final u = Uri.tryParse('$o'.trim());
          if (u == null || !(u.scheme == 'http' || u.scheme == 'https') || u.host.isEmpty || u.path.isNotEmpty && u.path != '/') {
            return 'Not an origin: $o (use e.g. https://192.168.1.10:8443)';
          }
          list.add(u.origin);
        }
        clean[k] = list;
      }
    }
    for (final e in clean.entries) {
      appDb.putSetting('sec_${e.key}', jsonEncode(e.value));
      _cache[e.key] = e.value;
    }
    return null;
  }

  /// Emergency lockdown: `{on, by, at, reason}` or null.
  Map<String, Object?>? get lockdown {
    final raw = appDb.setting('sec_lockdown');
    if (raw == null) return null;
    final m = jsonDecode(raw) as Map<String, Object?>;
    return m['on'] == true ? m : null;
  }

  void setLockdown(Map<String, Object?>? value) => appDb.putSetting('sec_lockdown', value == null ? null : jsonEncode(value));
}

/// Failed sign-ins per device address, for a growing delay and a
/// temporary block (15 minutes). Accounts themselves are never locked
/// for good: an attacker cannot keep a doctor out of the system.
class LoginThrottle {
  final Duration window;
  final _fails = <String, List<DateTime>>{};
  /// The first step of the growing delay (tests set it to zero).
  Duration step = const Duration(milliseconds: 250);
  LoginThrottle({this.window = const Duration(minutes: 15)});

  List<DateTime> _recent(String ip) {
    final now = DateTime.now();
    final l = _fails[ip] ?? [];
    l.removeWhere((t) => now.difference(t) > window);
    if (l.isEmpty) _fails.remove(ip);
    return l;
  }

  int failures(String ip) => _recent(ip).length;

  /// Time left before [ip] may try again, or null.
  Duration? blockedFor(String ip, int max) {
    final l = _recent(ip);
    if (l.length < max) return null;
    return window - DateTime.now().difference(l.first);
  }

  /// 0 for the first 3 failures, then 0.25 s, 0.5 s, 1 s … up to 5 s.
  Duration delayFor(String ip) {
    final n = _recent(ip).length;
    if (n < 3) return Duration.zero;
    final ms = step.inMilliseconds * (1 << (n - 3).clamp(0, 5));
    return Duration(milliseconds: ms.clamp(0, 5000));
  }

  void fail(String ip) => (_fails[ip] ??= []).add(DateTime.now());
  void clear() => _fails.clear();
}

/// Requests per minute per key (fixed one-minute windows).
class RateLimiter {
  final _counts = <String, (int, int)>{};
  int _lastSweep = 0;

  /// Counts one request; returns seconds to wait if over [limit].
  int? hit(String key, int limit) {
    final minute = DateTime.now().millisecondsSinceEpoch ~/ 60000;
    if (minute != _lastSweep) {
      _counts.removeWhere((_, v) => v.$1 != minute);
      _lastSweep = minute;
    }
    final cur = _counts[key];
    final n = cur == null || cur.$1 != minute ? 1 : cur.$2 + 1;
    _counts[key] = (minute, n);
    if (n <= limit) return null;
    return 60 - (DateTime.now().millisecondsSinceEpoch ~/ 1000) % 60;
  }

  void clear() => _counts.clear();
}

/// The security layer of one server: policy, keys, throttles and the
/// middleware that enforces them. Everything is checked on the server;
/// the browser only shows dialogs.
class Security {
  final AppDatabase appDb;
  final SessionStore sessions;
  final SecurityPolicy policy;
  final LoginThrottle loginThrottle = LoginThrottle();
  final RateLimiter limiter = RateLimiter();
  late final Keyring keyring;

  Security(this.appDb, this.sessions) : policy = SecurityPolicy(appDb) {
    SecurityAudit.ensureTable(appDb.db);
    _ensureTables();
    keyring = Keyring.open(appDb.dataPath(['keys', 'keyring.json']));
    applySessionPolicy();
    SecurityAudit.anchor(appDb.db);
  }

  /// After a restore: the restored database may lack the new columns.
  void reinit() {
    _ensureTables();
    policy.clearCache();
    applySessionPolicy();
  }

  void applySessionPolicy() {
    sessions.idleTimeout = Duration(hours: policy.intOf('sessionIdleHours'));
    sessions.absoluteLifetime = Duration(hours: policy.intOf('sessionAbsoluteHours'));
  }

  void _ensureTables() {
    final db = appDb.db;
    final cols = {for (final c in db.select('PRAGMA table_info(users);')) c['name']};
    for (final c in [
      ('totp_secret', 'TEXT'), ('totp_enabled', 'INTEGER NOT NULL DEFAULT 0'),
      ('totp_last_step', 'INTEGER'), ('totp_enabled_at', 'TEXT'),
    ]) {
      if (!cols.contains(c.$1)) db.execute('ALTER TABLE users ADD COLUMN ${c.$1} ${c.$2};');
    }
    db.execute('''
      CREATE TABLE IF NOT EXISTS user_recovery_codes (
        id INTEGER PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        code_hash TEXT NOT NULL,
        used_at TEXT
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS login_challenges (
        id TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        attempts INTEGER NOT NULL DEFAULT 0,
        ip TEXT,
        user_agent TEXT
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS idempotency_keys (
        user_id INTEGER NOT NULL,
        key TEXT NOT NULL,
        method TEXT NOT NULL,
        path TEXT NOT NULL,
        body_hash TEXT NOT NULL,
        status INTEGER NOT NULL,
        response TEXT,
        content_type TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        PRIMARY KEY (user_id, key)
      );
    ''');
    db.execute("DELETE FROM idempotency_keys WHERE created_at < datetime('now', '-1 day');");
    db.execute("DELETE FROM login_challenges WHERE created_at < datetime('now', '-1 hour');");
  }

  // ---- secrets -------------------------------------------------------

  String seal(String plain) => CryptoBox.sealText(plain, keyring.currentId, keyring.current);
  String open(String sealed) => CryptoBox.openText(sealed, keyring.keyFor);

  // ---- helpers -------------------------------------------------------

  static AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  static SessionInfo? sessionOf(Request r) => r.context['session'] as SessionInfo?;

  void audit(Request? r, String action, {String? actor, String? target, String outcome = 'ok', Map<String, Object?>? detail}) =>
      SecurityAudit.record(appDb.db, action,
          actor: actor ?? (r == null ? 'system' : userOf(r)?.username ?? 'anonymous'),
          ip: r == null ? null : clientIp(r),
          target: target,
          outcome: outcome,
          detail: detail);

  static Response _json(int status, Map<String, Object?> body, [Map<String, String> extra = const {}]) =>
      Response(status, body: jsonEncode(body), headers: {'content-type': 'application/json', ...extra});

  static bool _isRead(Request r) => const ['GET', 'HEAD', 'OPTIONS'].contains(r.method);

  bool userHas2fa(int userId) =>
      appDb.db.select('SELECT totp_enabled FROM users WHERE id = ?;', [userId]).firstOrNull?['totp_enabled'] == 1;

  // ---- 1. security headers ------------------------------------------

  /// Headers on every answer, API and web files alike.
  Middleware headers() => (inner) => (request) async {
        final res = await inner(request);
        final https = request.requestedUri.scheme == 'https';
        final api = request.url.path == 'api' || request.url.path.startsWith('api/');
        final ct = res.headers['content-type'] ?? '';
        final h = <String, String>{
          'x-content-type-options': 'nosniff',
          'referrer-policy': 'same-origin',
          'permissions-policy':
              'camera=(), microphone=(), geolocation=(), payment=(), usb=(), serial=(), bluetooth=(), clipboard-write=(self)',
          'cross-origin-opener-policy': 'same-origin',
          'x-permitted-cross-domain-policies': 'none',
          if (https) 'strict-transport-security': 'max-age=31536000',
        };
        if (!api) {
          final extra = [...policy.allowedOrigins, ...extraConnectHosts()].join(' ');
          h['content-security-policy'] = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
              "img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'${extra.isEmpty ? '' : ' $extra'}; "
              "frame-src 'self' blob: data:; object-src 'self' blob:; base-uri 'self'; form-action 'self'; "
              "frame-ancestors 'self'; worker-src 'self' blob:";
          h['x-frame-options'] = 'SAMEORIGIN';
        } else {
          if (ct.startsWith('application/json')) {
            h['content-security-policy'] = "default-src 'none'; frame-ancestors 'none'";
            h['x-frame-options'] = 'DENY';
          } else {
            h['x-frame-options'] = 'SAMEORIGIN';
          }
          // Patient data must not stay in shared browser caches.
          if (!res.headers.containsKey('cache-control')) h['cache-control'] = 'no-store';
        }
        return res.change(headers: h);
      };

  // ---- 2. CORS / origin check ---------------------------------------

  /// Replaces "allow every origin". The browser version is served by
  /// this server (same origin, no CORS needed). Another origin is let in
  /// only if Admin listed it. A change (POST/PUT/DELETE) from a page on a
  /// foreign origin is refused outright (cross-site request forgery).
  bool _originAllowed(Request request, String origin) {
    final o = Uri.tryParse(origin);
    if (o == null) return false;
    final host = request.headers['host'] ?? request.requestedUri.authority;
    if ('${o.host}${o.hasPort ? ':${o.port}' : ''}'.toLowerCase() == host.toLowerCase()) return true;
    if (o.authority.toLowerCase() == host.toLowerCase()) return true;
    return policy.allowedOrigins.contains(o.origin);
  }

  Middleware originGuard() => (inner) => (request) async {
        final origin = request.headers['origin'];
        if (origin == null || origin == 'null' && _isRead(request)) return inner(request);
        final ok = origin != 'null' && _originAllowed(request, origin);
        final cors = ok
            ? {
                'access-control-allow-origin': origin,
                'vary': 'Origin',
                'access-control-allow-headers':
                    'authorization, content-type, x-app-version, x-app-platform, x-background-refresh, idempotency-key',
                'access-control-allow-methods': 'GET, POST, PUT, DELETE, OPTIONS',
                'access-control-expose-headers': 'x-total-count, x-has-more, retry-after, content-disposition',
                'access-control-max-age': '600',
                // 1.37.0: Chrome asks before a public page (the copy on
                // Firebase Hosting) calls a server on the hospital's
                // network; only origins Admin allowed get a yes.
                if (request.headers['access-control-request-private-network'] == 'true')
                  'access-control-allow-private-network': 'true',
              }
            : <String, String>{'vary': 'Origin'};
        if (request.method == 'OPTIONS') return Response(ok ? 204 : 403, headers: cors);
        if (!ok && !_isRead(request)) {
          audit(request, 'ORIGIN_BLOCKED', outcome: 'denied', detail: {'origin': origin, 'path': request.url.path});
          return _json(403, {'error': 'Requests from another web site are not allowed', 'code': 'origin_not_allowed'});
        }
        final res = await inner(request);
        return res.change(headers: cors);
      };

  // ---- 3. rate limits -----------------------------------------------

  Response _tooMany(int seconds, String code) => _json(
      429, {'error': 'Too many requests. Try again in $seconds seconds.', 'code': code, 'retryAfterSeconds': seconds},
      {'retry-after': '$seconds'});

  /// Before sign-in is known: per device address.
  Middleware ipRateLimit() => (inner) => (request) {
        final ip = clientIp(request);
        if (ip != null) {
          final wait = limiter.hit('ip:$ip', policy.intOf('rateIpPerMinute'));
          if (wait != null) {
            if (limiter.hit('logged:$ip', 1) == null) audit(request, 'RATE_LIMITED', outcome: 'denied', detail: {'scope': 'ip'});
            return _tooMany(wait, 'rate_limited');
          }
        }
        return inner(request);
      };

  /// After sign-in: per account (all its devices together).
  Middleware userRateLimit() => (inner) => (request) {
        final u = userOf(request);
        if (u != null) {
          final wait = limiter.hit('user:${u.id}', policy.intOf('rateUserPerMinute'));
          if (wait != null) {
            if (limiter.hit('logged:u${u.id}', 1) == null) audit(request, 'RATE_LIMITED', outcome: 'denied', detail: {'scope': 'user'});
            return _tooMany(wait, 'rate_limited');
          }
        }
        return inner(request);
      };

  // ---- 4. 2FA required for Admin ------------------------------------

  static const _enrollPaths = {
    'api/me', 'api/logout', 'api/errors/report', 'api/settings/branding', 'api/health', 'api/users/me/password',
    'api/security/me', 'api/security/2fa/setup', 'api/security/2fa/enable', 'api/security/step-up',
  };

  /// When Admin accounts must use 2FA, an Admin without it can only
  /// set it up (like the forced password change).
  Middleware twoFactorEnrollGate() => (inner) => (request) {
        final u = userOf(request);
        if (u != null && u.role == 'Admin' && !u.preview && policy.boolOf('require2faAdmin') &&
            !_enrollPaths.contains(request.url.path) && !userHas2fa(u.id)) {
          return _json(403, {'error': 'Set up two-step sign-in (authenticator app) to continue', 'code': 'two_factor_setup_required'});
        }
        return inner(request);
      };

  // ---- 5. emergency lockdown ----------------------------------------

  static const _lockdownBlocked = [
    'api/money', 'api/billing', 'api/accounts', 'api/charges', 'api/insurance', 'api/changes', 'api/users',
    'api/admin', 'api/backup', 'api/settings', 'api/whatsapp', 'api/letters', 'api/licenses', 'api/audit',
  ];

  /// While on: no money, account, setting or delete changes by anyone
  /// but Admin. Clinical work (patients, nursing tasks, rounds, lab,
  /// imaging, blood, theatre, pharmacy dispensing) carries on, so care
  /// is not stopped. Everyone can still read and sign in/out, and
  /// change their own password.
  Middleware lockdownGate() => (inner) => (request) {
        if (_isRead(request)) return inner(request);
        final ld = policy.lockdown;
        if (ld == null) return inner(request);
        final u = userOf(request);
        if (u == null || (u.role == 'Admin' && !u.preview)) return inner(request);
        final path = request.url.path;
        if (path == 'api/users/me/password' || path == 'api/logout' || path == 'api/errors/report' || path.startsWith('api/security/')) {
          return inner(request);
        }
        final blocked = request.method == 'DELETE' || _lockdownBlocked.any((p) => path == p || path.startsWith('$p/'));
        if (!blocked) return inner(request);
        audit(request, 'LOCKDOWN_BLOCKED', outcome: 'denied', detail: {'method': request.method, 'path': path});
        return _json(423, {
          'error': 'Emergency lockdown: this change is stopped for now. Clinical work continues. Ask the Admin.',
          'code': 'lockdown',
          'params': {'reason': ld['reason']},
        });
      };

  // ---- 6. step-up ---------------------------------------------------

  static final _stepUpRules = <(String, RegExp)>[
    ('POST', RegExp(r'^api/backup/restore$')),
    ('PUT', RegExp(r'^api/backup/settings$')),
    ('POST', RegExp(r'^api/users$')),
    ('PUT', RegExp(r'^api/users/\d+$')),
    ('DELETE', RegExp(r'^api/users/\d+$')),
    ('PUT', RegExp(r'^api/admin/roles/[^/]+/access$')),
    ('POST', RegExp(r'^api/admin/roles/[^/]+/access/reset$')),
    ('POST', RegExp(r'^api/admin/users/\d+/disable$')),
    ('DELETE', RegExp(r'^api/patients/[^/]+$')),
    ('POST', RegExp(r'^api/money/patients/[^/]+/refunds$')),
    ('PUT', RegExp(r'^api/security/settings$')),
    ('POST', RegExp(r'^api/security/lockdown$')),
    ('POST', RegExp(r'^api/security/keys/(rotate|export|import)$')),
    ('POST', RegExp(r'^api/security/2fa/(setup|enable|disable|recovery-codes)$')),
    ('POST', RegExp(r'^api/security/users/\d+/2fa/reset$')),
    ('POST', RegExp(r'^api/security/sessions/revoke-all$')),
    ('GET', RegExp(r'^api/security/audit/export$')),
    // 1.31.0: Firebase key and settings.
    ('POST', RegExp(r'^api/cloud/credentials$')),
    ('DELETE', RegExp(r'^api/cloud/credentials$')),
    ('PUT', RegExp(r'^api/cloud/settings$')),
    // 1.38.0: the maintenance account.
    ('POST', RegExp(r'^api/maintenance/(claim|transfer)$')),
  ];

  static bool needsStepUp(String method, String path) => _stepUpRules.any((r) => r.$1 == method && r.$2.hasMatch(path));

  /// Dangerous actions need the password (and the 2FA code, if the
  /// account has one) entered again within the last few minutes:
  /// someone at an unlocked PC can't do them.
  Middleware stepUpGate() => (inner) => (request) {
        final u = userOf(request);
        final s = sessionOf(request);
        if (u == null || s == null || !needsStepUp(request.method, request.url.path)) return inner(request);
        final minutes = policy.intOf('stepUpMinutes');
        final at = s.stepUpAt;
        if (at != null && DateTime.now().toUtc().difference(at) <= Duration(minutes: minutes)) return inner(request);
        return _json(403, {
          'error': 'Enter your password again to do this',
          'code': 'step_up_required',
          'params': {'twoFactor': userHas2fa(u.id), 'minutes': minutes},
        });
      };

  // ---- 7. idempotency (money) ---------------------------------------

  static const _moneyPrefixes = [
    'api/money', 'api/billing', 'api/accounts', 'api/charges', 'api/pharmacy/rx', 'api/changes', 'api/insurance',
  ];

  static bool isMoneyPath(String path) => _moneyPrefixes.any((p) => path == p || path.startsWith('$p/'));

  /// `Idempotency-Key` on a change: the first answer is stored for a
  /// day; the same key again gets that answer back (header
  /// `idempotent-replayed: 1`) and nothing runs twice. A retried or
  /// replayed payment, deposit or refund is not taken twice. On money
  /// paths the key is required (setting `requireIdempotencyMoney`).
  /// Runs inside the write queue, so check-and-save can't interleave.
  Middleware idempotency() => (inner) => (request) async {
        if (_isRead(request)) return inner(request);
        final u = userOf(request);
        final key = request.headers['idempotency-key']?.trim();
        final money = isMoneyPath(request.url.path);
        if (u == null) return inner(request);
        if (key == null || key.isEmpty) {
          if (money && policy.boolOf('requireIdempotencyMoney')) {
            return _json(428, {
              'error': 'This money request has no idempotency key. Reload the page and try again.',
              'code': 'idempotency_key_required'
            });
          }
          return inner(request);
        }
        if (key.length < 8 || key.length > 100 || !RegExp(r'^[A-Za-z0-9_.:-]+$').hasMatch(key)) {
          return _json(400, {'error': 'Bad idempotency key', 'code': 'idempotency_key_invalid'});
        }
        final body = await request.readAsString();
        final bodyHash = sha256.convert(utf8.encode('${request.method} ${request.url.path}\n$body')).toString();
        final db = appDb.db;
        final prior = db.select('SELECT * FROM idempotency_keys WHERE user_id = ? AND key = ?;', [u.id, key]).firstOrNull;
        if (prior != null) {
          if (prior['body_hash'] != bodyHash) {
            audit(request, 'IDEMPOTENCY_CONFLICT', outcome: 'denied', detail: {'path': request.url.path});
            return _json(422, {'error': 'This key was already used for a different request', 'code': 'idempotency_key_reused'});
          }
          audit(request, 'REPLAY_BLOCKED', outcome: 'denied', detail: {'path': request.url.path, 'status': prior['status']});
          return Response(prior['status'] as int,
              body: prior['response'] as String?,
              headers: {'content-type': (prior['content_type'] as String?) ?? 'application/json', 'idempotent-replayed': '1'});
        }
        final res = await inner(request.change(body: body));
        if (res.statusCode >= 500) return res;
        final text = await res.readAsString();
        db.execute(
            'INSERT OR REPLACE INTO idempotency_keys (user_id, key, method, path, body_hash, status, response, content_type) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?);',
            [u.id, key, request.method, request.url.path, bodyHash, res.statusCode, text, res.headers['content-type']]);
        return res.change(body: text);
      };

  // ---- 8. pre-destructive backups -----------------------------------

  static final _destructive = <(String, RegExp)>[
    ('DELETE', RegExp(r'^api/patients/[^/]+$')),
    ('DELETE', RegExp(r'^api/users/\d+$')),
    ('DELETE', RegExp(r'^api/letters/\d+$')),
    ('DELETE', RegExp(r'^api/documents/\d+$')),
    ('DELETE', RegExp(r'^api/lab/reports/\d+$')),
    ('DELETE', RegExp(r'^api/theatre/records/\d+$')),
    ('POST', RegExp(r'^api/admin/roles/[^/]+/access/reset$')),
  ];
  DateTime? _lastSafety;
  /// Off for in-memory test databases (they have no backup folder of
  /// their own).
  /// 1.31.0: hosts the pages may also reach (Firebase web push when on).
  List<String> Function() extraConnectHosts = () => const [];

  late bool safetyBackupsEnabled = appDb.path != ':memory:';

  /// A safety backup before a delete (at most one every 10 minutes, so a
  /// run of deletes doesn't fill the disk). If it fails, the delete is
  /// refused: data is never removed without a fresh copy.
  Middleware preDestructiveBackup() => (inner) => (request) async {
        if (!safetyBackupsEnabled || userOf(request) == null ||
            !_destructive.any((r) => r.$1 == request.method && r.$2.hasMatch(request.url.path))) {
          return inner(request);
        }
        final now = DateTime.now();
        if (_lastSafety == null || now.difference(_lastSafety!) > const Duration(minutes: 10)) {
          try {
            final path = await appDb.createBackup(label: 'before-delete');
            _lastSafety = now;
            audit(request, 'BACKUP_PRE_DESTRUCTIVE', target: path.split(RegExp(r'[\\/]')).last, detail: {'path': request.url.path});
          } catch (e) {
            ServerLog.error('[security] safety backup before ${request.url.path} failed', e);
            audit(request, 'BACKUP_PRE_DESTRUCTIVE', outcome: 'failed', detail: {'path': request.url.path});
            return _json(503, {'error': 'A safety backup could not be made, so nothing was deleted: $e', 'code': 'safety_backup_failed'});
          }
        }
        return inner(request);
      };

  // ---- 9. audit trail of changes ------------------------------------

  static final _auditRules = <(RegExp, String)>[
    (RegExp(r'^api/(money|billing|accounts|charges|insurance|changes)(/|$)'), 'MONEY'),
    (RegExp(r'^api/pharmacy/rx(/|$)'), 'MONEY'),
    (RegExp(r'^api/users(/|$)'), 'USER'),
    (RegExp(r'^api/admin/(roles|users)(/|$)'), 'PERMISSION'),
    (RegExp(r'^api/backup(/|$)'), 'BACKUP'),
    (RegExp(r'^api/settings(/|$)'), 'SETTINGS'),
    (RegExp(r'^api/patients(/|$)'), 'PATIENT'),
  ];

  /// One security-log row per change in money, accounts, permissions,
  /// backups, settings and patients: who, from where, what (method and
  /// path), and the answer's status. No request bodies (no medical text).
  Middleware auditTrail() => (inner) => (request) async {
        final res = await inner(request);
        if (_isRead(request)) {
          final s = sessionOf(request);
          if (s != null && s.breakGlassActive && request.url.path.startsWith('api/patients')) {
            audit(request, 'BREAK_GLASS_ACCESS', target: request.url.path, outcome: '${res.statusCode}',
                detail: {'reason': s.breakGlassReason});
          }
          return res;
        }
        final path = request.url.path;
        for (final (re, kind) in _auditRules) {
          if (re.hasMatch(path)) {
            if (path == 'api/users/me/password') break;
            audit(request, '${kind}_${request.method}', target: path,
                outcome: res.statusCode < 400 ? 'ok' : '${res.statusCode}');
            break;
          }
        }
        return res;
      };

  // ---- lockdown actions ---------------------------------------------

  void startLockdown(Request r, String reason, {bool signOutOthers = false}) {
    final u = userOf(r)!;
    policy.setLockdown({'on': true, 'by': u.username, 'at': DateTime.now().toUtc().toIso8601String(), 'reason': reason});
    var n = 0;
    if (signOutOthers) n = sessions.revokeEveryone(exceptToken: bearerToken(r));
    audit(r, 'LOCKDOWN_ON', detail: {'reason': reason, 'signedOut': n});
    notifyRoles(appDb.db, 'security_alert', actor: u.username, ref: 'lockdown:${DateTime.now().millisecondsSinceEpoch}',
        params: {'event': 'lockdown_on', 'reason': reason});
    ServerLog.warn('[security] EMERGENCY LOCKDOWN started by ${u.username}: $reason');
  }

  void endLockdown(Request r) {
    policy.setLockdown(null);
    audit(r, 'LOCKDOWN_OFF');
    ServerLog.warn('[security] lockdown ended by ${userOf(r)!.username}');
  }

  /// Background check of every protection, for the Security Center.
  Timer? _timer;
  void startTimers() {
    _timer ??= Timer.periodic(const Duration(hours: 1), (_) {
      try {
        appDb.db.execute("DELETE FROM idempotency_keys WHERE created_at < datetime('now', '-1 day');");
        appDb.db.execute("DELETE FROM login_challenges WHERE created_at < datetime('now', '-1 hour');");
        sessions.purgeExpired();
      } catch (e) {
        ServerLog.error('[security] hourly cleanup failed', e);
      }
    });
  }

  void dispose() => _timer?.cancel();
}
