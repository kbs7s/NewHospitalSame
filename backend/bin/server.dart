import 'dart:async';
import 'dart:io';
import 'package:args/args.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/retention.dart';
import 'package:hospital_backend/utils/server_log.dart';
import 'package:hospital_backend/utils/sessions.dart';
import 'package:hospital_backend/utils/tls.dart';
import 'package:hospital_backend/version.dart';
import 'package:hospital_backend/utils/notify.dart';
import 'package:hospital_backend/utils/web_app.dart';
import 'package:hospital_backend/security/audit_chain.dart';
import 'package:hospital_backend/utils/local_ca.dart';
import 'package:shelf/shelf.dart' show Handler;

/// Hospital Patient Flow — local network backend server.
///
/// Run this on one PC on the hospital's network (a reception desk PC
/// or a dedicated small server is fine). Every Flutter app — on
/// other PCs and on phones connected to the same WiFi — talks to
/// this one server, so everyone sees the same live patient data.
///
/// Usage:
///   dart run bin/server.dart --port 8080 --db hospital.db
///
/// Automatic backups (on by default, once a day):
///   --backup-hours 24          hours between automatic backups (0 = off)
///   --backup-keep 30           how many backup files to keep
///   --backup-dir E:\backups    put backups on a USB drive / network share
///
/// Log files (server.log + 4 older ones, ~5 MB each):
///   --log-dir D:\logs          default: logs/ next to the database
///
/// The browser version (1.26.0): the web/ folder next to the program is
/// handed out on every path that is not /api, so staff can open the
/// server's address in Chrome or Edge:
///   --web-dir D:\PatientFlow\web   another folder
///
/// Or, once compiled to a native .exe (see README.md), just:
///   hospital_server.exe
void main(List<String> arguments) {
  // Anything that escapes a request handler or a timer is still logged
  // with its stack trace instead of vanishing (or killing the server
  // with nothing written down).
  runZonedGuarded(() => _run(arguments), (error, stack) {
    ServerLog.error('Unexpected error', error, stack);
  });
}

Future<void> _run(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption('port', abbr: 'p', defaultsTo: '8080')
    ..addOption('db', defaultsTo: 'hospital.db')
    ..addOption('backup-dir', help: 'Folder for backups (default: backups/ next to the database)')
    ..addOption('backup-hours', defaultsTo: '24', help: 'Hours between automatic backups, 0 = off')
    ..addOption('backup-keep', defaultsTo: '30', help: 'Number of backup files to keep, 0 = all')
    ..addOption('log-dir', help: 'Folder for log files (default: logs/ next to the database)')
    ..addOption('host',
        defaultsTo: '0.0.0.0', help: 'Address to listen on (0.0.0.0 = all networks, 127.0.0.1 = this PC only)')
    ..addOption('cert', help: 'HTTPS certificate: a .pfx/.p12 file, or a PEM chain (with --key)')
    ..addOption('key', help: 'HTTPS private key (PEM), when --cert is a PEM file')
    ..addOption('cert-password', help: 'Password for the .pfx file or encrypted key')
    ..addOption('https-port',
        defaultsTo: '8443',
        help: 'Automatic HTTPS port with the hospital certificate (0 = off; not used with --cert)')
    ..addOption('web-dir', help: 'Folder of the browser version (default: web/ next to the program)')
    ..addFlag('help', abbr: 'h', negatable: false);
  final args = parser.parse(arguments);
  if (args['help'] as bool) {
    stdout.writeln(parser.usage);
    return;
  }

  final port = int.parse(args['port'] as String);
  final backupHours = int.parse(args['backup-hours'] as String);
  final dbPath = args['db'] as String;

  final logDir = ServerLog.open(args['log-dir'] as String? ??
      '${File(dbPath).absolute.parent.path}${Platform.pathSeparator}logs');
  ServerLog.info('Patient Flow server $serverVersion starting (logs: $logDir)');

  final appDb = AppDatabase.open(
    path: dbPath,
    backupDir: args['backup-dir'] as String?,
    keepBackups: int.parse(args['backup-keep'] as String),
  );
  appDb.autoBackupHours = backupHours;
  final sessions = SessionStore(appDb.db);

  final certFile = args['cert'] as String?;
  final security = certFile == null
      ? null
      : buildSecurityContext(
          cert: certFile, key: args['key'] as String?, password: args['cert-password'] as String?);
  final scheme = security == null ? 'http' : 'https';

  final webDir = args['web-dir'] as String?;
  final web = WebApp.locate(explicit: webDir);
  if (web == null) {
    ServerLog.info(webDir == null
        ? 'Browser version: no web/ folder next to the program; only the apps can connect.'
        : 'Browser version: no index.html in $webDir; only the apps can connect.');
  }

  final handler = buildHandler(appDb, sessions, web: web);
  // 1.31.0: hourly retry of off-site copies that could not be sent.
  cloudOf[appDb]?.startTimers();
  final server = await shelf_io.serve(
      handler, args['host'] as String, port,
      securityContext: security);

  // Print the LAN addresses so you know what to type into the Flutter
  // app's "Server address" field on each phone/PC.
  ServerLog.info('Hospital Patient Flow backend running.');
  ServerLog.info('Listening on port ${server.port}${security == null ? '' : ' (HTTPS)'}.');
  if (security != null) {
    // Devices show this once when they first connect; it must match.
    ServerLog.info('Certificate fingerprint (SHA-256): ${await ownFingerprint(server.port) ?? 'unknown'}');
  }
  // 1.33.0: automatic HTTPS next to the plain port (when no --cert).
  final httpsPort = int.tryParse(args['https-port'] as String) ?? 0;
  if (security == null && httpsPort > 0) {
    await _startAutoHttps(appDb, handler, args['host'] as String, httpsPort);
  }
  if (web != null) ServerLog.info('Browser version: open the address below in Chrome or Edge (files: ${web.root.path})');
  ServerLog.info('On this PC, other devices on the same WiFi/LAN should use:');
  for (final interface in await NetworkInterface.list()) {
    for (final addr in interface.addresses) {
      if (!addr.isLoopback && addr.type == InternetAddressType.IPv4) {
        ServerLog.info('  $scheme://${addr.address}:${server.port}');
        if (tlsInfo != null) ServerLog.info('  https://${addr.address}:${tlsInfo!.httpsPort}   (secure; trust the hospital certificate once: /secure.html)');
      }
    }
  }

  // Automatic backups: check hourly, back up once the newest backup
  // is older than --backup-hours. Checking (rather than a fixed 24h
  // timer) means a PC that was off overnight still backs up soon
  // after it starts.
  if (backupHours > 0) {
    ServerLog.info('Automatic backups every $backupHours h → ${appDb.backupDirPath}');
    var running = false;
    Future<void> maybeBackup() async {
      if (running) return;
      running = true;
      try {
        final last = appDb.lastBackupTime();
        if (last == null ||
            DateTime.now().difference(last) >= Duration(hours: backupHours)) {
          final path = await appDb.createBackup();
          ServerLog.info('[backup] saved and verified $path');
          SecurityAudit.record(appDb.db, 'BACKUP_AUTO', target: path.split(RegExp(r'[\\/]')).last);
          // 1.31.0: then the encrypted copy goes off-site (if turned on).
          unawaited(cloudOf[appDb]?.syncNow());
        }
      } catch (e, st) {
        ServerLog.error('[backup] FAILED', e, st);
        SecurityAudit.record(appDb.db, 'BACKUP_AUTO', outcome: 'failed', detail: {'error': '$e'});
        notifyRoles(appDb.db, 'backup_failed', params: {'error': '$e'});
      } finally {
        running = false;
      }
    }

    maybeBackup();
    Timer.periodic(const Duration(hours: 1), (_) => maybeBackup());
  }

  // Daily clean-up of old log rows (Admin > Settings > Data kept):
  // checked hourly, runs when the last run is a day old, so a PC that
  // was off still cleans up soon after it starts.
  void maybeCleanUp() {
    try {
      if (Retention.due(appDb.db)) Retention.run(appDb.db);
    } catch (e, st) {
      ServerLog.error('[retention] FAILED', e, st);
    }
  }

  maybeCleanUp();
  Timer.periodic(const Duration(hours: 1), (_) => maybeCleanUp());

  // Clear out expired sign-in sessions once an hour.
  Timer.periodic(const Duration(hours: 1), (_) {
    try {
      sessions.purgeExpired();
    } catch (_) {}
  });

  // Close the database cleanly on Ctrl+C so the WAL is checkpointed.
  ProcessSignal.sigint.watch().listen((_) async {
    ServerLog.info('Shutting down…');
    await server.close(force: true);
    appDb.close();
    exit(0);
  });
}

/// This PC's LAN IPv4 addresses (no loopback, no 169.254 auto-addresses).
Future<List<String>> _lanIps() async => [
      for (final i in await NetworkInterface.list())
        for (final a in i.addresses)
          if (a.type == InternetAddressType.IPv4 && !a.isLoopback && !a.address.startsWith('169.254.')) a.address
    ];

/// 1.33.0: HTTPS with the hospital's own certificate authority. The
/// server certificate is checked twice a day and renewed (and the HTTPS
/// listener restarted) when it is near its end or the PC's address
/// changed; devices keep trusting the same CA.
Future<void> _startAutoHttps(AppDatabase appDb, Handler handler, String host, int port) async {
  final sec = securityOf[appDb]!;
  Future<LocalCa> ensure() async => LocalCa.ensure(appDb.dataPath(['keys', 'tls']),
      seal: sec.seal, open: sec.open, names: [Platform.localHostname], ips: await _lanIps());
  HttpServer? server;
  String? current;
  Future<void> start() async {
    final ca = await ensure();
    if (ca.certPem == current && server != null) return;
    await server?.close();
    server = await shelf_io.serve(handler, host, port, securityContext: ca.context());
    current = ca.certPem;
    tlsInfo = TlsInfo(port, ca.caPem, ca.caFingerprint, ca.notAfter);
    ServerLog.info('HTTPS on port $port (hospital certificate until ${ca.notAfter.toIso8601String().substring(0, 10)}; '
        'CA fingerprint ${ca.caFingerprint})');
  }

  try {
    await start();
    Timer.periodic(const Duration(hours: 12), (_) async {
      try {
        await start();
      } catch (e, st) {
        ServerLog.error('[https] renewing the certificate failed', e, st);
      }
    });
  } catch (e, st) {
    ServerLog.error('[https] HTTPS could not start on port $port; plain HTTP keeps working', e, st);
  }
}
