import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';

import 'helpers.dart';

/// 1.10.0, stage B: the Room manager role and who may edit what.
void main() {
  late TestServer s;
  late Map<String, String> token;
  const others = ['Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'RoomManager', 'Member'];
  setUp(() async {
    s = await TestServer.start();
    token = {'Admin': s.admin};
    for (final role in others) {
      token[role] = await s.makeUser('u${role.toLowerCase()}', role);
    }
  });
  tearDown(() => s.close());

  Future<(int, String?)> put(String role, Map<String, Object?> body) async {
    final r = await s.call('PUT', '/api/patients/P1', token: token[role], body: body);
    final j = await s.json(r);
    return (r.statusCode, j is Map ? j['code'] as String? : null);
  }

  test('patient information: Reception only; clinical text: Doctor and Reception; Admin all of it', () async {
    await s.addPatient('P1', extra: {'surgType': 'Hernia', 'doctorName': 'Dr A'});
    for (final role in ['Admin', ...others]) {
      final name = await put(role, {'pName': 'Renamed by $role'});
      // The Writer never reaches patient records at all (plain 403).
      expect(name,
          ['Admin', 'Reception'].contains(role) ? (200, null) : (403, role == 'Writer' ? 'forbidden' : 'field_locked'),
          reason: '$role name');
      final doctor = await put(role, {'doctorName': 'Dr $role'});
      expect(doctor.$1, ['Admin', 'Reception'].contains(role) ? 200 : 403, reason: '$role doctor');
      final clinical = await put(role, {'surgType': 'Op by $role'});
      expect(clinical.$1, ['Admin', 'Reception', 'Doctor'].contains(role) ? 200 : 403, reason: '$role surgery type');
    }
    // A form that sends everything back saves its own part: the Doctor
    // changes the surgery type and leaves the name as it was.
    final p = (await s.json(await s.call('GET', '/api/patients/P1', token: s.admin))) as Map;
    final r = await put('Doctor', {'pName': p['pName'], 'phone': p['phone'], 'surgType': 'Appendectomy'});
    expect(r, (200, null));
    // ...but not a changed name.
    final locked = await s.call('PUT', '/api/patients/P1', token: token['Doctor'], body: {'pName': 'X', 'phone': '1'});
    expect((await s.json(locked) as Map)['params'], {'fields': ['pName', 'phone']});
    expect(s.count("SELECT COUNT(*) FROM patients WHERE p_name = 'X';"), 0);
  });

  test('room and bed: Nurse and Room manager; rooms themselves: Room manager', () async {
    await s.addPatient('P1');
    for (final role in ['Admin', ...others]) {
      final r = await s.call('POST', '/api/patients/P1/assign-floor',
          token: token[role], body: {'roomNumber': '1$role', 'floor': '2'});
      final ok = ['Admin', 'Nurse', 'RoomManager'].contains(role);
      expect(r.statusCode, ok ? 200 : 403, reason: role);
      if (!ok) expect((await s.json(r) as Map)['code'], role == 'Writer' ? 'forbidden' : 'field_locked', reason: role);
    }
    for (final role in ['Admin', ...others]) {
      final r = await s.call('POST', '/api/rooms', token: token[role], body: {'roomNumber': 'R$role', 'floor': '1'});
      expect(r.statusCode, ['Admin', 'RoomManager'].contains(role) ? 201 : 403, reason: role);
    }
    final room = s.appDb.db.select("SELECT id FROM rooms WHERE room_number = 'RRoomManager';").single['id'];
    expect((await s.call('PUT', '/api/rooms/$room', token: token['RoomManager'], body: {'bedCount': 4})).statusCode, 200);
    expect((await s.call('DELETE', '/api/rooms/$room', token: token['RoomManager'])).statusCode, 200);
    expect((await s.call('DELETE', '/api/rooms/$room', token: token['Nurse'])).statusCode, 403);
    // Discharge stays with the nurses.
    expect((await s.call('POST', '/api/patients/P1/discharge', token: token['RoomManager'])).statusCode, 403);
    // The Room manager sees the patients and the floor, read only.
    expect((await s.call('GET', '/api/patients', token: token['RoomManager'])).statusCode, 200);
    expect((await s.call('GET', '/api/patients/sync', token: token['RoomManager'])).statusCode, 200);
    expect((await s.call('GET', '/api/rooms', token: token['RoomManager'])).statusCode, 200);
  });

  test('every Admin change outside its owner is logged; only Admin reads the log', () async {
    await s.addPatient('P1');
    await put('Admin', {'pName': 'Corrected name'});
    await put('Reception', {'phone': '0770'}); // the owner: not logged
    await s.call('POST', '/api/patients/P1/assign-floor', token: s.admin, body: {'roomNumber': '9', 'floor': '1'});
    await s.call('POST', '/api/rooms', token: s.admin, body: {'roomNumber': '9', 'floor': '1'});
    await s.call('POST', '/api/patients/P1/discharge', token: s.admin);
    final log = await s.json(await s.call('GET', '/api/audit/edits', token: s.admin)) as List;
    expect([for (final e in log.reversed) [e['username'], e['area'], e['details']]], [
      ['admin', 'patient', 'registered'], // addPatient is done by Admin
      ['admin', 'patient', 'pName'],
      ['admin', 'room', 'Room 9 · Floor 1'],
      ['admin', 'rooms', 'added 9 · 1'],
      ['admin', 'discharge', 'discharged'],
    ]);
    expect(s.count("SELECT COUNT(*) FROM patient_movements WHERE pid = 'P1' AND action = 'Admin edit';"), 4);
    for (final role in others) {
      expect((await s.call('GET', '/api/audit/edits', token: token[role])).statusCode, 403, reason: role);
    }
  });

  test('an old database learns the Room manager role without losing accounts', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_roles_');
    final path = '${dir.path}/old.db';
    final raw = sqlite3.open(path);
    raw.execute('''
      CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE,
        password_hash TEXT NOT NULL,
        role TEXT NOT NULL CHECK (role IN ('Admin', 'Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'Member')),
        must_change_password INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL DEFAULT (datetime('now')));
    ''');
    raw.execute("INSERT INTO users (username, password_hash, role) VALUES ('nina', 'x', 'Nurse');");
    expect(() => raw.execute("INSERT INTO users (username, password_hash, role) VALUES ('r', 'x', 'RoomManager');"),
        throwsA(isA<SqliteException>()));
    raw.dispose();
    final db = AppDatabase.open(path: path);
    db.db.execute("INSERT INTO users (username, password_hash, role) VALUES ('rooms1', 'x', 'RoomManager');");
    expect([for (final r in db.db.select('SELECT username, role FROM users ORDER BY id;')) '${r['username']}:${r['role']}'],
        ['nina:Nurse', 'rooms1:RoomManager']);
    db.close();
    await dir.delete(recursive: true);
  });
}
