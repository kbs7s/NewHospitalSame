import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'db.dart';
import 'utils/server_log.dart';
import 'utils/sessions.dart';
import 'version.dart';
import 'routes/auth_routes.dart';
import 'routes/patient_routes.dart';
import 'routes/user_routes.dart';
import 'routes/audit_routes.dart';
import 'routes/doctor_routes.dart';
import 'routes/room_routes.dart';
import 'routes/dashboard_routes.dart';
import 'routes/whatsapp_routes.dart';
import 'routes/backup_routes.dart';
import 'routes/reports_routes.dart';
import 'routes/suggestions_routes.dart';
import 'routes/settings_routes.dart';
import 'routes/task_routes.dart';
import 'routes/billing_routes.dart';
import 'routes/or_routes.dart';
import 'routes/lab_routes.dart';
import 'routes/lis_routes.dart';
import 'routes/appointment_routes.dart';
import 'routes/document_routes.dart';
import 'routes/letter_routes.dart';
import 'routes/print_routes.dart';
import 'routes/money_routes.dart';
import 'routes/notification_routes.dart';
import 'routes/radiology_routes.dart';
import 'routes/blood_routes.dart';
import 'routes/accounts_routes.dart';
import 'routes/admin_routes.dart';
import 'routes/insurance_routes.dart';
import 'routes/display_routes.dart';
import 'routes/theatre_routes.dart';
import 'routes/charge_routes.dart';
import 'routes/round_routes.dart';
import 'routes/license_routes.dart';
import 'routes/pharmacy_routes.dart';
import 'utils/role_access.dart';
import 'utils/error_log.dart';
import 'routes/error_routes.dart';
import 'routes/change_routes.dart';
import 'utils/approvals.dart';
import 'utils/write_lock.dart';
import 'utils/web_app.dart';
import 'utils/local_ca.dart' show tlsInfo;
import 'security/security.dart';
import 'security/audit_chain.dart';
import 'routes/security_routes.dart';
import 'routes/cloud_routes.dart';
import 'routes/management_routes.dart';
import 'cloud/cloud_service.dart';
import 'utils/notify.dart' show onNotified;

/// Builds the full HTTP handler. Kept separate from bin/server.dart so
/// tests can exercise the real API without opening a network port.
/// When this server started, for the uptime in GET /api/health.
DateTime? serverStartedAt;

/// The security layer of each open database (1.30.0), for the server's
/// own timers and for tests.
final securityOf = Expando<Security>('security');

/// The Firebase add-on of each open database (1.31.0).
final cloudOf = Expando<CloudService>('cloud');

Handler buildHandler(AppDatabase appDb, SessionStore sessions, {bool logging = true, WebApp? web}) {
  serverStartedAt ??= DateTime.now();
  ErrorLog.attach(appDb.db);
  final security = securityOf[appDb] ??= Security(appDb, sessions);
  // 1.31.0: Firebase add-on (off-site backup copies, push notifications).
  final cloud = cloudOf[appDb] ??= CloudService(appDb, security);
  onNotified = cloud.onNotified;
  security.extraConnectHosts = () => cloud.cspHosts;
  appDb.backupKeyring = security.keyring;
  appDb.encryptBackups = () => security.policy.boolOf('backupEncryption');
  appDb.afterRestore = () {
    SecurityAudit.ensureTable(appDb.db);
    security.reinit();
    cloud.reinit();
  };
  // authRoutes defines '/login', '/logout' and '/me' itself, so it is
  // mounted at '/api' (giving /api/login, /api/logout, /api/me).
  // An approved money change (1.17.0) is replayed through the API itself.
  late final Router apiRouter;
  Future<Response> replay(Request r) async => apiRouter.call(r);
  apiRouter = Router()
    ..get('/api/health', (Request request) => health(appDb))
    // 1.33.0: automatic HTTPS. No sign-in needed: a CA certificate is
    // public by design (it holds no key).
    ..get('/api/tls', (Request request) => Response.ok(
        jsonEncode(tlsInfo == null
            ? {'https': false}
            : {
                'https': true,
                'port': tlsInfo!.httpsPort,
                'caFingerprint': tlsInfo!.caFingerprint,
                'notAfter': tlsInfo!.notAfter.toIso8601String(),
                'secureNow': request.requestedUri.scheme == 'https',
              }),
        headers: {'content-type': 'application/json'}))
    ..get('/api/tls/ca.crt', (Request request) => tlsInfo == null
        ? Response.notFound('HTTPS is off')
        : Response.ok(tlsInfo!.caPem, headers: {
            'content-type': 'application/x-x509-ca-cert',
            'content-disposition': 'attachment; filename="PatientFlow-Hospital-CA.crt"',
          }))
    ..mount('/api', authRoutes(security).call)
    ..mount('/api/security', securityRoutes(security).call)
    ..mount('/api', cloudRoutes(cloud).call)
    ..mount('/api', managementRoutes(appDb.db).call)
    ..mount('/api/patients', patientRoutes(appDb).call)
    ..mount('/api/doctors', doctorRoutes(appDb.db).call)
    ..mount('/api/rooms', roomRoutes(appDb.db).call)
    ..mount('/api/dashboard', dashboardRoutes(appDb.db).call)
    ..mount('/api/whatsapp', whatsappRoutes(appDb.db).call)
    ..mount('/api/backup', backupRoutes(appDb, sessions).call)
    ..mount('/api/reports', reportsRoutes(appDb.db).call)
    ..mount('/api/suggestions', suggestionsRoutes(appDb.db).call)
    ..mount('/api/users', userRoutes(appDb.db, sessions).call)
    ..mount('/api/audit', auditRoutes(appDb.db).call)
    ..mount('/api/settings', settingsRoutes(appDb.db).call)
    ..mount('/api/tasks', taskRoutes(appDb.db).call)
    ..mount('/api/billing', billingRoutes(appDb.db).call)
    ..mount('/api/or', orRoutes(appDb.db).call)
    ..mount('/api/lab', labRoutes(appDb.db).call)
    ..mount('/api/lis', lisRoutes(appDb).call)
    ..mount('/api/appointments', appointmentRoutes(appDb.db).call)
    ..mount('/api/documents', documentRoutes(appDb.db).call)
    ..mount('/api/letters', letterRoutes(appDb).call)
    ..mount('/api/print', printRoutes(appDb).call)
    ..mount('/api/money', moneyRoutes(appDb).call)
    ..mount('/api/notifications', notificationRoutes(appDb.db).call)
    ..mount('/api/radiology', radiologyRoutes(appDb).call)
    ..mount('/api/blood', bloodRoutes(appDb.db).call)
    ..mount('/api/accounts', accountsRoutes(appDb.db).call)
    ..mount('/api/insurance', insuranceRoutes(appDb.db).call)
    ..mount('/api/display', displayRoutes(appDb.db).call)
    ..mount('/api/theatre', theatreRoutes(appDb.db).call)
    ..mount('/api/pharmacy', pharmacyRoutes(appDb.db).call)
    ..mount('/api/charges', chargeRoutes(appDb.db).call)
    ..mount('/api/rounds', roundRoutes(appDb.db).call)
    ..mount('/api/licenses', licenseRoutes(appDb.db).call)
    ..mount('/api/errors', errorRoutes(appDb.db).call)
    ..mount('/api/changes', changeRoutes(appDb.db, replay).call)
    ..mount('/api', adminRoutes(appDb.db, sessions).call);

  var pipeline = const Pipeline();
  if (logging) pipeline = pipeline.addMiddleware(logRequestsToServerLog());
  // 1.30.0: security headers, the origin check (instead of "allow every
  // origin") and rate limits come first; then who is asking; then the
  // forced password change / 2FA setup, the emergency lockdown and the
  // step-up check, before any route runs.
  final api = pipeline
      .addMiddleware(security.headers())
      .addMiddleware(security.originGuard())
      .addMiddleware(security.ipRateLimit())
      .addMiddleware(errorMiddleware())
      .addMiddleware(authMiddleware(sessions))
      .addMiddleware(security.userRateLimit())
      .addMiddleware(errorUserTag())
      .addMiddleware(passwordChangeGate())
      .addMiddleware(security.twoFactorEnrollGate())
      .addMiddleware(security.lockdownGate())
      .addMiddleware(security.stepUpGate())
      .addMiddleware(security.auditTrail())
      .addMiddleware(writerGate())
      .addMiddleware(displayGate())
      .addMiddleware(theatreGate())
      .addMiddleware(pharmacyGate())
      .addMiddleware(previewGate())
      .addMiddleware(accessGate(appDb.db))
      // 1.24.1: saves from different devices one at a time (utils/write_lock.dart).
      .addMiddleware(security.preDestructiveBackup())
      .addMiddleware(serializeWrites())
      .addMiddleware(security.idempotency())
      .addMiddleware(approvalGate(appDb.db))
      .addHandler(apiRouter.call);
  if (web == null) return api;
  // 1.26.0: the browser version on every other path (no sign-in needed
  // for the program's own files; all data stays behind /api).
  final webFiles = const Pipeline().addMiddleware(security.headers()).addHandler(web.call);
  return (Request request) {
    final path = request.url.path;
    return path == 'api' || path.startsWith('api/') ? api(request) : webFiles(request);
  };
}

/// GET /api/health — no sign-in needed, for monitoring and for checking
/// a new install answers (the app shows it in Settings > About). Says
/// only whether the server and its database are working, which version
/// is running and for how long; nothing about patients, users or the PC. 503 when the database doesn't answer.
Response health(AppDatabase appDb) {
  var dbOk = false;
  try {
    dbOk = appDb.db.select('SELECT 1 AS ok;').first['ok'] == 1;
  } catch (e) {
    ServerLog.error('health check: database did not answer', e);
  }
  return Response(dbOk ? 200 : 503,
      body: jsonEncode({
        'ok': dbOk,
        'version': serverVersion,
        'database': dbOk,
        'uptimeSeconds': DateTime.now().difference(serverStartedAt ?? DateTime.now()).inSeconds,
      }),
      headers: {'content-type': 'application/json', 'cache-control': 'no-store'});
}
