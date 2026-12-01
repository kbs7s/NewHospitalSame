import 'dart:convert';
import 'dart:io';

import 'package:hospital_backend/db.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/utils/sessions.dart';
import 'helpers.dart';

/// 1.16.0: the resident doctor (every inpatient's care) and the patients
/// screen (a TV showing who is in hospital).
void main() {
  late TestServer s;
  final t = <String, String>{};

  setUp(() async {
    s = await TestServer.start();
    for (final r in ['ResidentDoctor', 'Display', 'Doctor', 'Nurse', 'Reception', 'Lab', 'Billing']) {
      t[r] = await s.makeUser('u${r.toLowerCase()}', r);
    }
    t['Admin'] = s.admin;
    await s.addPatient('P1', extra: {
      'pName': 'Zainab Ali',
      'doctorName': 'Dr K',
      'phone': '07701112222',
      'conditionDescription': 'Appendicitis',
      'roomNumber': '12',
      'floor': '3',
    });
    await s.addPatient('P2', extra: {'pName': 'Omar Hassan'});
  });
  tearDown(() => s.close());

  Future<int> code(String role, String method, String path, [Object? body]) async =>
      (await s.call(method, path, token: t[role], body: body)).statusCode;

  test('the resident doctor orders labs, imaging, nursing tasks and blood; no registration, money or admin', () async {
    final test1 = await s.json(await s.call('POST', '/api/lab/tests', token: s.admin, body: {'name': 'CBC'})) as Map;
    final exam = await s.json(await s.call('POST', '/api/radiology/exams',
        token: s.admin, body: {'name': 'Chest X-ray', 'modality': 'xray'})) as Map;
    expect(await code('ResidentDoctor', 'GET', '/api/patients'), 200);
    expect(await code('ResidentDoctor', 'GET', '/api/patients/P1'), 200);
    expect(await code('ResidentDoctor', 'POST', '/api/lab/orders', {'pid': 'P1', 'testIds': [test1['id']]}), 201);
    expect(await code('ResidentDoctor', 'POST', '/api/radiology/orders', {'pid': 'P1', 'examIds': [exam['id']]}), 201);
    expect(await code('ResidentDoctor', 'GET', '/api/lab/orders?pid=P1&status=all'), 200);
    expect(await code('ResidentDoctor', 'GET', '/api/radiology/orders?pid=P1&status=all'), 200);
    // Medication and treatment orders are nursing tasks; the nurses hear.
    expect(
        await code('ResidentDoctor', 'POST', '/api/tasks',
            {'pid': 'P1', 'type': 'medication', 'text': 'Ceftriaxone 1 g IV', 'repeatHours': 12}),
        201);
    expect(
        s.appDb.db.select("SELECT type FROM notifications WHERE username = 'unurse';").map((r) => r['type']).toList(),
        contains('doctor_order'));
    expect(await code('ResidentDoctor', 'GET', '/api/tasks?pid=P1'), 200);
    expect(await code('ResidentDoctor', 'POST', '/api/blood/requests', {'pid': 'P1', 'component': 'RBC', 'bags': 1}),
        201);
    expect(await code('ResidentDoctor', 'GET', '/api/blood/patients/P1'), 200);
    // Not the blood bank itself, the registration, money or admin.
    expect(await code('ResidentDoctor', 'GET', '/api/blood/dashboard'), 403);
    expect(await code('ResidentDoctor', 'POST', '/api/patients', {'pid': 'P3', 'pName': 'X'}), 403);
    expect(await code('ResidentDoctor', 'PUT', '/api/patients/P1', {'pName': 'Changed'}), 403);
    expect(await code('ResidentDoctor', 'GET', '/api/billing/invoices'), 403);
    expect(await code('ResidentDoctor', 'GET', '/api/money/shifts'), 403);
    expect(await code('ResidentDoctor', 'GET', '/api/users'), 403);
    expect(await code('ResidentDoctor', 'GET', '/api/admin/roles'), 403);
    expect(await code('ResidentDoctor', 'GET', '/api/insurance/cases'), 403);
    // Its home numbers, and its card on Admin's Roles home.
    final home = await s.json(await s.call('GET', '/api/home-stats', token: t['ResidentDoctor'])) as Map;
    expect((home['metrics'] as Map).keys, containsAll(['inHospital', 'ordersToday']));
    expect((home['metrics'] as Map)['ordersToday'], 1);
    final cards = await s.json(await s.call('GET', '/api/admin/roles', token: s.admin)) as List;
    expect([for (final c in cards) c['role']], containsAll(['ResidentDoctor', 'Display']));
  });

  test('the patients screen: one read-only board, 403 everywhere else', () async {
    for (final (method, path) in [
      ('GET', '/api/patients'),
      ('GET', '/api/patients/P1'),
      ('GET', '/api/patients/lookup?q=Zainab'),
      ('GET', '/api/tasks'),
      ('GET', '/api/lab/orders'),
      ('GET', '/api/billing/invoices'),
      ('GET', '/api/notifications'),
      ('GET', '/api/home-stats'),
      ('GET', '/api/dept/patients'),
      ('GET', '/api/doctors'),
      ('PUT', '/api/display/settings'),
      ('POST', '/api/patients'),
    ]) {
      expect(await code('Display', method, path, method == 'GET' ? null : {}), 403, reason: '$method $path');
    }
    expect(await code('Display', 'GET', '/api/me'), 200);
    expect(await code('Display', 'GET', '/api/settings/branding'), 200);
    final board = await s.json(await s.call('GET', '/api/display/board', token: t['Display'])) as Map;
    expect(board['columns'], ['name', 'room', 'doctor', 'status']);
    final rows = board['patients'] as List;
    expect(rows.length, 2);
    final z = rows.firstWhere((r) => r['name'] == 'Zainab Ali') as Map;
    expect([z['room'], z['floor'], z['doctor']], ['12', '3', 'Dr K']);
    expect(z['status'], isIn(['floor', 'surgery', 'waiting_room']));
    // Never a diagnosis, phone, file number or money.
    final text = jsonEncode(board);
    for (final secret in ['07701112222', 'Appendicitis', 'P1', 'pid', 'phone', 'balance']) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
    // Discharged patients leave the board.
    s.appDb.db.execute("UPDATE patients SET discharged = 1 WHERE pid = 'P2';");
    expect(((await s.json(await s.call('GET', '/api/display/board', token: t['Display']))) as Map)['patients'],
        hasLength(1));
    // Other roles may not read the board.
    expect(await code('Nurse', 'GET', '/api/display/board'), 403);
  });

  test('Admin chooses the columns; only allowed ones', () async {
    expect(await code('Admin', 'PUT', '/api/display/settings', {'columns': ['phone'], 'pageSeconds': 10}), 400);
    expect(await code('Admin', 'PUT', '/api/display/settings', {'columns': ['room', 'status'], 'pageSeconds': 2}), 400);
    expect(await code('Admin', 'PUT', '/api/display/settings', {'columns': ['status', 'room'], 'pageSeconds': 20}), 200);
    final board = await s.json(await s.call('GET', '/api/display/board', token: t['Display'])) as Map;
    expect([board['columns'], board['pageSeconds']], [['room', 'status'], 20]);
    expect(((board['patients'] as List).first as Map).containsKey('name'), isFalse);
    final set = await s.json(await s.call('GET', '/api/display/settings', token: t['Display'])) as Map;
    expect(set['available'], ['name', 'room', 'doctor', 'status', 'admitted']);
  });

  test('the screen stays signed in while it refreshes', () async {
    // Its board request counts as activity, like any other screen.
    s.appDb.db.execute("UPDATE sessions SET last_seen = datetime('now', '-11 hours') WHERE token = ?;", [SessionStore.hashToken(t['Display']!)]);
    expect(await code('Display', 'GET', '/api/display/board'), 200);
    final seen = s.appDb.db
        .select("SELECT last_seen >= datetime('now', '-1 minute') AS fresh FROM sessions WHERE token = ?;",
            [SessionStore.hashToken(t['Display']!)])
        .single['fresh'];
    expect(seen, 1);
  });

  test('an old database learns both new roles; nobody is lost', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_v116_');
    final path = '${dir.path}/old.db';
    final raw = sqlite3.open(path);
    raw.execute('''
      CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL,
        role TEXT NOT NULL CHECK (role IN ('Admin', 'Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'Member',
          'RoomManager', 'Radiology', 'Accountant', 'Insurance')),
        must_change_password INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL DEFAULT (datetime('now')),
        disabled INTEGER NOT NULL DEFAULT 0);
    ''');
    raw.execute("INSERT INTO users (username, password_hash, role, disabled) VALUES ('ins1', 'h1', 'Insurance', 1);");
    raw.dispose();
    final db = AppDatabase.open(path: path);
    db.db.execute("INSERT INTO users (username, password_hash, role) VALUES ('res1', 'x', 'ResidentDoctor');");
    db.db.execute("INSERT INTO users (username, password_hash, role) VALUES ('tv1', 'x', 'Display');");
    expect(
        [for (final r in db.db.select('SELECT username, password_hash, role, disabled FROM users ORDER BY id;')) r.values],
        [
          ['ins1', 'h1', 'Insurance', 1],
          ['res1', 'x', 'ResidentDoctor', 0],
          ['tv1', 'x', 'Display', 0],
        ]);
    expect(() => db.db.execute("INSERT INTO users (username, password_hash, role) VALUES ('z', 'x', 'Nope');"),
        throwsA(isA<SqliteException>()));
    db.close();
    await dir.delete(recursive: true);
  });
}
