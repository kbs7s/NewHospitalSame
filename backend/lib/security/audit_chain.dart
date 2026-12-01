import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../utils/server_log.dart';

/// 1.30.0: the security audit log — append-only and hash-chained.
///
/// - Every row stores `hash = SHA-256(prev_hash | id | at | actor | ip |
///   action | target | outcome | detail)`, so changing, removing or
///   re-ordering any row breaks every hash after it ([verify] finds it).
/// - Triggers refuse UPDATE and DELETE through the program and SQLite
///   tools that respect triggers.
/// - Every 50 rows (and at startup) the newest hash is also written to
///   the server log file, outside the database, so even rebuilding the
///   whole chain with a new database file shows up against the log.
///
/// This makes tampering **evident**, not impossible: someone with full
/// control of the server PC can still delete the files. That is stated
/// in the security report.
///
/// What is recorded: sign-ins (ok / failed / locked / 2FA), sign-outs,
/// accounts and roles, step-up, 2FA changes, sessions revoked, money
/// changes, patient deletes, backups and restores, key rotation,
/// lockdown, break-glass and each record opened under it, security
/// settings. **Never** passwords, tokens, codes, keys or medical text:
/// [record] drops detail keys that look like secrets.
class SecurityAudit {
  static const _secretKeys = {'password', 'newPassword', 'oldPassword', 'token', 'code', 'secret', 'key', 'recoveryCode', 'otp'};

  static void ensureTable(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS security_audit (
        id INTEGER PRIMARY KEY,
        at TEXT NOT NULL,
        actor TEXT NOT NULL,
        ip TEXT,
        action TEXT NOT NULL,
        target TEXT,
        outcome TEXT NOT NULL DEFAULT 'ok',
        detail TEXT,
        prev_hash TEXT NOT NULL,
        hash TEXT NOT NULL
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_security_audit_action ON security_audit(action, id);');
    db.execute('''
      CREATE TRIGGER IF NOT EXISTS security_audit_no_update BEFORE UPDATE ON security_audit
      BEGIN SELECT RAISE(ABORT, 'security_audit is append-only'); END;
    ''');
    db.execute('''
      CREATE TRIGGER IF NOT EXISTS security_audit_no_delete BEFORE DELETE ON security_audit
      BEGIN SELECT RAISE(ABORT, 'security_audit is append-only'); END;
    ''');
  }

  static const genesis = '0000000000000000000000000000000000000000000000000000000000000000';

  static String _hash(String prev, int id, String at, String actor, String? ip, String action, String? target,
          String outcome, String? detail) =>
      sha256.convert(utf8.encode([prev, id, at, actor, ip ?? '', action, target ?? '', outcome, detail ?? ''].join('|'))).toString();

  /// Adds one row. Never throws: a failed audit write is logged to the
  /// server log instead of breaking the user's action.
  static void record(Database db, String action,
      {String actor = 'system', String? ip, String? target, String outcome = 'ok', Map<String, Object?>? detail}) {
    try {
      final clean = detail == null
          ? null
          : jsonEncode({for (final e in detail.entries) if (!_secretKeys.contains(e.key)) e.key: e.value});
      final last = db.select('SELECT id, hash FROM security_audit ORDER BY id DESC LIMIT 1;').firstOrNull;
      final id = (last?['id'] as int? ?? 0) + 1;
      final prev = last?['hash'] as String? ?? genesis;
      final at = DateTime.now().toUtc().toIso8601String();
      final hash = _hash(prev, id, at, actor, ip, action, target, outcome, clean);
      db.execute(
          'INSERT INTO security_audit (id, at, actor, ip, action, target, outcome, detail, prev_hash, hash) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);',
          [id, at, actor, ip, action, target, outcome, clean, prev, hash]);
      if (id % 50 == 0) anchor(db);
    } catch (e) {
      ServerLog.error('[security-audit] could not record $action: $e');
    }
  }

  /// Writes the chain head to the server log (an outside copy).
  static void anchor(Database db) {
    final last = db.select('SELECT id, hash FROM security_audit ORDER BY id DESC LIMIT 1;').firstOrNull;
    if (last != null) ServerLog.info('[audit-anchor] id=${last['id']} hash=${last['hash']}');
  }

  /// Recomputes every hash. `{ok, count, brokenAt?, reason?, head?}`.
  static Map<String, Object?> verify(Database db) {
    var prev = genesis;
    var expectId = 1;
    var count = 0;
    for (final r in db.select('SELECT * FROM security_audit ORDER BY id;')) {
      final id = r['id'] as int;
      if (id != expectId) return {'ok': false, 'count': count, 'brokenAt': id, 'reason': 'missing rows before $id'};
      if (r['prev_hash'] != prev) return {'ok': false, 'count': count, 'brokenAt': id, 'reason': 'link broken'};
      final h = _hash(prev, id, r['at'] as String, r['actor'] as String, r['ip'] as String?, r['action'] as String,
          r['target'] as String?, r['outcome'] as String, r['detail'] as String?);
      if (h != r['hash']) return {'ok': false, 'count': count, 'brokenAt': id, 'reason': 'row changed'};
      prev = h;
      expectId++;
      count++;
    }
    return {'ok': true, 'count': count, 'head': prev};
  }

  static List<Map<String, Object?>> list(Database db, {String? action, String? actor, int limit = 200, int offset = 0}) {
    final where = <String>[];
    final args = <Object?>[];
    if (action != null && action.isNotEmpty) {
      where.add('action = ?');
      args.add(action);
    }
    if (actor != null && actor.isNotEmpty) {
      where.add('actor = ?');
      args.add(actor);
    }
    return [
      for (final r in db.select(
          'SELECT id, at, actor, ip, action, target, outcome, detail FROM security_audit '
          '${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'} ORDER BY id DESC LIMIT ? OFFSET ?;',
          [...args, limit.clamp(1, 1000), offset]))
        {
          'id': r['id'], 'at': r['at'], 'actor': r['actor'], 'ip': r['ip'], 'action': r['action'],
          'target': r['target'], 'outcome': r['outcome'],
          'detail': r['detail'] == null ? null : jsonDecode(r['detail'] as String),
        }
    ];
  }
}
