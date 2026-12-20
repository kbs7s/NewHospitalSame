import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'idem.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';

/// Outpatient appointments: booking, doctor clashes, check-in/no-show.
void main() {
  late AppDatabase appDb;
  late Handler handler;
  late String admin, rec;
  late int drA, drB;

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

  String at(int h, [int m = 0]) => DateTime(2030, 5, 6, h, m).toIso8601String();

  Future<Response> book(Map<String, Object?> b, {String? token}) => call('POST', '/api/appointments',
      token: token ?? rec,
      body: {'doctorId': drA, 'patientName': 'Sara', 'phone': '0770', 'startAt': at(9), 'durationMin': 15, ...b});

  setUpAll(() => Passwords.iterations = 1000);

  setUp(() async {
    appDb = AppDatabase.open(path: ':memory:');
    appDb.putSetting('sec_passwordMinLength', '1');
    handler = buildHandler(appDb, SessionStore(appDb.db), logging: false);
    appDb.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.hash('admin-pw')]);
    admin = await login('admin', 'admin-pw');
    rec = await makeUser('rec', 'Reception');
    await call('POST', '/api/doctors', token: admin, body: {'name': 'Dr Karim', 'type': 'surgeon'});
    await call('POST', '/api/doctors', token: admin, body: {'name': 'Dr Huda', 'type': 'surgeon'});
    final docs = await json(await call('GET', '/api/doctors', token: admin)) as List;
    drA = docs.firstWhere((d) => d['name'] == 'Dr Karim')['id'] as int;
    drB = docs.firstWhere((d) => d['name'] == 'Dr Huda')['id'] as int;
    await call('POST', '/api/patients', token: admin, body: {'pid': 'P1', 'pName': 'Ali Hasan', 'phone': '0780'});
  });

  tearDown(() => appDb.close());

  test('book a new visitor or a registered patient', () async {
    var r = await book({});
    expect(r.statusCode, 201);
    var a = await json(r);
    expect([a['doctorName'], a['patientName'], a['status'], a['pid']], ['Dr Karim', 'Sara', 'booked', null]);
    expect(DateTime.parse('${a['endAt']}Z').difference(DateTime.parse('${a['startAt']}Z')).inMinutes, 15);

    // A registered patient: name and phone come from their record.
    a = await json(await book({'pid': 'P1', 'patientName': null, 'phone': null, 'startAt': at(10)}));
    expect([a['patientName'], a['phone'], a['pid']], ['Ali Hasan', '0780', 'P1']);

    final day = await json(await call('GET',
        '/api/appointments?from=${Uri.encodeQueryComponent(DateTime(2030, 5, 6).toIso8601String())}'
        '&to=${Uri.encodeQueryComponent(DateTime(2030, 5, 7).toIso8601String())}&doctorId=$drA',
        token: rec)) as List;
    expect(day.length, 2);
  });

  test('a doctor cannot be double-booked; other doctors can', () async {
    expect((await book({})).statusCode, 201);
    final clash = await book({'patientName': 'Omar', 'startAt': at(9, 10)});
    expect(clash.statusCode, 409);
    final body = await json(clash);
    expect([body['code'], body['params']['doctor'], body['params']['patient']],
        ['appointment_clash', 'Dr Karim', 'Sara']);
    expect((await book({'patientName': 'Omar', 'startAt': at(9, 15)})).statusCode, 201); // right after
    expect((await book({'doctorId': drB, 'patientName': 'Omar', 'startAt': at(9)})).statusCode, 201);
  });

  test('check-in, complete, no-show and what can follow what', () async {
    final a = await json(await book({}));
    final b = await json(await book({'startAt': at(9, 30)}));
    final doc = await makeUser('doc', 'Doctor');
    Future<Response> setStatus(Map appt, String s, {String? token}) =>
        call('POST', '/api/appointments/${appt['id']}/status', token: token ?? rec, body: {'status': s});

    expect((await setStatus(a, 'completed')).statusCode, 400); // must check in first
    final checkedIn = await json(await setStatus(a, 'checked_in'));
    expect([checkedIn['status'], checkedIn['checkedInAt']], ['checked_in', isNotNull]);
    expect((await setStatus(a, 'cancelled')).statusCode, 400);
    expect((await setStatus(a, 'completed', token: doc)).statusCode, 200); // the doctor completes
    expect((await setStatus(b, 'checked_in', token: doc)).statusCode, 403); // desk only

    final ns = await json(await setStatus(b, 'no_show'));
    expect(ns['status'], 'no_show');
    // A no-show frees the slot.
    expect((await book({'patientName': 'Walk-in', 'startAt': at(9, 30)})).statusCode, 201);
    expect((await json(await setStatus(b, 'checked_in')))['code'], 'appointment_bad_status');
  });

  group('undoing a no-show or cancellation', () {
    Future<Response> setStatus(Map appt, String s, {String? token}) =>
        call('POST', '/api/appointments/${appt['id']}/status', token: token ?? rec, body: {'status': s});

    test('a no-show or a cancellation goes back to booked', () async {
      final a = await json(await book({}));
      final b = await json(await book({'startAt': at(10)}));
      expect((await json(await setStatus(a, 'no_show')))['status'], 'no_show');
      expect((await json(await setStatus(a, 'booked')))['status'], 'booked');
      expect((await json(await setStatus(b, 'cancelled')))['status'], 'cancelled');
      final back = await json(await setStatus(b, 'booked'));
      expect([back['status'], back['checkedInAt']], ['booked', null]);
    });

    test('a no-show after check-in goes back to checked in with the original time', () async {
      final a = await json(await book({}));
      final checkedIn = await json(await setStatus(a, 'checked_in'));
      // Make the original check-in time recognisable.
      appDb.db.execute("UPDATE appointments SET checked_in_at = '2030-05-06 06:01:00' WHERE id = ?;", [a['id']]);
      await setStatus(a, 'no_show');
      final back = await json(await setStatus(a, 'checked_in'));
      expect([back['status'], back['checkedInAt']], ['checked_in', '2030-05-06 06:01:00']);
      expect(checkedIn['checkedInAt'], isNotNull);
    });

    test('a slot rebooked in the meantime cannot be taken back', () async {
      final a = await json(await book({}));
      await setStatus(a, 'cancelled');
      expect((await book({'patientName': 'Walk-in'})).statusCode, 201);
      final r = await setStatus(a, 'booked');
      expect(r.statusCode, 409);
      expect((await json(r))['code'], 'appointment_clash');
      final still = appDb.db.select('SELECT status FROM appointments WHERE id = ?;', [a['id']]).first;
      expect(still['status'], 'cancelled');
    });

    test('only the front desk can undo, and completed visits stay completed', () async {
      final a = await json(await book({}));
      final doc = await makeUser('doc', 'Doctor');
      await setStatus(a, 'no_show');
      expect((await setStatus(a, 'booked', token: doc)).statusCode, 403);
      expect((await setStatus(a, 'booked', token: admin)).statusCode, 200);

      final b = await json(await book({'startAt': at(11)}));
      await setStatus(b, 'checked_in');
      await setStatus(b, 'completed');
      expect((await json(await setStatus(b, 'booked')))['code'], 'appointment_bad_status');
      expect((await json(await setStatus(a, 'completed')))['code'], 'appointment_bad_status');
    });
  });

  test('edit is clash-checked; validation; roles', () async {
    final a = await json(await book({}));
    final b = await json(await book({'startAt': at(11)}));
    expect((await json(await call('PUT', '/api/appointments/${b['id']}',
        token: rec, body: {'startAt': at(9, 5)})))['code'], 'appointment_clash');
    expect((await call('PUT', '/api/appointments/${a['id']}', token: rec, body: {'durationMin': 30})).statusCode, 200);

    expect((await json(await book({'patientName': ' '})))['code'], 'patient_name_required');
    expect((await json(await book({'doctorId': 999})))['code'], 'doctor_not_found');
    expect((await json(await book({'durationMin': 1})))['code'], 'invalid_time_range');

    final nurse = await makeUser('nina', 'Nurse');
    final cash = await makeUser('cash', 'Billing');
    expect((await call('GET', '/api/appointments', token: nurse)).statusCode, 200);
    expect((await book({}, token: nurse)).statusCode, 403);
    expect((await call('GET', '/api/appointments', token: cash)).statusCode, 403);
  });
}
