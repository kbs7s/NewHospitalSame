import 'package:sqlite3/sqlite3.dart';

/// The error log (1.17.0): every unexpected server error, and every crash
/// an app reports, saved in the database so Admin can see what went
/// wrong, where, for whom, and the stack trace — without opening the
/// server PC's log files. Each entry has a reference (E-123) that the
/// user sees in the error message and can quote.
///
/// The same error again (same place and message, not yet marked fixed)
/// within a day adds to its count instead of a new entry, so one broken
/// screen refreshing every 10 seconds doesn't flood the log.
class ErrorLog {
  static Database? _db;

  /// Most entries kept; the oldest fixed ones go first.
  static const maxEntries = 5000;

  static void attach(Database db) {
    _db = db;
    create(db);
  }

  static void detach() => _db = null;

  static void create(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS error_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        source TEXT NOT NULL CHECK (source IN ('server', 'app')),
        method TEXT,
        path TEXT,
        status INTEGER,
        message TEXT NOT NULL,
        detail TEXT,
        stack TEXT,
        username TEXT,
        role TEXT,
        app_version TEXT,
        platform TEXT,
        occurrences INTEGER NOT NULL DEFAULT 1,
        first_at TEXT NOT NULL DEFAULT (datetime('now')),
        last_at TEXT NOT NULL DEFAULT (datetime('now')),
        resolved INTEGER NOT NULL DEFAULT 0,
        resolved_by TEXT,
        resolved_at TEXT,
        note TEXT
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_error_log_list ON error_log (resolved, last_at);');
  }

  static String ref(int id) => 'E-$id';

  static String? _cut(Object? v, int max) {
    final s = v?.toString().trim();
    if (s == null || s.isEmpty) return null;
    return s.length > max ? '${s.substring(0, max)}…' : s;
  }

  /// Saves an error and returns its reference, or null if it could not be
  /// saved (no database, or the database itself is what failed). Never
  /// throws: recording an error must not cause another one.
  static String? record({
    required String source,
    required String message,
    String? method,
    String? path,
    int? status,
    Object? detail,
    Object? stack,
    String? username,
    String? role,
    String? appVersion,
    String? platform,
  }) {
    final db = _db;
    if (db == null) return null;
    try {
      final msg = _cut(message, 2000) ?? 'Unknown error';
      final same = db.select('''
        SELECT id FROM error_log
        WHERE resolved = 0 AND source = ? AND COALESCE(path, '') = ? AND message = ?
          AND last_at >= datetime('now', '-1 day')
        ORDER BY id DESC LIMIT 1;
      ''', [source, path ?? '', msg]);
      if (same.isNotEmpty) {
        final id = same.first['id'] as int;
        db.execute('''
          UPDATE error_log SET occurrences = occurrences + 1, last_at = datetime('now'),
            stack = COALESCE(?, stack), detail = COALESCE(?, detail),
            username = COALESCE(?, username), role = COALESCE(?, role)
          WHERE id = ?;
        ''', [_cut(stack, 20000), _cut(detail, 4000), username, role, id]);
        return ref(id);
      }
      db.execute('''
        INSERT INTO error_log (source, method, path, status, message, detail, stack, username, role, app_version, platform)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [
        source, method, _cut(path, 300), status, msg, _cut(detail, 4000), _cut(stack, 20000), username, role,
        _cut(appVersion, 40), _cut(platform, 80),
      ]);
      final id = db.lastInsertRowId;
      final total = db.select('SELECT COUNT(*) AS n FROM error_log;').first['n'] as int;
      if (total > maxEntries) {
        db.execute('DELETE FROM error_log WHERE id IN (SELECT id FROM error_log ORDER BY resolved DESC, id LIMIT ?);',
            [total - maxEntries]);
      }
      return ref(id);
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic> json(Row r, {bool full = false}) => {
        'id': r['id'],
        'ref': ref(r['id'] as int),
        'source': r['source'],
        'method': r['method'],
        'path': r['path'],
        'status': r['status'],
        'message': r['message'],
        'username': r['username'],
        'role': r['role'],
        'appVersion': r['app_version'],
        'platform': r['platform'],
        'occurrences': r['occurrences'],
        'firstAt': r['first_at'],
        'lastAt': r['last_at'],
        'resolved': r['resolved'] == 1,
        'resolvedBy': r['resolved_by'],
        'resolvedAt': r['resolved_at'],
        'note': r['note'],
        if (full) 'detail': r['detail'],
        if (full) 'stack': r['stack'],
      };
}
