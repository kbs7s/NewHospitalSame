import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import 'server_log.dart';

/// How long the server keeps each kind of log, and the daily clean-up.
///
/// Only these log tables are ever trimmed. Patients, invoices, payments,
/// documents, letters, lab results and PDF files are never touched.
/// Patient movements and the billing audit are clinical / financial
/// records: they are kept forever unless an Admin sets a number of days.
class RetentionRule {
  /// Setting name in the API and the app.
  final String key;
  final String table;

  /// The time the age is measured from (UTC, like datetime('now')).
  final String timeColumn;

  /// Extra condition: only these rows may be deleted.
  final String? onlyWhere;

  /// Days kept when Admin hasn't chosen; 0 = keep forever.
  final int defaultDays;

  const RetentionRule(this.key, this.table, this.timeColumn, this.defaultDays, {this.onlyWhere});

  String get settingKey => 'retention_${key}_days';
}

class Retention {
  static const rules = [
    // Sessions expire after 12 idle hours and are purged hourly anyway;
    // this is the longest an expired one can linger.
    RetentionRule('sessions', 'sessions', 'last_seen', 7),
    RetentionRule('loginAudit', 'login_audit', 'timestamp', 365),
    RetentionRule('whatsappLog', 'whatsapp_log', 'timestamp', 365),
    RetentionRule('printJobs', 'print_jobs', 'COALESCE(finished_at, created_at)', 90,
        onlyWhere: "status IN ('printed', 'failed')"),
    RetentionRule('patientMovements', 'patient_movements', 'timestamp', 0),
    RetentionRule('billingAudit', 'billing_audit', 'timestamp', 0),
    // 1.10.0: notifications are kept for 90 days.
    RetentionRule('notifications', 'notifications', 'created_at', 90),
  ];

  /// Most days a setting may hold (100 years).
  static const maxDays = 36500;

  /// Rows deleted per transaction, so a first clean-up of a big table
  /// never holds the database for long.
  static const batchSize = 1000;

  static const lastRunKey = 'retention_last_run';

  static RetentionRule? rule(String key) {
    for (final r in rules) {
      if (r.key == key) return r;
    }
    return null;
  }

  static String? _setting(Database db, String key) {
    final rows = db.select('SELECT value FROM app_settings WHERE key = ?;', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  /// The days currently set for [r] (its default if Admin never set it).
  static int days(Database db, RetentionRule r) =>
      int.tryParse(_setting(db, r.settingKey) ?? '') ?? r.defaultDays;

  static void setDays(Database db, RetentionRule r, int days) => db.execute(
      'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
      [r.settingKey, '$days']);

  static Map<String, dynamic>? lastRun(Database db) {
    final v = _setting(db, lastRunKey);
    if (v == null) return null;
    try {
      return (jsonDecode(v) as Map).cast<String, dynamic>();
    } catch (_) {
      return null;
    }
  }

  /// Deletes rows older than each rule's setting, in batches, each batch
  /// in its own transaction. Returns how many rows went per rule, and
  /// records it (with the time) for Admin > Settings. Never throws: a
  /// failing rule is logged and the others still run.
  static Map<String, int> run(Database db, {DateTime? now}) {
    final at = (now ?? DateTime.now()).toUtc();
    final deleted = <String, int>{};
    final failed = <String>[];
    for (final r in rules) {
      final d = days(db, r);
      if (d <= 0) continue;
      final cutoff = sqliteUtc(at.subtract(Duration(days: d)));
      final where = '${r.timeColumn} < ?${r.onlyWhere == null ? '' : ' AND ${r.onlyWhere}'}';
      var total = 0;
      try {
        while (true) {
          final n = inTransaction(db, () {
            db.execute(
                'DELETE FROM ${r.table} WHERE rowid IN (SELECT rowid FROM ${r.table} WHERE $where LIMIT $batchSize);',
                [cutoff]);
            return db.updatedRows;
          });
          total += n;
          if (n < batchSize) break;
        }
      } catch (e, st) {
        failed.add(r.key);
        ServerLog.error('[retention] ${r.table}: clean-up failed', e, st);
      }
      deleted[r.key] = total;
      if (total > 0) ServerLog.info('[retention] ${r.table}: deleted $total rows older than $d days');
    }
    db.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
        [
          lastRunKey,
          jsonEncode({'at': at.toIso8601String(), 'deleted': deleted, if (failed.isNotEmpty) 'failed': failed}),
        ]);
    return deleted;
  }

  /// True if the last clean-up was more than a day ago (or never ran).
  static bool due(Database db, {DateTime? now}) {
    final at = DateTime.tryParse('${lastRun(db)?['at'] ?? ''}');
    return at == null || (now ?? DateTime.now()).toUtc().difference(at) >= const Duration(days: 1);
  }
}
