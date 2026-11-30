import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

// Whitelisted so the query param can never be used to inject an
// arbitrary column/table name into the SQL.
const _allowedFields = {
  'surgType': 'surg_type',
  'location': 'location',
  'pWork': 'p_work',
};

Router suggestionsRoutes(Database db) {
  final router = Router();

  // GET /api/suggestions?field=surgType|location|pWork
  // Returns distinct previously-entered values for that field, so the
  // patient form can offer autocomplete built from real history
  // instead of a separately admin-managed list.
  router.get('/', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final field = request.url.queryParameters['field'];
    final column = _allowedFields[field];
    if (column == null) {
      return badRequest('field must be one of: ${_allowedFields.keys.join(', ')}');
    }

    final rows = db.select('''
      SELECT DISTINCT $column as v FROM patients
      WHERE hidden = 0 AND $column IS NOT NULL AND $column != ''
      ORDER BY $column LIMIT 200;
    ''');

    return Response.ok(jsonEncode(rows.map((r) => r['v']).toList()), headers: _json);
  });

  return router;
}
