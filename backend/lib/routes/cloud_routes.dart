import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../cloud/cloud_service.dart';
import '../cloud/google_auth.dart';
import '../models/user.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// 1.31.0: Firebase add-on.
///
/// Admin (`/api/cloud`):
///   GET    /status                 settings, key (account e-mail and project only), off-site and push state
///   PUT    /settings               { bucket?, prefix?, offsiteEnabled?, pushEnabled?, web? }      [step-up]
///   POST   /credentials            { text }  the service-account JSON key file                      [step-up]
///   DELETE /credentials                                                                             [step-up]
///   POST   /offsite/upload-now     copy the newest encrypted backup now
///   POST   /push/test              a test message to my own registered devices
///
/// Everyone (`/api/push`):
///   GET    /config                 the public Firebase web config (or enabled: false)
///   POST   /register               { token, platform: web|android|ios, lang: ar|en }
///   POST   /unregister             { token }
Router cloudRoutes(CloudService cloud) {
  final router = Router();
  final sec = cloud.sec;

  AppUser? me(Request r) => r.context['user'] as AppUser?;
  Response ok(Object? b) => Response.ok(jsonEncode(b), headers: _json);
  Future<Map> body(Request r) async {
    final t = await r.readAsString();
    if (t.trim().isEmpty) return {};
    final v = jsonDecode(t);
    return v is Map ? v : {};
  }

  Response? adminOnly(Request r) {
    final u = me(r);
    if (u == null) return unauthorized();
    if (u.role != 'Admin' || u.preview) return forbidden();
    return null;
  }

  Map<String, Object?> status() {
    final a = cloud.account;
    return {
      ...cloud.settings,
      'credentials': a == null ? null : {'clientEmail': a.clientEmail, 'projectId': a.projectId},
      'offsite': cloud.offsiteStatus,
      'push': {
        'devices': cloud.appDb.db.select('SELECT COUNT(*) AS n FROM push_devices;').first['n'],
        'webReady': cloud.webConfig['enabled'] == true,
      },
    };
  }

  router.get('/cloud/status', (Request r) {
    final d = adminOnly(r);
    if (d != null) return d;
    return ok(status());
  });

  router.put('/cloud/settings', (Request r) async {
    final d = adminOnly(r);
    if (d != null) return d;
    final b = await body(r);
    final err = cloud.updateSettings(b);
    if (err != null) return badRequest(err, code: 'invalid_input');
    sec.audit(r, 'CLOUD_SETTINGS', detail: {for (final k in b.keys) '$k': k == 'web' ? 'changed' : b[k]});
    return ok(status());
  });

  router.post('/cloud/credentials', (Request r) async {
    final d = adminOnly(r);
    if (d != null) return d;
    final b = await body(r);
    try {
      final a = cloud.setCredentials('${b['text'] ?? ''}');
      sec.audit(r, 'CLOUD_KEY_SAVED', target: a.clientEmail);
      return ok(status());
    } on FormatException catch (e) {
      return badRequest(e.message, code: 'cloud_key_invalid');
    }
  });

  router.delete('/cloud/credentials', (Request r) {
    final d = adminOnly(r);
    if (d != null) return d;
    cloud.removeCredentials();
    sec.audit(r, 'CLOUD_KEY_REMOVED');
    return ok(status());
  });

  router.post('/cloud/offsite/upload-now', (Request r) async {
    final d = adminOnly(r);
    if (d != null) return d;
    final s = cloud.settings;
    if ((s['bucket'] as String).isEmpty || cloud.account == null) {
      return badRequest('Set the bucket and the service-account key first', code: 'cloud_not_configured');
    }
    if (s['offsiteEnabled'] != true) return badRequest('Turn on off-site copies first', code: 'cloud_offsite_off');
    return ok(await cloud.syncNow(actor: me(r)!.username));
  });

  router.post('/cloud/push/test', (Request r) async {
    final d = adminOnly(r);
    if (d != null) return d;
    if (cloud.account == null) return badRequest('Save the service-account key first', code: 'cloud_not_configured');
    try {
      return ok({'sent': await cloud.sendTest(me(r)!.id)});
    } on CloudException catch (e) {
      return badRequest(e.message, code: e.code);
    }
  });

  // ---- every signed-in user --------------------------------------

  router.get('/push/config', (Request r) {
    if (me(r) == null) return unauthorized();
    return ok(cloud.webConfig);
  });

  router.post('/push/register', (Request r) async {
    final u = me(r);
    if (u == null) return unauthorized();
    if (u.preview) return forbidden();
    final b = await body(r);
    final token = '${b['token'] ?? ''}'.trim();
    final platform = '${b['platform'] ?? 'web'}';
    final lang = b['lang'] == 'en' ? 'en' : 'ar';
    if (token.length < 20 || token.length > 4096 || !RegExp(r'^[A-Za-z0-9_:\-.]+$').hasMatch(token)) {
      return badRequest('Not a device token', code: 'invalid_input');
    }
    if (!const {'web', 'android', 'ios'}.contains(platform)) return badRequest('Unknown platform', code: 'invalid_input');
    cloud.registerDevice(u.id, token, platform, lang);
    sec.audit(r, 'PUSH_DEVICE_ADDED', detail: {'platform': platform});
    return ok({'ok': true});
  });

  router.post('/push/unregister', (Request r) async {
    final u = me(r);
    if (u == null) return unauthorized();
    final b = await body(r);
    return ok({'ok': cloud.unregisterDevice(u.id, '${b['token'] ?? ''}')});
  });

  return router;
}
