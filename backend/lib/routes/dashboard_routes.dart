import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/sessions.dart';
import 'patient_routes.dart' show patientSelect, patientJson;

const _json = {'content-type': 'application/json'};

Router dashboardRoutes(Database db) {
  final router = Router();

  int count(String where, [List<Object?> args = const []]) {
    final rows = db.select('SELECT COUNT(*) as c FROM patients WHERE $where;', args);
    return rows.first['c'] as int;
  }

  // GET /api/dashboard/summary — today's admissions, current surgery
  // count, room-assignment status, and occupied-room count. Any
  // logged-in user can view it (it's read-only aggregate counts, no
  // per-patient detail).
  router.get('/summary', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    // "Today" is the server PC's local day, not UTC — otherwise
    // admissions after midnight local time land on the wrong day.
    // Every registration counts, even if since discharged.
    //
    // The day boundaries are computed here in Dart rather than with
    // SQLite's 'localtime' modifier, because the SQLite build bundled
    // by the sqlite3 package on Windows doesn't support it (returns NULL).
    final now = DateTime.now();
    final dayStart = DateTime(now.year, now.month, now.day);
    final todayAdmissions = count(
        'hidden = 0 AND created_at >= ? AND created_at < ?',
        [sqliteUtc(dayStart), sqliteUtc(dayStart.add(const Duration(days: 1)))]);
    // Discharged today (time_out is stamped in UTC like created_at).
    final todayDischarges = count(
        'hidden = 0 AND discharged = 1 AND time_out >= ? AND time_out < ?',
        [sqliteUtc(dayStart), sqliteUtc(dayStart.add(const Duration(days: 1)))]);
    // Everything else describes who is in the hospital right now, so
    // discharged patients are excluded.
    const active = 'hidden = 0 AND discharged = 0';
    final inSurgeryCount = count('$active AND in_surgery = 1');
    final assignedCount = count(
        "$active AND room_number IS NOT NULL AND room_number != ''");
    final unassignedCount = count(
        "$active AND (room_number IS NULL OR room_number = '')");
    final totalActive = count(active);

    final occupiedRoomsRows = db.select('''
      SELECT COUNT(DISTINCT room_number || '|' || floor) as c FROM patients
      WHERE hidden = 0 AND discharged = 0 AND room_number IS NOT NULL AND room_number != '';
    ''');
    final occupiedRooms = occupiedRoomsRows.first['c'] as int;

    return Response.ok(
      jsonEncode({
        'todayAdmissions': todayAdmissions,
        'todayDischarges': todayDischarges,
        'inSurgeryCount': inSurgeryCount,
        'assignedCount': assignedCount,
        'unassignedCount': unassignedCount,
        'totalActive': totalActive,
        'occupiedRooms': occupiedRooms,
        // The Overview's "Recent admissions": the newest registrations,
        // even if since discharged (IDs are time-based).
        'recent': [
          for (final r in db.select('$patientSelect WHERE p.hidden = 0 ORDER BY p.pid DESC LIMIT 6;'))
            patientJson(r, user),
        ],
      }),
      headers: _json,
    );
  });

  return router;
}
