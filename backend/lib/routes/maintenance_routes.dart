import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../models/user.dart';
import '../security/security.dart';
import '../utils/server_log.dart';
import '../utils/sessions.dart';
import '../version.dart';

/// 1.38.0: the maintenance account (the first account of a new install).
///
/// It is an Admin, so it sees and changes everything the Admins do. The
/// other Admins cannot see it in Users or Signed-in devices, change its
/// password or role, disable it, sign it out or delete it. Its actions
/// are still written to the security log like everyone else's.
///
///   GET  /api/maintenance/status    any Admin: is there one, is it me?
///   POST /api/maintenance/claim     an Admin of an older database with no
///                                   maintenance account makes their own
///                                   account the maintenance account
///   POST /api/maintenance/transfer  { userId } maintenance → another Admin
///   GET  /api/maintenance/info      server, database and folders
///   GET  /api/maintenance/log       last lines of the server log
///   POST /api/maintenance/check     database integrity check (read only)
///   POST /api/maintenance/optimize  SQLite optimize + WAL checkpoint
Router maintenanceRoutes(Security sec) {
  final appDb = sec.appDb;
  final db = appDb.db;
  final router = Router();
  final started = DateTime.now().toUtc();

  AppUser? me(Request r) => r.context['user'] as AppUser?;
  Response ok(Object? body) => Response.ok(jsonEncode(body), headers: const {'content-type': 'application/json'});
  bool exists() => db.select('SELECT 1 FROM users WHERE maintenance = 1;').isNotEmpty;

  Response? maintenanceOnly(Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    if (!u.maintenance || u.preview) return forbidden();
    return null;
  }

  router.get('/status', (Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    if (u.role != 'Admin' || u.preview) return forbidden();
    return ok({'exists': exists(), 'me': u.maintenance});
  });

  router.post('/claim', (Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    if (u.role != 'Admin' || u.preview) return forbidden();
    if (exists()) return apiError(409, 'maintenance_exists', 'There is already a maintenance account');
    db.execute('UPDATE users SET maintenance = 1 WHERE id = ?;', [u.id]);
    sec.audit(r, 'MAINTENANCE_CLAIMED', target: 'user:${u.username}');
    return ok({'ok': true});
  });

  router.post('/transfer', (Request r) async {
    final denied = maintenanceOnly(r);
    if (denied != null) return denied;
    final u = me(r)!;
    final raw = await r.readAsString();
    final body = raw.trim().isEmpty ? const {} : jsonDecode(raw);
    final id = body is Map ? body['userId'] : null;
    final to = db.select("SELECT id, username FROM users WHERE id = ? AND role = 'Admin' AND COALESCE(disabled, 0) = 0;",
        [id is int ? id : int.tryParse('$id') ?? -1]).firstOrNull;
    if (to == null) return badRequest('Choose an active Admin account', code: 'invalid_input');
    if (to['id'] == u.id) return badRequest('This is already the maintenance account', code: 'invalid_input');
    db.execute('BEGIN;');
    db.execute('UPDATE users SET maintenance = 0 WHERE id = ?;', [u.id]);
    db.execute('UPDATE users SET maintenance = 1 WHERE id = ?;', [to['id']]);
    db.execute('COMMIT;');
    sec.audit(r, 'MAINTENANCE_TRANSFERRED', target: 'user:${to['username']}');
    return ok({'ok': true});
  });

  int fileSize(String p) {
    final f = File(p);
    return f.existsSync() ? f.lengthSync() : 0;
  }

  router.get('/info', (Request r) {
    final denied = maintenanceOnly(r);
    if (denied != null) return denied;
    int n(String sql) => db.select(sql).first.values.first as int;
    final memory = appDb.path == ':memory:';
    final tables = [
      for (final t in db.select("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name;"))
        {'name': t['name'], 'rows': n('SELECT COUNT(*) FROM "${t['name']}";')}
    ];
    final backups = Directory(appDb.backupDirPath);
    final backupFiles = backups.existsSync()
        ? (backups.listSync().whereType<File>().where((f) => f.path.contains('hospital_backup_')).toList()
          ..sort((a, b) => b.path.compareTo(a.path)))
        : <File>[];
    return ok({
      'server': serverVersion,
      'startedAt': started.toIso8601String(),
      'uptimeMinutes': DateTime.now().toUtc().difference(started).inMinutes,
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'dart': Platform.version.split(' ').first,
      'cpus': Platform.numberOfProcessors,
      'memoryMb': (ProcessInfo.currentRss / (1024 * 1024)).round(),
      'database': memory ? ':memory:' : File(appDb.path).absolute.path,
      'databaseBytes': memory ? 0 : fileSize(appDb.path),
      'walBytes': memory ? 0 : fileSize('${appDb.path}-wal'),
      'sqlite': db.select('SELECT sqlite_version() AS v;').first['v'],
      'dataDir': appDb.dataDir,
      'backupDir': backups.absolute.path,
      'backups': backupFiles.length,
      'lastBackup': backupFiles.isEmpty ? null : backupFiles.first.uri.pathSegments.last,
      'logDir': ServerLog.dir?.absolute.path,
      'users': n('SELECT COUNT(*) FROM users;'),
      'sessions': n('SELECT COUNT(*) FROM sessions;'),
      'tables': tables,
    });
  });

  router.get('/log', (Request r) {
    final denied = maintenanceOnly(r);
    if (denied != null) return denied;
    final lines = (int.tryParse(r.url.queryParameters['lines'] ?? '') ?? 300).clamp(10, 2000);
    final dir = ServerLog.dir;
    final file = dir == null ? null : File('${dir.path}${Platform.pathSeparator}server.log');
    if (file == null || !file.existsSync()) return ok({'file': null, 'lines': const []});
    // The log is at most ~5 MB (it rotates), so reading it whole is fine.
    final all = const LineSplitter().convert(file.readAsStringSync());
    return ok({'file': file.absolute.path, 'lines': all.sublist(all.length > lines ? all.length - lines : 0)});
  });

  router.post('/check', (Request r) {
    final denied = maintenanceOnly(r);
    if (denied != null) return denied;
    final sw = Stopwatch()..start();
    final result = [for (final x in db.select('PRAGMA quick_check;')) '${x.values.first}'];
    final fk = db.select('PRAGMA foreign_key_check;').length;
    final good = result.length == 1 && result.first == 'ok';
    sec.audit(r, 'MAINTENANCE_DB_CHECK', outcome: good ? 'ok' : 'failed', detail: {'foreignKeyProblems': fk});
    return ok({'ok': good, 'result': result.take(50).toList(), 'foreignKeyProblems': fk, 'ms': sw.elapsedMilliseconds});
  });

  router.post('/optimize', (Request r) {
    final denied = maintenanceOnly(r);
    if (denied != null) return denied;
    final sw = Stopwatch()..start();
    db.execute('PRAGMA optimize;');
    final wal = db.select('PRAGMA wal_checkpoint(PASSIVE);').firstOrNull;
    sec.audit(r, 'MAINTENANCE_OPTIMIZE');
    return ok({'ok': true, 'ms': sw.elapsedMilliseconds, if (wal != null) 'walPages': wal.values.elementAtOrNull(1)});
  });

  return router;
}
