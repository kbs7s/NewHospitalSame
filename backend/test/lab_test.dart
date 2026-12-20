import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'idem.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/routes/lab_routes.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';

/// Lab: catalog, orders, results with abnormal flags, roles.
void main() {
  late AppDatabase appDb;
  late Handler handler;
  late String admin, doc, lab;

  Future<Response> call(String method, String path, {String? token, Object? body}) async =>
      handler(Request(method, Uri.parse('http://localhost$path'),
          headers: {
            'content-type': 'application/json',
            ...idem(method),
            if (token != null) 'authorization': 'Bearer $token',
          },
          body: body == null ? null : jsonEncode(body)));
  Future<dynamic> json(Response r) async => jsonDecode(await r.readAsString());

  Future<String> login(String user, String pass) async {
    final r = await call('POST', '/api/login', body: {'username': user, 'password': pass});
    expect(r.statusCode, 200);
    final token = (await json(r))['token'] as String;
    // 1.30.0: step-up right away (these tests reset passwords, delete
    // users and refund); security_test.dart checks the gate itself.
    final up = await call('POST', '/api/security/step-up', token: token, body: {'password': pass});
    expect(up.statusCode, 200, reason: 'step-up $user');
    return token;
  }

  Future<String> makeUser(String name, String role) async {
    final r = await call('POST', '/api/users', token: admin, body: {'username': name, 'password': 'pw', 'role': role});
    expect(r.statusCode, 201, reason: role);
    return login(name, 'pw');
  }

  Future<int> addTest(Map<String, Object?> t) async =>
      (await json(await call('POST', '/api/lab/tests', token: lab, body: t)))['id'] as int;

  setUpAll(() => Passwords.iterations = 1000);

  setUp(() async {
    appDb = AppDatabase.open(path: ':memory:');
    appDb.putSetting('sec_passwordMinLength', '1');
    handler = buildHandler(appDb, SessionStore(appDb.db), logging: false);
    appDb.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.hash('admin-pw')]);
    admin = await login('admin', 'admin-pw');
    // 1.21: the resident doctor asks for lab tests (the lab is its own program).
    doc = await makeUser('doc', 'ResidentDoctor');
    lab = await makeUser('lab1', 'Lab');
    await call('POST', '/api/patients', token: admin, body: {'pid': 'P1', 'pName': 'Ali'});
  });

  tearDown(() => appDb.close());

  test('flags: high, low, normal, text and marked abnormal', () {
    expect(labFlag('5.2', low: 3.5, high: 5.0), 'H');
    expect(labFlag('3,1', low: 3.5, high: 5.0), 'L'); // comma decimal
    expect(labFlag('4.0', low: 3.5, high: 5.0), 'N');
    expect(labFlag('120', high: 100), 'H');
    expect(labFlag('Negative', refText: 'negative'), 'N');
    expect(labFlag('Positive', refText: 'Negative'), 'A');
    expect(labFlag('O+'), 'N');
    expect(labFlag('see note', markedAbnormal: true), 'A');
  });

  test('doctor orders, lab enters results, flags and history', () async {
    final k = await addTest({'name': 'Potassium', 'unit': 'mmol/L', 'refLow': 3.5, 'refHigh': 5.1});
    final hbs = await addTest({'name': 'HBsAg', 'refText': 'Negative'});

    final r = await call('POST', '/api/lab/orders',
        token: doc, body: {'pid': 'P1', 'testIds': [k, hbs], 'priority': 'urgent'});
    expect(r.statusCode, 201);
    final orders = await json(r) as List;
    expect(orders.map((o) => o['testName']), ['Potassium', 'HBsAg']);
    expect(orders.first['unit'], 'mmol/L');

    // Lab worklist: pending, urgent first, with the patient's name.
    final worklist = await json(await call('GET', '/api/lab/orders', token: lab)) as List;
    expect(worklist.length, 2);
    expect(worklist.first['patientName'], 'Ali');

    var res = await json(await call('POST', '/api/lab/orders/${orders[0]['id']}/result',
        token: lab, body: {'value': '6.2'}));
    expect([res['status'], res['flag'], res['resultedBy'], res['amended']], ['resulted', 'H', 'lab1', false]);
    res = await json(await call('POST', '/api/lab/orders/${orders[1]['id']}/result',
        token: lab, body: {'value': 'Positive'}));
    expect(res['flag'], 'A');

    // A correction is marked as amended.
    res = await json(await call('POST', '/api/lab/orders/${orders[0]['id']}/result',
        token: lab, body: {'value': '4.4', 'notes': 'Haemolysed sample repeated'}));
    expect([res['value'], res['flag'], res['amended']], ['4.4', 'N', true]);

    expect(await json(await call('GET', '/api/lab/orders', token: lab)), isEmpty);
    final history = await json(await call('GET', '/api/lab/orders?pid=P1&status=all', token: doc)) as List;
    expect(history.length, 2);
  });

  test('changing the catalog does not change old results', () async {
    final glu = await addTest({'name': 'Glucose', 'unit': 'mg/dL', 'refLow': 70, 'refHigh': 100});
    final o = (await json(await call('POST', '/api/lab/orders',
        token: doc, body: {'pid': 'P1', 'testIds': [glu]})) as List).single;
    await call('PUT', '/api/lab/tests/$glu', token: lab, body: {'refHigh': 140});
    final res = await json(await call('POST', '/api/lab/orders/${o['id']}/result', token: lab, body: {'value': '120'}));
    expect([res['refHigh'], res['flag']], [100, 'H']);
  });

  test('validation and roles', () async {
    final nurse = await makeUser('nina', 'Nurse');
    final cash = await makeUser('cash', 'Billing');
    final glu = await addTest({'name': 'Glucose', 'refLow': 70, 'refHigh': 100});

    expect((await json(await call('POST', '/api/lab/tests',
        token: lab, body: {'name': 'X', 'refLow': 10, 'refHigh': 5})))['code'], 'lab_range_invalid');
    expect((await call('POST', '/api/lab/tests', token: doc, body: {'name': 'X'})).statusCode, 403);
    expect((await json(await call('POST', '/api/lab/orders',
        token: doc, body: {'pid': 'P1', 'testIds': []})))['code'], 'lab_no_tests');
    // 1.20: the lab adds a test for a patient itself ("إضافة فحص").
    expect((await call('POST', '/api/lab/orders', token: lab, body: {'pid': 'P1', 'testIds': [glu]})).statusCode, 201);
    expect((await call('POST', '/api/lab/orders', token: nurse, body: {'pid': 'P1', 'testIds': [glu]})).statusCode,
        403);
    expect((await call('GET', '/api/lab/orders?pid=P1', token: nurse)).statusCode, 200);
    expect((await call('GET', '/api/lab/orders', token: cash)).statusCode, 403);

    final o = (await json(await call('POST', '/api/lab/orders',
        token: doc, body: {'pid': 'P1', 'testIds': [glu]})) as List).single;
    expect((await call('POST', '/api/lab/orders/${o['id']}/result', token: doc, body: {'value': '1'})).statusCode,
        403);
    expect((await json(await call('POST', '/api/lab/orders/${o['id']}/result',
        token: lab, body: {'value': ' '})))['code'], 'lab_result_required');
    await call('POST', '/api/lab/orders/${o['id']}/cancel', token: doc);
    expect((await json(await call('POST', '/api/lab/orders/${o['id']}/result',
        token: lab, body: {'value': '90'})))['code'], 'lab_order_cancelled');
  });
}
