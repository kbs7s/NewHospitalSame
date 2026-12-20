import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// Admin switches for what happens when a patient is registered, stored
/// in app_settings. On by default.
const printSettingKeys = {
  'printOnRegister': 'print_on_register',
  'whatsappOnRegister': 'whatsapp_on_register',
};

/// The print settings. The browser prints on the printer of the PC in
/// front of it.
///
///   GET  /api/print/settings              (any signed-in user)
///   PUT  /api/print/settings              (Admin) { printOnRegister?, whatsappOnRegister? }
Router printRoutes(AppDatabase appDb) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;

  Map<String, bool> settings() => {for (final e in printSettingKeys.entries) e.key: appDb.setting(e.value) != '0'};

  router.get('/settings', (Request request) {
    if (userOf(request) == null) return unauthorized();
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final body = jsonDecode(await request.readAsString()) as Map;
    for (final MapEntry(:key, value: column) in printSettingKeys.entries) {
      if (!body.containsKey(key)) continue;
      final v = body[key];
      if (v is! bool) return badRequest('$key must be true or false', code: 'invalid_input');
      appDb.putSetting(column, v ? '1' : '0');
    }
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  return router;
}
