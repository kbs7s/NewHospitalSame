import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/sessions.dart';
import '../utils/notify.dart';
import '../security/audit_chain.dart';
import 'dart:async';
import '../app.dart' show cloudOf;

const _json = {'content-type': 'application/json'};

/// Backups (Admin only).
///
///   GET  /api/backup/status    folder, last success/failure, warnings
///   PUT  /api/backup/settings  { dir }  backup folder (null/"" = default)
///   POST /api/backup/create    back up now
///   GET  /api/backup/list      backup files, newest first
///   POST /api/backup/restore   { name, confirm: true }  replace all data
///                              with that backup (safety backup first);
///                              signs everyone out
Router backupRoutes(AppDatabase appDb, SessionStore sessions) {
  final router = Router();

  Response? adminOnly(Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    return null;
  }

  router.get('/status', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(appDb.backupStatus()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    try {
      appDb.setBackupDir(body['dir'] as String?);
    } on BackupException catch (e) {
      return badRequest(e.message, code: e.code);
    }
    return Response.ok(jsonEncode(appDb.backupStatus()), headers: _json);
  });

  router.post('/create', (Request request) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    try {
      final path = await appDb.createBackup();
      // 1.31.0: copy it off-site in the background (if turned on).
      final cloud = cloudOf[appDb];
      if (cloud != null) unawaited(cloud.syncNow(actor: (request.context['user'] as AppUser).username));
      SecurityAudit.record(appDb.db, 'BACKUP_CREATED', actor: (request.context['user'] as AppUser).username,
          ip: clientIp(request), target: path.split(RegExp(r'[\\/]')).last);
      return Response.ok(jsonEncode({'ok': true, 'path': path}), headers: _json);
    } catch (e) {
      notifyRoles(appDb.db, 'backup_failed', params: {'error': '$e'});
      return apiError(500, 'backup_failed', 'Backup failed: $e', {'detail': '$e'});
    }
  });

  router.get('/list', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(appDb.listBackups()), headers: _json);
  });

  router.post('/restore', (Request request) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = body['name'] as String? ?? '';
    // A second, explicit "yes" so a stray request can't wipe the data.
    if (body['confirm'] != true) {
      return badRequest('Restore must be confirmed', code: 'restore_not_confirmed');
    }
    try {
      final actor = (request.context['user'] as AppUser).username;
      final safety = await appDb.restoreBackup(name);
      sessions.resetAll();
      // The restored database has the backup's own security log: record
      // the restore in it, so the chain shows what happened.
      SecurityAudit.record(appDb.db, 'BACKUP_RESTORED', actor: actor, ip: clientIp(request), target: name,
          detail: {'safetyBackup': safety.split(RegExp(r'[\\/]')).last});
      return Response.ok(jsonEncode({'ok': true, 'restored': name, 'safetyBackup': safety}),
          headers: _json);
    } on BackupException catch (e) {
      return badRequest(e.message, code: e.code);
    }
  });

  return router;
}
