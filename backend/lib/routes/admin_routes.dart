import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/blood.dart' show bloodAlerts, todaysCheck;
import '../utils/notify.dart';
import '../utils/role_access.dart';
import '../utils/sessions.dart';
import '../utils/dept_home.dart';

const _json = {'content-type': 'application/json'};

/// The roles shown on the Admin home, in this order.
const dashboardRoles = [
  'Reception', 'Doctor', 'ResidentDoctor', 'Nurse', 'Lab', 'Radiology', 'Billing', 'Writer', 'RoomManager', 'Accountant',
  'Insurance', 'Theatre', 'Pharmacist', 'Display', 'Admin',
];

/// The Admin dashboard by role (1.12.0), all Admin only:
///   GET  /api/admin/roles                one card per role: users, online now, today's numbers, alerts
///   GET  /api/admin/roles/:role          its users (last seen), access switches, notification types
///   PUT  /api/admin/roles/:role/access   { feature: bool, … }
///   POST /api/admin/roles/:role/access/reset
///   POST /api/admin/users/:id/disable    { disabled: bool } (also signs them out)
///   POST /api/admin/users/:id/signout    ends every session of that account now
///   POST /api/admin/preview              { role } → a read-only token for "View as this role"
/// And for everyone: GET /api/access → the signed-in role's switches;
/// GET /api/home-stats → the numbers of the signed-in role's card (1.13.0).
Router adminRoutes(Database db, SessionStore sessions) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? adminOnly(Request r) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (u.role != 'Admin' || u.preview) return forbidden();
    return null;
  }

  int count(String sql, [List<Object?> args = const []]) => (db.select(sql, args).first.values.first as int?) ?? 0;

  final online = "datetime('now', '-5 minutes')";

  /// Today's local day as UTC bounds, for columns stamped with datetime('now').
  List<String> todayUtc() {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    return [sqliteUtc(start), sqliteUtc(start.add(const Duration(days: 1)))];
  }

  String localDay() {
    final d = DateTime.now();
    return '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
  }

  /// Two or three live numbers about each role's work today, and how
  /// many things need its attention (the red badge).
  (Map<String, num>, int) metrics(String role) {
    final day = todayUtc();
    final now = sqliteUtc(DateTime.now());
    const active = 'hidden = 0 AND discharged = 0';
    switch (role) {
      case 'Reception':
        return ({
          'registrationsToday': count('SELECT COUNT(*) FROM patients WHERE hidden = 0 AND created_at >= ? AND created_at < ?;', day),
          'inHospital': count('SELECT COUNT(*) FROM patients WHERE $active;'),
        }, 0);
      case 'Doctor':
        return ({
          'inSurgery': count('SELECT COUNT(*) FROM patients WHERE $active AND in_surgery = 1;'),
          // 1.16.0: no OR booking any more; the patients in hospital instead.
          'inHospital': count('SELECT COUNT(*) FROM patients WHERE $active;'),
        }, 0);
      case 'ResidentDoctor':
        // 1.16.0: every inpatient's care; today's orders.
        return ({
          'inHospital': count('SELECT COUNT(*) FROM patients WHERE $active;'),
          'ordersToday': count("SELECT COUNT(*) FROM nurse_tasks WHERE created_by_role = 'ResidentDoctor' "
              'AND created_at >= ? AND created_at < ?;', day),
        }, 0);
      case 'Theatre':
        // 1.17.0: who is in the operating room now, and today's surgeries.
        return ({
          'inTheatre': count("SELECT COUNT(*) FROM theatre_records WHERE status = 'open';"),
          'surgeriesToday': count('SELECT COUNT(*) FROM theatre_records WHERE op_day = ?;', [localDay()]),
        }, 0);
      case 'Pharmacist':
        // 1.18.0: today's prescriptions and their cash.
        return ({
          'rxToday': count('SELECT COUNT(*) FROM pharmacy_rx WHERE day = ? AND cancelled = 0;', [localDay()]),
          'pharmacyCashToday': count(
              "SELECT COALESCE(SUM(total), 0) FROM pharmacy_rx WHERE day = ? AND cancelled = 0 AND status = 'cash';",
              [localDay()]),
        }, 0);
      case 'Display':
        // 1.16.0: the patients screen shows everyone in hospital.
        return ({'inHospital': count('SELECT COUNT(*) FROM patients WHERE $active;')}, 0);
      case 'Nurse':
        final overdue = count("SELECT COUNT(*) FROM nurse_tasks t JOIN patients p ON p.pid = t.pid "
            "WHERE t.status = 'open' AND t.due_at IS NOT NULL AND t.due_at < ? AND p.discharged = 0;", [now]);
        return ({
          'overdueTasks': overdue,
          'noRoom': count("SELECT COUNT(*) FROM patients WHERE $active AND (room_number IS NULL OR room_number = '');"),
        }, overdue);
      case 'Lab':
        final bloodBad = count('SELECT COUNT(*) FROM blood_units;') == 0
            ? 0
            : bloodAlerts(db).where((a) => a['kind'] == 'bad').length;
        return ({
          'pendingOrders': count("SELECT COUNT(*) FROM lab_orders WHERE status = 'ordered';"),
          'resultsToday': count("SELECT COUNT(*) FROM lab_orders WHERE status = 'resulted' AND resulted_at >= ? AND resulted_at < ?;", day),
          'bloodCheckDone': count('SELECT COUNT(*) FROM blood_units;') == 0 || todaysCheck(db) != null ? 1 : 0,
        }, bloodBad);
      case 'Radiology':
        final urgent = count("SELECT COUNT(*) FROM radiology_orders WHERE status IN ('ordered', 'done') AND priority = 'urgent';");
        return ({
          'pendingExams': count("SELECT COUNT(*) FROM radiology_orders WHERE status IN ('ordered', 'done');"),
          'reportsToday': count("SELECT COUNT(*) FROM radiology_orders WHERE status = 'reported' AND reported_at >= ? AND reported_at < ?;", day),
        }, urgent);
      case 'Billing':
        return ({
          'openShifts': count('SELECT COUNT(*) FROM cash_shifts WHERE closed_at IS NULL;'),
          'unpaidInvoices': count("SELECT COUNT(*) FROM invoices WHERE status IN ('unpaid', 'partial');"),
        }, count("SELECT COUNT(*) FROM invoices WHERE discount_status = 'pending';"));
      case 'Writer':
        // 1.25.0: licenses to renew (ended, or within their reminder days).
        final leavesDue = count(
            'SELECT COUNT(*) FROM hospital_licenses WHERE renewed_by IS NULL AND julianday(end_day) - julianday(?) <= remind_days;',
            [localDay()]);
        return ({
          'lettersToday': count("SELECT COUNT(*) FROM letters WHERE created_at >= ? AND created_at < ?;", day),
          'drafts': count("SELECT COUNT(*) FROM letters WHERE status = 'draft';"),
          'licensesDue': leavesDue,
        }, leavesDue);
      case 'RoomManager':
        final beds = count('SELECT COALESCE(SUM(bed_count), 0) FROM rooms WHERE active = 1;');
        final used = count("SELECT COUNT(*) FROM patients WHERE $active AND room_number IS NOT NULL AND room_number != '';");
        return ({
          'freeBeds': beds - used < 0 ? 0 : beds - used,
          'waitingForRoom': count("SELECT COUNT(*) FROM patients WHERE $active AND (room_number IS NULL OR room_number = '');"),
        }, 0);
      case 'Accountant':
        return ({
          'sheetsToday': count('SELECT COUNT(*) FROM acc_sheets WHERE day = ?;', [localDay()]),
          'sheetsThisMonth': count('SELECT COUNT(*) FROM acc_sheets WHERE day LIKE ?;', ['${localDay().substring(0, 7)}%']),
        }, 0);
      case 'Insurance':
        return ({
          'casesToday': count("SELECT COUNT(*) FROM ins_cases WHERE deleted_at IS NULL AND status != 'ملغاة' AND day = ?;", [localDay()]),
          'casesThisMonth': count("SELECT COUNT(*) FROM ins_cases WHERE deleted_at IS NULL AND status != 'ملغاة' AND day LIKE ?;",
              ['${localDay().substring(0, 7)}%']),
        }, count("SELECT COUNT(*) FROM ins_cases WHERE deleted_at IS NULL AND status != 'ملغاة' AND day = ? AND phone != '' AND wa_at IS NULL;",
            [localDay()]));
      case 'Admin':
        // 1.17.0: errors not yet marked fixed need attention too.
        final errors = count('SELECT COUNT(*) FROM error_log WHERE resolved = 0;');
        // 1.17.0: money changes waiting for Admin's approval.
        final changes = count("SELECT COUNT(*) FROM change_requests WHERE status = 'pending';");
        return ({
          'lockedAccounts': count('SELECT COUNT(*) FROM login_attempts WHERE locked_until > ?;', [now]),
          'discountsWaiting': count("SELECT COUNT(*) FROM invoices WHERE discount_status = 'pending';"),
          'changesWaiting': changes,
          'openErrors': errors,
        }, count('SELECT COUNT(*) FROM login_attempts WHERE locked_until > ?;', [now]) + errors + changes);
    }
    return (const {}, 0);
  }

  Map<String, dynamic> card(String role) {
    final (m, alerts) = metrics(role);
    return {
      'role': role,
      'users': count('SELECT COUNT(*) FROM users WHERE role = ?;', [role]),
      'disabled': count('SELECT COUNT(*) FROM users WHERE role = ? AND disabled = 1;', [role]),
      'online': count('''
        SELECT COUNT(DISTINCT s.user_id) FROM sessions s JOIN users u ON u.id = s.user_id
        WHERE u.role = ? AND s.preview_role IS NULL AND COALESCE(s.last_ping, s.last_seen) >= $online;
      ''', [role]),
      'metrics': m,
      'series': metricSeries(db, m.keys),
      'alerts': alerts,
      'restricted': accessFor(db, role).values.where((on) => !on).length,
    };
  }

  router.get('/admin/roles', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode([for (final r in dashboardRoles) card(r)]), headers: _json);
  });

  router.get('/admin/roles/<role>', (Request request, String role) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    if (!AppDatabase.roles.contains(role)) return notFound('Unknown role', code: 'not_found');
    final users = [
      for (final u in db.select('''
        SELECT u.id, u.username, u.must_change_password, u.disabled,
          (SELECT MAX(COALESCE(s.last_ping, s.last_seen)) FROM sessions s WHERE s.user_id = u.id AND s.preview_role IS NULL) AS last_seen,
          (SELECT COUNT(*) FROM sessions s WHERE s.user_id = u.id AND s.preview_role IS NULL) AS sessions
        FROM users u WHERE u.role = ?${userOf(request)!.maintenance ? '' : ' AND u.maintenance = 0'}
        ORDER BY u.username COLLATE NOCASE;
      ''', [role]))
        {
          'id': u['id'],
          'username': u['username'],
          'mustChangePassword': u['must_change_password'] == 1,
          'disabled': u['disabled'] == 1,
          'lastSeen': u['last_seen'],
          'sessions': u['sessions'],
          'online': u['last_seen'] != null &&
              (DateTime.tryParse('${(u['last_seen'] as String).replaceFirst(' ', 'T')}Z')
                      ?.isAfter(DateTime.now().toUtc().subtract(const Duration(minutes: 5))) ??
                  false),
        }
    ];
    return Response.ok(
        jsonEncode({
          ...card(role),
          'userList': users,
          'access': role == 'Admin'
              ? const []
              : [
                  for (final f in featuresFor(role))
                    {'feature': f.key, 'enabled': accessFor(db, role)[f.key], 'appOnly': f.appOnly}
                ],
          'notifications': [
            for (final t in notifyTypes)
              if (t.roles.contains(role)) {'type': t.type, 'enabled': notifyEnabled(db, t.type)}
          ],
          'accessLog': [
            for (final l in db.select('SELECT * FROM access_log WHERE role = ? ORDER BY id DESC LIMIT 50;', [role]))
              {'at': l['at'], 'username': l['username'], 'feature': l['feature'], 'enabled': l['enabled'] == 1}
          ],
        }),
        headers: _json);
  });

  router.put('/admin/roles/<role>/access', (Request request, String role) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    if (role == 'Admin') return badRequest('Admin cannot be restricted', code: 'admin_not_restricted');
    if (!AppDatabase.roles.contains(role)) return notFound('Unknown role', code: 'not_found');
    final b = jsonDecode(await request.readAsString()) as Map;
    final known = {for (final f in featuresFor(role)) f.key};
    for (final MapEntry(:key, :value) in b.entries) {
      if (!known.contains(key) || value is! bool) {
        return badRequest('Unknown switch for this role: $key', code: 'invalid_input');
      }
    }
    final current = accessFor(db, role);
    for (final MapEntry(:key, :value) in b.entries) {
      if (current[key] != value) setAccess(db, role, '$key', value as bool, userOf(request)!.username);
    }
    return Response.ok(jsonEncode(accessFor(db, role)), headers: _json);
  });

  router.post('/admin/roles/<role>/access/reset', (Request request, String role) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    resetAccess(db, role, userOf(request)!.username);
    return Response.ok(jsonEncode(accessFor(db, role)), headers: _json);
  });

  // 1.38.0: the other Admins cannot see the maintenance account.
  Row? userRow(String id, AppUser caller) => db.select(
      'SELECT id, username, role FROM users WHERE id = ?${caller.maintenance ? '' : ' AND maintenance = 0'};',
      [int.tryParse(id) ?? -1]).firstOrNull;

  router.post('/admin/users/<id>/disable', (Request request, String id) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final u = userRow(id, userOf(request)!);
    if (u == null) return notFound('User not found', code: 'user_not_found');
    final raw = await request.readAsString();
    final off = raw.trim().isEmpty ? true : ((jsonDecode(raw) as Map)['disabled'] != false);
    if (off && u['id'] == userOf(request)!.id) return badRequest('You cannot disable your own account', code: 'cannot_disable_self');
    if (off &&
        u['role'] == 'Admin' &&
        count("SELECT COUNT(*) FROM users WHERE role = 'Admin' AND disabled = 0;") <= 1) {
      return badRequest('Cannot disable the last Admin account', code: 'last_admin');
    }
    db.execute('UPDATE users SET disabled = ? WHERE id = ?;', [off ? 1 : 0, u['id']]);
    if (off) sessions.revokeAllFor(u['id'] as int);
    return Response.ok(jsonEncode({'id': u['id'], 'disabled': off}), headers: _json);
  });

  router.post('/admin/users/<id>/signout', (Request request, String id) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final u = userRow(id, userOf(request)!);
    if (u == null) return notFound('User not found', code: 'user_not_found');
    final n = count('SELECT COUNT(*) FROM sessions WHERE user_id = ? AND preview_role IS NULL;', [u['id']]);
    // Your own account: every other device, not this one.
    sessions.revokeAllFor(u['id'] as int, exceptToken: u['id'] == userOf(request)!.id ? bearerToken(request) : null);
    return Response.ok(jsonEncode({'id': u['id'], 'signedOut': n}), headers: _json);
  });

  router.post('/admin/preview', (Request request) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final role = '${(jsonDecode(await request.readAsString()) as Map)['role'] ?? ''}';
    if (!AppDatabase.roles.contains(role) || role == 'Admin') {
      return badRequest('Choose a role to preview', code: 'invalid_role');
    }
    final admin = userOf(request)!;
    final token = sessions.createSession(admin, previewRole: role);
    return Response.ok(
        jsonEncode({
          'token': token,
          'user': AppUser(id: admin.id, username: admin.username, role: role, preview: true).toJson(),
        }),
        headers: _json);
  });

  // Each department's home (1.14.0): its role card's numbers, 14 days of
  // counts and the month's top 5.
  router.get('/dept/<id>', (Request request, String id) {
    final u = userOf(request);
    if (u == null) return unauthorized();
    final d = deptHome(id);
    if (d == null) return notFound('Unknown department', code: 'not_found');
    if (u.role != 'Admin' && !d.roles.contains(u.role)) return forbidden();
    final (m, alerts) = metrics(d.metricsRole);
    return Response.ok(
        jsonEncode(
            {'dept': id, 'metrics': m, 'series': metricSeries(db, m.keys), 'alerts': alerts, ...deptSeries(db, d)}),
        headers: _json);
  });

  // Each role's home shows its own card's numbers (1.13.0).
  router.get('/home-stats', (Request request) {
    final u = userOf(request);
    if (u == null) return unauthorized();
    final (m, alerts) = metrics(u.role);
    return Response.ok(
        jsonEncode({'role': u.role, 'metrics': m, 'series': metricSeries(db, m.keys), 'alerts': alerts}),
        headers: _json);
  });

  router.get('/access', (Request request) {
    final u = userOf(request);
    if (u == null) return unauthorized();
    return Response.ok(
        jsonEncode({'role': u.role, 'preview': u.preview, 'features': u.role == 'Admin' ? const {} : accessFor(db, u.role)}),
        headers: _json);
  });

  return router;
}
