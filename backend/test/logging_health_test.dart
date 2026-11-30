import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/server_log.dart';
import 'package:hospital_backend/utils/sessions.dart';
import 'package:hospital_backend/version.dart';

import 'helpers.dart';

/// Rotating log files and GET /api/health.
void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('hospital_logs_'));
  tearDown(() async {
    ServerLog.close();
    await dir.delete(recursive: true);
  });

  List<String> logFiles() =>
      dir.listSync().map((f) => f.uri.pathSegments.last).where((n) => n.endsWith('.log')).toList()..sort();

  group('log files', () {
    test('rotate at the size limit and keep at most 5 files', () {
      final log = RotatingLogFile(dir, maxBytes: 200, maxFiles: 5);
      for (var i = 0; i < 100; i++) {
        log.write('line ${i.toString().padLeft(3, '0')} ${'x' * 30}');
      }
      log.close();
      expect(logFiles(), ['server.1.log', 'server.2.log', 'server.3.log', 'server.4.log', 'server.log']);
      for (final f in dir.listSync().whereType<File>()) {
        expect(f.lengthSync(), lessThanOrEqualTo(200), reason: f.path);
      }
      // Newest lines in server.log, older ones in the numbered files.
      expect(log.current.readAsStringSync(), contains('line 099'));
      expect(File('${dir.path}/server.4.log').readAsStringSync(), isNot(contains('line 099')));
      expect(File('${dir.path}/server.1.log').readAsStringSync(), isNot(contains('line 000')));
    });

    test('the default is 5 files of 5 MB', () {
      final log = RotatingLogFile(dir);
      expect([log.maxFiles, log.maxBytes], [5, 5 * 1024 * 1024]);
    });

    test('unexpected errors are written with their stack trace, without the query string', () async {
      ServerLog.open(dir.path);
      final handler = const Pipeline()
          .addMiddleware(logRequestsToServerLog())
          .addMiddleware(errorMiddleware())
          .addHandler((Request r) => throw StateError('kaboom'));
      final r = await handler(Request('GET', Uri.parse('http://localhost/api/patients?q=Ali+Hasan')));
      expect(r.statusCode, 500);
      // The app still only sees the generic message.
      expect(jsonDecode(await r.readAsString())['code'], 'internal_error');

      final text = File('${dir.path}/server.log').readAsStringSync();
      expect(text, contains('[ERROR] GET /api/patients failed'));
      expect(text, contains('kaboom'));
      expect(text, contains('#0'), reason: 'stack trace');
      expect(text, contains('GET /api/patients 500'));
      expect(text, isNot(contains('Ali')));
    });

    test('ordinary requests are logged with status and time', () async {
      ServerLog.open(dir.path);
      final appDb = AppDatabase.open(path: ':memory:');
      addTearDown(appDb.close);
      final handler = buildHandler(appDb, SessionStore(appDb.db));
      await handler(Request('GET', Uri.parse('http://localhost/api/health')));
      await handler(Request('GET', Uri.parse('http://localhost/api/patients')));
      final text = File('${dir.path}/server.log').readAsStringSync();
      expect(text, matches(RegExp(r'\[INFO\] GET /api/health 200 \d+ms')));
      expect(text, contains('GET /api/patients 401'));
    });
  });

  group('health', () {
    late TestServer s;
    setUp(() async => s = await TestServer.start());
    tearDown(() => s.close());

    test('answers without signing in, with only ok, version, database and uptime', () async {
      final r = await s.call('GET', '/api/health');
      expect(r.statusCode, 200);
      final body = await s.json(r) as Map;
      expect(body.keys.toSet(), {'ok', 'version', 'database', 'uptimeSeconds'});
      expect(body, containsPair('ok', true));
      expect(body, containsPair('version', serverVersion));
      expect(body, containsPair('database', true));
      expect(body['uptimeSeconds'], isA<int>());
      expect(body['uptimeSeconds'] as int, greaterThanOrEqualTo(0));
      expect(r.headers['cache-control'], 'no-store');
    });

    test('also for an account that still has to change its password', () async {
      s.appDb.db.execute("UPDATE users SET must_change_password = 1 WHERE username = 'admin';");
      expect((await s.call('GET', '/api/health', token: s.admin)).statusCode, 200);
    });

    test('reports 503 when the database does not answer', () async {
      Passwords.iterations = 1000;
      final broken = AppDatabase.open(path: ':memory:');
      final h = buildHandler(broken, SessionStore(broken.db), logging: false);
      broken.close();
      final r = await h(Request('GET', Uri.parse('http://localhost/api/health')));
      expect(r.statusCode, 503);
      final body = jsonDecode(await r.readAsString()) as Map;
      expect(body, containsPair('ok', false));
      expect(body, containsPair('version', serverVersion));
      expect(body, containsPair('database', false));
    });
  });

  test('the server version matches its pubspec and the app release', () {
    String? versionIn(String path) {
      final pubspec = File(path);
      if (!pubspec.existsSync()) return null;
      return RegExp(r'^version:\s*([\d.]+)', multiLine: true).firstMatch(pubspec.readAsStringSync())!.group(1);
    }

    expect(versionIn('pubspec.yaml'), serverVersion);
    final app = versionIn('../app/pubspec.yaml');
    if (app != null) expect(app, serverVersion); // app checked out alongside
  });
}
