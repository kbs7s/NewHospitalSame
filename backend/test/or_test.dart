import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'idem.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';

/// Operating-room schedule: theatres, bookings, clash detection and the
/// link to the Surgery board.
void main() {
  late AppDatabase appDb;
  late Handler handler;
  late String admin;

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
    await call('POST', '/api/users', token: admin, body: {'username': name, 'password': 'pw', 'role': role});
    return login(name, 'pw');
  }

  // 2030-03-04 local times, sent as ISO strings like the app does.
  String at(int h, [int m = 0]) => DateTime(2030, 3, 4, h, m).toIso8601String();

  late int or1, or2;

  setUpAll(() => Passwords.iterations = 1000);

  setUp(() async {
    appDb = AppDatabase.open(path: ':memory:');
    appDb.putSetting('sec_passwordMinLength', '1');
    handler = buildHandler(appDb, SessionStore(appDb.db), logging: false);
    appDb.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.hash('admin-pw')]);
    admin = await login('admin', 'admin-pw');
    or1 = (await json(await call('POST', '/api/or/rooms', token: admin, body: {'name': 'OR 1'})))['id'] as int;
    or2 = (await json(await call('POST', '/api/or/rooms', token: admin, body: {'name': 'OR 2'})))['id'] as int;
    for (final pid in ['P1', 'P2', 'P3']) {
      await call('POST', '/api/patients', token: admin, body: {'pid': pid, 'pName': 'Patient $pid'});
    }
  });

  tearDown(() => appDb.close());

  Future<Response> book(Map<String, Object?> b, {String? token}) => call('POST', '/api/or/bookings',
      token: token ?? admin,
      body: {'roomId': or1, 'pid': 'P1', 'surgeon': 'Dr Karim', 'startAt': at(8), 'endAt': at(9), ...b});

  test('book, list by day, and times round-trip as UTC', () async {
    final r = await book({'anaesthetist': 'Dr Sara', 'surgeryType': 'Cataract'});
    expect(r.statusCode, 201);
    final b = await json(r);
    expect([b['roomName'], b['patientName'], b['status']], ['OR 1', 'Patient P1', 'scheduled']);
    expect(DateTime.parse('${b['startAt']}Z').toLocal(), DateTime(2030, 3, 4, 8));

    final day = await json(await call('GET',
        '/api/or/bookings?from=${Uri.encodeQueryComponent(DateTime(2030, 3, 4).toIso8601String())}'
        '&to=${Uri.encodeQueryComponent(DateTime(2030, 3, 5).toIso8601String())}',
        token: admin)) as List;
    expect(day.single['id'], b['id']);
    final nextDay = await json(await call('GET',
        '/api/or/bookings?from=${Uri.encodeQueryComponent(DateTime(2030, 3, 5).toIso8601String())}',
        token: admin)) as List;
    expect(nextDay, isEmpty);
  });

  test('clash detection: same theatre, same surgeon, same anaesthetist', () async {
    expect((await book({'anaesthetist': 'Dr Sara'})).statusCode, 201);

    Future<Map> clash(Map<String, Object?> b) async {
      final r = await book(b);
      expect(r.statusCode, 409);
      return await json(r) as Map;
    }

    // Same room, overlapping by 30 minutes.
    var c = await clash({'pid': 'P2', 'surgeon': 'Dr Ali', 'startAt': at(8, 30), 'endAt': at(10)});
    expect([c['code'], c['params']['kind'], c['params']['room']], ['or_clash', 'room', 'OR 1']);
    // Same surgeon in the other theatre (case doesn't matter).
    c = await clash({'roomId': or2, 'pid': 'P2', 'surgeon': 'dr karim', 'startAt': at(8, 45), 'endAt': at(9, 30)});
    expect(c['params']['kind'], 'surgeon');
    // Same anaesthetist in the other theatre.
    c = await clash({'roomId': or2, 'pid': 'P2', 'surgeon': 'Dr Ali', 'anaesthetist': 'DR SARA'});
    expect(c['params']['kind'], 'anaesthetist');

    // Back-to-back is fine; other theatre with other staff is fine.
    expect((await book({'pid': 'P2', 'startAt': at(9), 'endAt': at(10)})).statusCode, 201);
    expect((await book({'roomId': or2, 'pid': 'P3', 'surgeon': 'Dr Ali', 'anaesthetist': 'Dr Omar'})).statusCode,
        201);
  });

  test('cancelled bookings free the slot; edits are clash-checked too', () async {
    final first = await json(await book({}));
    final second = await json(await book({'pid': 'P2', 'surgeon': 'Dr Ali', 'startAt': at(10), 'endAt': at(11)}));
    // Moving the second onto the first clashes…
    var r = await call('PUT', '/api/or/bookings/${second['id']}',
        token: admin, body: {'startAt': at(8, 30), 'endAt': at(9, 30)});
    expect((await json(r))['code'], 'or_clash');
    // …but editing a booking never clashes with itself.
    r = await call('PUT', '/api/or/bookings/${first['id']}', token: admin, body: {'endAt': at(9, 30)});
    expect(r.statusCode, 200);
    await call('POST', '/api/or/bookings/${first['id']}/cancel', token: admin);
    r = await call('PUT', '/api/or/bookings/${second['id']}',
        token: admin, body: {'startAt': at(8, 30), 'endAt': at(9, 30)});
    expect(r.statusCode, 200);
  });

  test('validation', () async {
    expect((await json(await book({'endAt': at(7)})))['code'], 'invalid_time_range');
    expect((await json(await book({'surgeon': ' '})))['code'], 'surgeon_required');
    expect((await json(await book({'pid': 'NOPE'})))['code'], 'patient_not_found');
    expect((await json(await book({'roomId': 999})))['code'], 'or_room_not_found');
    await call('PUT', '/api/or/rooms/$or2', token: admin, body: {'active': false});
    expect((await json(await book({'roomId': or2})))['code'], 'or_room_not_found');
  });

  test('start puts the patient on the Surgery board; finishing on the board completes the booking',
      () async {
    // Take P1 off the board first (registration puts everyone on it).
    await call('POST', '/api/patients/P1/finish-surgery', token: admin);
    expect(await json(await call('GET', '/api/patients?inSurgery=true', token: admin)),
        isNot(contains(predicate((p) => (p as Map)['pid'] == 'P1'))));

    final b = await json(await book({}));
    final started = await json(await call('POST', '/api/or/bookings/${b['id']}/start', token: admin));
    expect(started['status'], 'in_progress');
    final board = await json(await call('GET', '/api/patients?inSurgery=true', token: admin)) as List;
    expect(board.map((p) => p['pid']), contains('P1'));

    await call('POST', '/api/patients/P1/finish-surgery', token: admin);
    final after = await json(await call('GET', '/api/or/bookings?pid=P1', token: admin)) as List;
    expect(after.single['status'], 'done');
    final moves = await json(await call('GET', '/api/patients/P1/movements', token: admin)) as List;
    expect(moves.map((m) => m['action']), containsAll(['Surgery started', 'Surgery finished']));
  });

  test('roles', () async {
    final nurse = await makeUser('nina', 'Nurse');
    final rec = await makeUser('rec', 'Reception');
    final doc = await makeUser('doc', 'Doctor');
    final cash = await makeUser('cash', 'Billing');
    expect((await call('GET', '/api/or/bookings', token: nurse)).statusCode, 200);
    expect((await book({}, token: nurse)).statusCode, 403);
    expect((await call('GET', '/api/or/bookings', token: cash)).statusCode, 403);
    final b = await json(await book({}, token: rec));
    expect((await call('POST', '/api/or/bookings/${b['id']}/start', token: rec)).statusCode, 403);
    expect((await call('POST', '/api/or/bookings/${b['id']}/start', token: doc)).statusCode, 200);
    expect((await call('POST', '/api/or/rooms', token: doc, body: {'name': 'X'})).statusCode, 403);
  });
}
