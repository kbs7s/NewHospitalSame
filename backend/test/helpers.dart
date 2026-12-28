import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'idem.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';

/// 1.38.0: a new database file starts with only the maintenance
/// account; the older tests sign in as an ordinary Admin "admin".
void ensureAdmin(AppDatabase appDb) {
  if (appDb.db.select("SELECT 1 FROM users WHERE username = 'admin';").isNotEmpty) return;
  appDb.db.execute("INSERT INTO users (username, password_hash, role, must_change_password) VALUES ('admin', ?, 'Admin', 1);",
      [Passwords.hash(AppDatabase.defaultAdminPassword)]);
}

/// A fresh in-memory server for one test, with an Admin already signed
/// in ([admin]). Shared by the newer test files.
class TestServer {
  final AppDatabase appDb;
  final Handler handler;
  late final String admin;

  TestServer._(this.appDb, this.handler);

  static Future<TestServer> start() async {
    Passwords.iterations = 1000;
    final appDb = AppDatabase.open(path: ':memory:');
    final s = TestServer._(appDb, buildHandler(appDb, SessionStore(appDb.db), logging: false));
    appDb.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.hash('admin-pw')]);
    // 1.30.0: the older tests use short passwords, and their Admin does
    // dangerous things (new accounts, restores) without entering the
    // password again; security_test.dart checks the real defaults.
    appDb.putSetting('sec_passwordMinLength', '1');
    s.admin = await s.login('admin', 'admin-pw');
    return s;
  }

  void close() => appDb.close();

  /// [appVersion]: the app's version header; null = an app before
  /// 1.17.0, which sent none.
  Future<Response> call(String method, String path, {String? token, Object? body, String? appVersion = '1.17.0'}) async =>
      handler(Request(method, Uri.parse('http://localhost$path'),
          headers: {
            'content-type': 'application/json',
            ...idem(method),
            if (token != null) 'authorization': 'Bearer $token',
            if (appVersion != null) 'x-app-version': appVersion,
          },
          body: body == null ? null : jsonEncode(body)));

  Future<dynamic> json(Response r) async => jsonDecode(await r.readAsString());

  Future<String> login(String user, String pass) async {
    final r = await call('POST', '/api/login', body: {'username': user, 'password': pass});
    expect(r.statusCode, 200, reason: 'login $user');
    final token = (await json(r))['token'] as String;
    // 1.30.0: the older tests do step-up actions (refunds, accounts)
    // right after signing in; security_test.dart checks the gate itself.
    await stepUp(token, pass);
    return token;
  }

  /// Re-enters [password] so [token] can do step-up actions for a while.
  Future<void> stepUp(String token, String password) async {
    final r = await call('POST', '/api/security/step-up', token: token, body: {'password': password});
    expect(r.statusCode, 200, reason: 'step-up: ${await r.readAsString()}');
  }

  Future<String> makeUser(String name, String role) async {
    final r = await call('POST', '/api/users',
        token: admin, body: {'username': name, 'password': 'pw12', 'role': role});
    expect(r.statusCode, 201, reason: 'create $name ($role)');
    return login(name, 'pw12');
  }

  Future<Map<String, dynamic>> addPatient(String pid, {Map<String, Object?> extra = const {}}) async {
    final r = await call('POST', '/api/patients',
        token: admin, body: {'pid': pid, 'pName': 'Patient $pid', ...extra});
    expect(r.statusCode, 201);
    return (await json(r)) as Map<String, dynamic>;
  }

  /// Makes the next INSERT/UPDATE on [table] fail inside SQLite, to
  /// prove a multi-step save is undone when a later step fails.
  void failNext(String table, {String op = 'INSERT', String? when}) {
    appDb.db.execute('''
      CREATE TRIGGER fail_${table}_${op.toLowerCase()} BEFORE $op ON $table
      ${when == null ? '' : 'WHEN $when'}
      BEGIN SELECT RAISE(ABORT, 'simulated failure'); END;
    ''');
  }

  /// 1.17.0: a money change by anyone but Admin waits for Admin's
  /// approval; this approves it as Admin and answers as the change did.
  Future<Response> approved(Future<Response> asked) async {
    final r = await asked;
    if (r.statusCode != 202) return r;
    final id = ((await json(r)) as Map)['change']['id'];
    final d = await call('POST', '/api/changes/$id/decide', token: admin, body: {'decision': 'approve'});
    final body = (await json(d)) as Map;
    if (d.statusCode != 200) return Response(d.statusCode, body: jsonEncode(body));
    return Response(body['resultStatus'] as int, body: jsonEncode(body['result']));
  }

  int count(String sql, [List<Object?> args = const []]) =>
      appDb.db.select(sql, args).first.values.first as int;
}
