import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';
import 'package:hospital_backend/utils/web_app.dart';

/// 1.26.0: the browser version is handed out from the web folder on every
/// path that is not /api; nothing outside the folder ever is.
void main() {
  late Directory tmp;
  late Directory web;
  late AppDatabase appDb;
  late Handler handler;

  Future<Response> get(String path, {Map<String, String> headers = const {}, String method = 'GET'}) async =>
      handler(Request(method, Uri.parse('http://localhost$path'), headers: headers));

  setUp(() {
    Passwords.iterations = 1000;
    tmp = Directory.systemTemp.createTempSync('pf_web_');
    web = Directory('${tmp.path}${Platform.pathSeparator}web')..createSync();
    File('${web.path}/index.html').writeAsStringSync('<!doctype html><title>Patient Flow</title>');
    Directory('${web.path}/js').createSync();
    File('${web.path}/js/app.js').writeAsStringSync('console.log(1);');
    File('${web.path}/.secret').writeAsStringSync('hidden');
    File('${tmp.path}/hospital.db').writeAsStringSync('not for the web');
    appDb = AppDatabase.open(path: ':memory:');
    handler = buildHandler(appDb, SessionStore(appDb.db), logging: false, web: WebApp(web.absolute));
  });

  tearDown(() {
    appDb.close();
    tmp.deleteSync(recursive: true);
  });

  test('/ is the program, with no-cache, Last-Modified and the security headers', () async {
    final r = await get('/');
    expect(r.statusCode, 200);
    expect(r.headers['content-type'], startsWith('text/html'));
    expect(r.headers['cache-control'], 'no-cache');
    expect(r.headers['last-modified'], isNotNull);
    expect(r.headers['x-content-type-options'], 'nosniff');
    expect(r.headers['x-frame-options'], 'SAMEORIGIN');
    expect(await r.readAsString(), contains('Patient Flow'));
  });

  test('files are served with their type; HEAD has no body', () async {
    final r = await get('/js/app.js');
    expect(r.statusCode, 200);
    expect(r.headers['content-type'], startsWith('text/javascript'));
    expect(await r.readAsString(), 'console.log(1);');
    final head = await get('/js/app.js', method: 'HEAD');
    expect(head.statusCode, 200);
    expect(await head.readAsString(), isEmpty);
  });

  test('an unchanged file answers 304, so updates show without Ctrl+F5', () async {
    final first = await get('/js/app.js');
    final again = await get('/js/app.js', headers: {'if-modified-since': first.headers['last-modified']!});
    expect(again.statusCode, 304);
    // A newer file is sent again.
    File('${web.path}/js/app.js')
      ..writeAsStringSync('console.log(2);')
      ..setLastModifiedSync(DateTime.now().add(const Duration(minutes: 1)));
    final changed = await get('/js/app.js', headers: {'if-modified-since': first.headers['last-modified']!});
    expect(changed.statusCode, 200);
    expect(await changed.readAsString(), 'console.log(2);');
  });

  test('nothing outside the folder, and no hidden files', () async {
    for (final path in ['/../hospital.db', '/js/../../hospital.db', '/%2e%2e/hospital.db', '/..%2fhospital.db', '/.secret', '/js/..%5c..%5chospital.db']) {
      final r = await get(path);
      expect(r.statusCode, 404, reason: path);
      expect(await r.readAsString(), isNot(contains('not for the web')), reason: path);
    }
  });

  test('a page address reloads the program; a missing file is 404', () async {
    expect((await get('/patients')).statusCode, 200);
    expect(await (await get('/patients')).readAsString(), contains('Patient Flow'));
    expect((await get('/js/missing.js')).statusCode, 404);
  });

  test('only GET and HEAD reach the files', () async {
    expect((await get('/', method: 'POST')).statusCode, 405);
    expect((await get('/index.html', method: 'DELETE')).statusCode, 405);
  });

  test('the API is unchanged: /api still needs sign-in, health still answers', () async {
    final health = await get('/api/health');
    expect(health.statusCode, 200);
    expect(health.headers['content-type'], startsWith('application/json'));
    expect((await get('/api/patients')).statusCode, 401);
    expect((await get('/api/does-not-exist')).statusCode, isNot(200));
  });

  test('locate finds web/ given by --web-dir, and nothing when it has no index.html', () {
    expect(WebApp.locate(explicit: web.path)?.root.path, web.absolute.path);
    final empty = Directory('${tmp.path}/empty')..createSync();
    expect(WebApp.locate(explicit: empty.path), isNull);
  });
}
