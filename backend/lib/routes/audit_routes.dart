import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';


Router auditRoutes(Database db) {
  final router = Router();

  // GET /api/audit?limit=&offset=  (Admin only) — sign-in attempts,
  // newest first, paged (see utils/paging.dart; first page 200).
  router.get('/', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final page = Paging.of(request, defaultLimit: 200);
    final total = db.select('SELECT COUNT(*) AS n FROM login_audit;').first['n'] as int;
    final rows = db.select(
      'SELECT * FROM login_audit ORDER BY timestamp DESC, audit_id DESC ${page.sql};',
      page.args,
    );
    final audit = rows
        .map((r) => {
              'auditId': r['audit_id'],
              'username': r['username'],
              'timestamp': r['timestamp'],
              'status': r['status'],
            })
        .toList();

    return page.respond(audit, total);
  });

  // GET /api/audit/edits?limit=&offset=  (Admin only) — changes Admin
  // made in parts other roles own (1.10.0), newest first.
  router.get('/edits', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final page = Paging.of(request, defaultLimit: 200);
    final total = db.select('SELECT COUNT(*) AS n FROM edit_log;').first['n'] as int;
    final rows = db.select('SELECT * FROM edit_log ORDER BY at DESC, id DESC ${page.sql};', page.args);
    return page.respond([
      for (final r in rows)
        {'id': r['id'], 'at': r['at'], 'username': r['username'], 'area': r['area'], 'ref': r['ref'], 'details': r['details']}
    ], total);
  });

  return router;
}
