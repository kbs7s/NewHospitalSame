import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/room.dart';
import '../models/user.dart';
import '../utils/sessions.dart';
import '../utils/edit_rules.dart';

const _json = {'content-type': 'application/json'};

Router roomRoutes(Database db) {
  final router = Router();

  int occupiedCount(String roomNumber, String floor) {
    final rows = db.select(
      "SELECT COUNT(*) as c FROM patients "
      "WHERE hidden = 0 AND discharged = 0 AND room_number = ? AND floor = ?;",
      [roomNumber, floor],
    );
    return rows.first['c'] as int;
  }

  // GET /api/rooms?includeInactive=true — every room with its live
  // occupancy (assigned, non-hidden patients vs. bed_count).
  router.get('/', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final includeInactive = request.url.queryParameters['includeInactive'] == 'true';
    final sql = includeInactive
        ? 'SELECT * FROM rooms ORDER BY floor, room_number;'
        : 'SELECT * FROM rooms WHERE active = 1 ORDER BY floor, room_number;';
    final rows = db.select(sql);

    final rooms = rows.map((r) {
      final occupied = occupiedCount(r['room_number'] as String, r['floor'] as String);
      return Room.fromRow(r, occupied: occupied).toJson();
    }).toList();

    return Response.ok(jsonEncode(rooms), headers: _json);
  });

  // POST /api/rooms  (Room manager; Admin, logged)  { roomNumber, floor, bedCount }
  router.post('/', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin' && !roomManagers.contains(user.role)) return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    final roomNumber = (body['roomNumber'] as String? ?? '').trim();
    final floor = (body['floor'] as String? ?? '').trim();
    if (roomNumber.isEmpty || floor.isEmpty) {
      return badRequest('Room number and floor are required', code: 'room_floor_required');
    }
    final rate = body['dailyRate'];
    if (rate != null && (rate is! int || rate < 0)) {
      return badRequest('The daily rate must be a whole number ≥ 0', code: 'invalid_amount');
    }
    db.execute(
      'INSERT INTO rooms (room_number, floor, bed_count, daily_rate) VALUES (?, ?, ?, ?);',
      [roomNumber, floor, body['bedCount'] ?? 1, rate],
    );
    final rows = db.select('SELECT * FROM rooms WHERE id = last_insert_rowid();');
    logAdminEdit(db, user, 'rooms', '${rows.first['id']}', 'added $roomNumber · $floor');
    return Response(201,
        body: jsonEncode(Room.fromRow(rows.first).toJson()), headers: _json);
  });

  // PUT /api/rooms/:id  (Room manager; Admin, logged)  { roomNumber?, floor?, bedCount?, active? }
  router.put('/<id>', (Request request, String id) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin' && !roomManagers.contains(user.role)) return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    if (body['roomNumber'] != null) {
      db.execute('UPDATE rooms SET room_number = ? WHERE id = ?;', [body['roomNumber'], id]);
    }
    if (body['floor'] != null) {
      db.execute('UPDATE rooms SET floor = ? WHERE id = ?;', [body['floor'], id]);
    }
    if (body['bedCount'] != null) {
      db.execute('UPDATE rooms SET bed_count = ? WHERE id = ?;', [body['bedCount'], id]);
    }
    if (body['active'] != null) {
      db.execute('UPDATE rooms SET active = ? WHERE id = ?;',
          [(body['active'] as bool) ? 1 : 0, id]);
    }
    // The nightly charge on the stay invoice (null or 0: not charged).
    if (body.containsKey('dailyRate')) {
      final rate = body['dailyRate'];
      if (rate != null && (rate is! int || rate < 0)) {
        return badRequest('The daily rate must be a whole number ≥ 0', code: 'invalid_amount');
      }
      db.execute('UPDATE rooms SET daily_rate = ? WHERE id = ?;', [rate, id]);
    }

    final rows = db.select('SELECT * FROM rooms WHERE id = ?;', [id]);
    if (rows.isEmpty) {
      return notFound('Room not found', code: 'room_not_found');
    }
    logAdminEdit(db, user, 'rooms', id, 'changed ${body.keys.join(', ')}');
    final occupied = occupiedCount(
        rows.first['room_number'] as String, rows.first['floor'] as String);
    return Response.ok(jsonEncode(Room.fromRow(rows.first, occupied: occupied).toJson()),
        headers: _json);
  });

  // DELETE /api/rooms/:id  (Room manager; Admin, logged) — soft delete
  router.delete('/<id>', (Request request, String id) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin' && !roomManagers.contains(user.role)) return forbidden();

    db.execute('UPDATE rooms SET active = 0 WHERE id = ?;', [id]);
    logAdminEdit(db, user, 'rooms', id, 'removed');
    return Response.ok('{"ok":true}', headers: _json);
  });

  return router;
}
