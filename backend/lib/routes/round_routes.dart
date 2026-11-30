import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/blood.dart' show localDay;
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// Who marks an inpatient as examined on the day's round (1.21.0).
// 1.24.3: specialist doctors take rounds too.
const roundTakers = ['Admin', 'Doctor', 'ResidentDoctor'];

/// Who sees the rounds (the mark is also on every patient as `lastRound`).
const roundReaders = ['Admin', 'ResidentDoctor', 'Doctor', 'Nurse', 'RoomManager', 'Reception'];

/// The resident doctor's round ("فحص الطبيب المقيم", 1.21.0): each time an
/// inpatient is examined, with an optional note. The mark is the day's
/// (the server PC's date): every inpatient starts the next day
/// "not examined", and the earlier days stay as the patient's history.
///
///   GET  /api/rounds?pid=     the patient's rounds, newest first
///   POST /api/rounds          { pid, note? }
Router roundRoutes(Database db) {
  final router = Router();

  Response? allow(Request r, List<String> roles) {
    final user = r.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!roles.contains(user.role)) return forbidden();
    return null;
  }

  Map<String, Object?> toJson(Row r) => {
        'id': r['id'],
        'pid': r['pid'],
        'day': r['day'],
        'note': r['note'],
        'by': r['examined_by'],
        'at': r['examined_at'],
      };

  router.get('/', (Request request) {
    final denied = allow(request, roundReaders);
    if (denied != null) return denied;
    final pid = request.url.queryParameters['pid'] ?? '';
    final rows = db.select('SELECT * FROM ward_rounds WHERE pid = ? ORDER BY id DESC LIMIT 200;', [pid]);
    return Response.ok(jsonEncode([for (final r in rows) toJson(r)]), headers: _json);
  });

  router.post('/', (Request request) async {
    final denied = allow(request, roundTakers);
    if (denied != null) return denied;
    final user = request.context['user'] as AppUser;
    final body = jsonDecode(await request.readAsString()) as Map;
    final pid = '${body['pid'] ?? ''}'.trim();
    if (db.select('SELECT 1 FROM patients WHERE pid = ? AND hidden = 0;', [pid]).isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    var note = '${body['note'] ?? ''}'.trim();
    if (note.length > 1000) note = note.substring(0, 1000);
    db.execute('INSERT INTO ward_rounds (pid, day, note, examined_by) VALUES (?, ?, ?, ?);',
        [pid, localDay(), note.isEmpty ? null : note, user.username]);
    final row = db.select('SELECT * FROM ward_rounds WHERE id = ?;', [db.lastInsertRowId]).first;
    return Response(201, body: jsonEncode(toJson(row)), headers: _json);
  });

  return router;
}
