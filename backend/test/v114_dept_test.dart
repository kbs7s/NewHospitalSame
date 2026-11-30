import 'dart:convert';

import 'package:test/test.dart';

import 'package:hospital_backend/utils/dept_home.dart';

import 'helpers.dart';

/// 1.14.0: each department's home — its numbers, 14 days of counts and
/// the month's top 5, for the roles of that department only.
void main() {
  late TestServer s;
  late Map<String, String> t;
  const roles = [
    'Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'RoomManager', 'Radiology', 'Accountant', 'Insurance',
  ];
  setUp(() async {
    s = await TestServer.start();
    t = {'Admin': s.admin};
    for (final r in roles) {
      t[r] = await s.makeUser('u${r.toLowerCase()}', r);
    }
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String role, String path) async {
    final r = await s.call('GET', path, token: t[role]);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  test('only the department\'s roles (and Admin) open its home (role × route)', () async {
    for (final d in deptHomes) {
      for (final role in ['Admin', ...roles]) {
        final (code, body) = await call(role, '/api/dept/${d.id}');
        final ok = role == 'Admin' || d.roles.contains(role);
        expect(code, ok ? 200 : 403, reason: '$role ${d.id}');
        if (ok) {
          expect((body['days'] as List).length, 14, reason: d.id);
          expect(body['metrics'], isA<Map>());
        }
      }
    }
    expect((await call('Admin', '/api/dept/nope')).$1, 404);
    expect((await s.call('GET', '/api/dept/lab')).statusCode, 401);
  });

  test('counts per day and the top 5', () async {
    await s.addPatient('P1', extra: {'doctorName': 'Dr Karim'});
    await s.addPatient('P2', extra: {'doctorName': 'Dr Karim'});
    await s.addPatient('P3', extra: {'doctorName': 'Dr Huda'});
    final (_, b) = await call('Reception', '/api/dept/patients');
    expect((b['days'] as List).last['count'], 3);
    expect(b['top'], [
      {'name': 'Dr Karim', 'count': 2},
      {'name': 'Dr Huda', 'count': 1},
    ]);
    expect(b['metrics']['registrationsToday'], 3);
    final n = DateTime.now();
    final today = '${n.year}-${'${n.month}'.padLeft(2, '0')}-${'${n.day}'.padLeft(2, '0')}';
    s.appDb.db.execute(
        "INSERT INTO acc_sheets (kind, number, day, patient, data, created_by) VALUES ('ops', 1, ?, 'X', '{}', 'a');", [today]);
    final (_, a) = await call('Accountant', '/api/dept/accounts');
    expect((a['days'] as List).last['count'], 1);
  });

  test("Admin's switches apply; the home carries counts only, never patients", () async {
    for (final (role, dept, feature) in [
      ('Lab', 'lab', 'lab'),
      ('Radiology', 'imaging', 'imaging'),
      ('Billing', 'billing', 'invoices'),
      ('Accountant', 'accounts', 'accounts'),
      ('Writer', 'letters', 'letters'),
      ('Lab', 'blood', 'blood_bank'),
      ('Nurse', 'patients', 'patient_list'),
    ]) {
      expect((await call(role, '/api/dept/$dept')).$1, 200, reason: '$role $dept');
      await s.call('PUT', '/api/admin/roles/$role/access', token: s.admin, body: {feature: false});
      final (code, err) = await call(role, '/api/dept/$dept');
      expect([code, err['code']], [403, 'feature_off'], reason: '$role $dept');
      await s.call('POST', '/api/admin/roles/$role/access/reset', token: s.admin);
    }
    await s.addPatient('P9', extra: {'pName': 'Secret Name', 'doctorName': 'Dr K'});
    s.appDb.db.execute(
        "INSERT INTO acc_sheets (kind, number, day, patient, data, created_by) VALUES ('ops', 1, '2026-01-01', 'Secret Name', '{}', 'a');");
    for (final d in deptHomes) {
      final (_, b) = await call('Admin', '/api/dept/${d.id}');
      expect((b as Map).keys.toSet(), {'dept', 'metrics', 'series', 'alerts', 'days', 'top'}, reason: d.id);
      expect(jsonEncode(b), isNot(contains('Secret Name')), reason: d.id);
      expect(jsonEncode(b), isNot(contains('P9')), reason: d.id);
    }
  });
}
