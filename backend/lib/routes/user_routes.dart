import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/passwords.dart';
import '../utils/sessions.dart';
import '../security/security.dart';

const _json = {'content-type': 'application/json'};

const validRoles = AppDatabase.roles;

Router userRoutes(Database db, SessionStore sessions) {
  final router = Router();

  int adminCount() =>
      db.select("SELECT COUNT(*) AS c FROM users WHERE role = 'Admin';").first['c'] as int;

  String? roleOf(String id) {
    final rows = db.select('SELECT role FROM users WHERE id = ?;', [id]);
    return rows.isEmpty ? null : rows.first['role'] as String;
  }

  // 1.38.0: the maintenance account is invisible to the other Admins:
  // to them it does not exist (404), so they cannot change or delete it.
  bool hiddenFrom(AppUser caller, String id) =>
      !caller.maintenance &&
      db.select('SELECT 1 FROM users WHERE id = ? AND maintenance = 1;', [int.tryParse(id) ?? -1]).isNotEmpty;

  // GET /api/users  (Admin only)
  router.get('/', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final rows = db.select(
        'SELECT id, username, role, must_change_password, maintenance FROM users'
        '${user.maintenance ? '' : ' WHERE maintenance = 0'} ORDER BY username;');
    final users = rows.map((r) => AppUser.fromRow(r).toJson()).toList();
    return Response.ok(jsonEncode(users), headers: _json);
  });

  // POST /api/users  (Admin only) { username, password, role }
  router.post('/', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    final username = (body['username'] as String? ?? '').trim();
    final password = body['password'] as String? ?? '';
    final role = body['role'] as String? ?? 'Member';

    if (username.isEmpty || password.isEmpty) {
      return badRequest('Username and password are required', code: 'username_password_required');
    }
    if (!validRoles.contains(role)) {
      return badRequest('Role must be one of: ${validRoles.join(', ')}', code: 'invalid_role');
    }
    final short = SecurityPolicy.checkPassword(db, password);
    if (short != null) return short;

    // Hashing runs off the main thread (see Passwords.hashAsync).
    final hash = await Passwords.hashAsync(password);
    try {
      db.execute(
        'INSERT INTO users (username, password_hash, role) VALUES (?, ?, ?);',
        [username, hash, role],
      );
    } on SqliteException {
      return apiError(409, 'username_taken', 'Username already exists');
    }

    return Response(201, body: '{"ok":true}', headers: _json);
  });

  // POST /api/users/me/password  (any logged-in user) — self-service
  // password change, requires the current password for verification.
  router.post('/me/password', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final body = jsonDecode(await request.readAsString()) as Map;
    final currentPassword = body['currentPassword'] as String? ?? '';
    final newPassword = body['newPassword'] as String? ?? '';

    // 400s carry a `code` so the app can show its own translated text.
    Response reject(String code, String message) => badRequest(message, code: code);

    // 1.30.0: the minimum length is a security setting (default 8).
    final short = SecurityPolicy.checkPassword(db, newPassword, code: 'too_short');
    if (short != null) return short;

    final rows = db.select('SELECT password_hash FROM users WHERE id = ?;', [user.id]);
    if (rows.isEmpty) {
      return notFound('User not found', code: 'user_not_found');
    }
    if (!await Passwords.verifyAsync(currentPassword, rows.first['password_hash'] as String)) {
      // 400, not 401: a 401 means "your session expired" to the app.
      return reject('wrong_current', 'Current password is incorrect');
    }
    if (newPassword == currentPassword) {
      return reject('same_password', 'New password must be different from the current one');
    }

    final hash = await Passwords.hashAsync(newPassword);
    db.execute('UPDATE users SET password_hash = ?, must_change_password = 0 WHERE id = ?;', [hash, user.id]);
    // Sign out this account's other devices, keep this one signed in.
    sessions.revokeAllFor(user.id, exceptToken: bearerToken(request));
    return Response.ok('{"ok":true}', headers: _json);
  });

  // PUT /api/users/:id  (Admin only) { password? , role? }
  router.put('/<id>', (Request request, String id) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final currentRole = roleOf(id);
    if (currentRole == null || hiddenFrom(user, id)) return notFound('User not found', code: 'user_not_found');

    final body = jsonDecode(await request.readAsString()) as Map;
    final newRole = body['role'] as String?;
    if (newRole != null) {
      if (!validRoles.contains(newRole)) {
        return badRequest('Role must be one of: ${validRoles.join(', ')}', code: 'invalid_role');
      }
      if (newRole != 'Admin' &&
          db.select('SELECT 1 FROM users WHERE id = ? AND maintenance = 1;', [int.tryParse(id) ?? -1]).isNotEmpty) {
        return badRequest('The maintenance account stays an Admin', code: 'maintenance_is_admin');
      }
      if (currentRole == 'Admin' && newRole != 'Admin' && adminCount() <= 1) {
        return badRequest('Cannot remove the last Admin account', code: 'last_admin');
      }
    }
    final newPassword = body['password'] as String?;
    if (newPassword != null && newPassword.isNotEmpty) {
      final short = SecurityPolicy.checkPassword(db, newPassword);
      if (short != null) return short;
      // The Admin knows this password, so the user must replace it at
      // their next sign-in.
      final hash = await Passwords.hashAsync(newPassword);
      db.execute('UPDATE users SET password_hash = ?, must_change_password = 1 WHERE id = ?;', [hash, id]);
      // A reset password should sign that person out everywhere.
      sessions.revokeAllFor(int.parse(id));
    }
    if (newRole != null) {
      db.execute('UPDATE users SET role = ? WHERE id = ?;', [newRole, id]);
    }
    return Response.ok('{"ok":true}', headers: _json);
  });

  // DELETE /api/users/:id  (Admin only)
  router.delete('/<id>', (Request request, String id) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final role = roleOf(id);
    if (role == null || hiddenFrom(user, id)) return notFound('User not found', code: 'user_not_found');
    if ('${user.id}' == id) return badRequest('You cannot delete your own account', code: 'cannot_delete_self');
    if (role == 'Admin' && adminCount() <= 1) {
      return badRequest('Cannot delete the last Admin account', code: 'last_admin');
    }

    sessions.revokeAllFor(int.parse(id));
    db.execute('DELETE FROM users WHERE id = ?;', [id]);
    return Response.ok('{"ok":true}', headers: _json);
  });

  return router;
}
