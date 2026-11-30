import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// What the screen may show, in order. Never a diagnosis, phone or money:
/// there is no column for them to be chosen.
const displayColumns = ['name', 'room', 'doctor', 'status', 'admitted'];

/// Shown until Admin chooses.
const defaultDisplayColumns = ['name', 'room', 'doctor', 'status'];

const _settingsKey = 'display_settings';

/// The patients screen (1.16.0): the Display role, a TV or monitor in a
/// corridor or waiting room, shows the patients in hospital now. Read
/// only; the role reaches nothing else (see displayGate).
///
///   GET /api/display/board      { columns, pageSeconds, generatedAt, patients: [{name?, room?, floor?, doctor?, status?, admitted?}] }
///   GET /api/display/settings   (Admin, Display)  PUT (Admin) { columns: [...], pageSeconds }
Router displayRoutes(Database db) {
  final router = Router();

  Map<String, Object> settings() {
    final raw = db.select('SELECT value FROM app_settings WHERE key = ?;', [_settingsKey]).firstOrNull?['value'];
    var columns = defaultDisplayColumns;
    var pageSeconds = 15;
    if (raw is String) {
      try {
        final v = jsonDecode(raw) as Map;
        columns = [
          for (final c in displayColumns)
            if ((v['columns'] as List).contains(c)) c
        ];
        pageSeconds = (v['pageSeconds'] as num?)?.toInt() ?? pageSeconds;
      } catch (_) {}
    }
    if (columns.isEmpty) columns = defaultDisplayColumns;
    return {'columns': columns, 'pageSeconds': pageSeconds};
  }

  Response? allow(Request r, List<String> roles) {
    final u = r.context['user'] as AppUser?;
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  router.get('/board', (Request request) {
    final denied = allow(request, ['Admin', 'Display']);
    if (denied != null) return denied;
    final s = settings();
    final cols = s['columns'] as List<String>;
    final rows = db.select('''
      SELECT p_name, room_number, floor, doctor_name, in_surgery, time_in FROM patients
      WHERE hidden = 0 AND discharged = 0
      ORDER BY CASE WHEN room_number IS NULL OR room_number = '' THEN 1 ELSE 0 END, floor, room_number, p_name;
    ''');
    String status(Row r) =>
        r['in_surgery'] == 1 ? 'surgery' : ((r['room_number'] as String? ?? '').isEmpty ? 'waiting_room' : 'floor');
    return Response.ok(
        jsonEncode({
          ...s,
          'generatedAt': DateTime.now().toUtc().toIso8601String(),
          'patients': [
            for (final r in rows)
              {
                if (cols.contains('name')) 'name': r['p_name'],
                if (cols.contains('room')) ...{'room': r['room_number'], 'floor': r['floor']},
                if (cols.contains('doctor')) 'doctor': r['doctor_name'],
                if (cols.contains('status')) 'status': status(r),
                if (cols.contains('admitted')) 'admitted': r['time_in'],
              }
          ],
        }),
        headers: {..._json, 'cache-control': 'no-store'});
  });

  router.get('/settings', (Request request) {
    final denied = allow(request, ['Admin', 'Display']);
    if (denied != null) return denied;
    return Response.ok(jsonEncode({...settings(), 'available': displayColumns}), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final cols = [for (final c in body['columns'] as List) '$c'];
    if (cols.isEmpty || cols.any((c) => !displayColumns.contains(c))) {
      return badRequest('columns must be some of: ${displayColumns.join(', ')}', code: 'invalid_display_columns');
    }
    final page = (body['pageSeconds'] as num?)?.toInt() ?? 15;
    if (page < 5 || page > 120) return badRequest('pageSeconds must be 5–120', code: 'invalid_display_page');
    db.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;', [
      _settingsKey,
      jsonEncode({
        'columns': [
          for (final c in displayColumns)
            if (cols.contains(c)) c
        ],
        'pageSeconds': page
      })
    ]);
    return Response.ok(jsonEncode({...settings(), 'available': displayColumns}), headers: _json);
  });

  return router;
}
