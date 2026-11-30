import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';

import 'helpers.dart';

/// 1.11.0, stage A: imaging (radiology) like the lab.
void main() {
  late TestServer s;
  late Map<String, String> t;
  const roles = ['Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'RoomManager', 'Radiology'];
  setUp(() async {
    s = await TestServer.start();
    t = {'Admin': s.admin};
    for (final r in roles) {
      t[r] = await s.makeUser('u${r.toLowerCase()}', r);
    }
    // The Doctor account is the patient's doctor.
    final d = await s.json(await s.call('POST', '/api/doctors', token: s.admin, body: {'name': 'Dr Rad', 'type': 'surgeon'})) as Map;
    await s.call('PUT', '/api/doctors/${d['id']}', token: s.admin, body: {'username': 'udoctor'});
    await s.addPatient('P1', extra: {'doctorName': 'Dr Rad'});
  });
  tearDown(() => s.close());

  Future<Response> upload(String token, int orderId, List<int> bytes, String name) async => s.handler(Request(
      'POST', Uri.parse('http://localhost/api/radiology/orders/$orderId/images'),
      headers: {'authorization': 'Bearer $token', 'x-file-name': Uri.encodeComponent(name)}, body: bytes));

  Future<Map> order(String token, {bool urgent = false}) async {
    final exams = await s.json(await s.call('GET', '/api/radiology/exams', token: token)) as List;
    final r = await s.call('POST', '/api/radiology/orders', token: token, body: {
      'pid': 'P1',
      'examIds': [exams.first['id']],
      'priority': urgent ? 'urgent' : 'routine',
      'notes': 'Cough for 2 weeks',
    });
    expect(r.statusCode, 201);
    return ((await s.json(r)) as List).single as Map;
  }

  /// The user's imaging notifications.
  List<String> inbox(String user) => [
        for (final r in s.appDb.db.select(
            "SELECT type FROM notifications WHERE username = ? AND type LIKE 'rad_%' ORDER BY id;", [user]))
          r['type'] as String
      ];

  test('common X-rays are there to start; each exam has AR/EN names, modality and body part', () async {
    final exams = await s.json(await s.call('GET', '/api/radiology/exams', token: t['Doctor'])) as List;
    expect(exams.length, 10);
    expect(exams.first, containsPair('modality', 'xray'));
    expect((exams.first as Map)['nameAr'], isNotEmpty);
    expect((exams.first as Map)['bodyPart'], isNotEmpty);
    final e = await s.json(await s.call('POST', '/api/radiology/exams',
        token: s.admin, body: {'name': 'CT brain', 'nameAr': 'مفراس الدماغ', 'modality': 'ct', 'bodyPart': 'Head'})) as Map;
    expect([e['modality'], e['nameAr']], ['ct', 'مفراس الدماغ']);
    expect((await s.call('POST', '/api/radiology/exams', token: s.admin, body: {'name': 'x', 'modality': 'pet'})).statusCode, 400);
  });

  test('who may do what (role × route)', () async {
    final o = await order(t['Doctor']!);
    final id = o['id'];
    Future<int> code(String role, String m, String path, [Object? body]) async =>
        (await s.call(m, path, token: t[role], body: body)).statusCode;
    for (final role in ['Admin', ...roles]) {
      final viewer = ['Admin', 'Doctor', 'Nurse', 'Radiology'].contains(role);
      expect(await code(role, 'GET', '/api/radiology/exams'), viewer || role == 'Billing' ? 200 : 403, reason: '$role exams');
      expect(await code(role, 'GET', '/api/radiology/orders'), viewer ? 200 : 403, reason: '$role orders');
      expect(await code(role, 'GET', '/api/radiology/orders/$id'), viewer ? 200 : 403, reason: '$role order');
      expect(await code(role, 'POST', '/api/radiology/exams', {'name': 'E $role', 'modality': 'us'}),
          role == 'Admin' ? 201 : 403, reason: '$role add exam');
      // 1.20: imaging adds an exam for a patient itself.
      if (!['Admin', 'Doctor', 'Radiology'].contains(role)) {
        expect(await code(role, 'POST', '/api/radiology/orders', {'pid': 'P1', 'examIds': [1]}), 403, reason: '$role order');
      }
      if (!['Admin', 'Radiology'].contains(role)) {
        expect(await code(role, 'POST', '/api/radiology/orders/$id/done'), 403, reason: '$role done');
        expect(await code(role, 'POST', '/api/radiology/orders/$id/report', {'findings': 'x'}), 403, reason: '$role report');
        expect((await upload(t[role]!, id as int, [0xFF, 0xD8, 0xFF, 0], 'a.jpg')).statusCode, 403, reason: '$role upload');
      }
      if (!['Admin', 'Doctor', 'Radiology'].contains(role)) {
        expect(await code(role, 'POST', '/api/radiology/orders/$id/cancel', {'reason': 'x'}), 403, reason: '$role cancel');
      }
    }
  });

  test('order → done → report → correction; the doctor hears; every version kept; Admin edits logged', () async {
    final o = await order(t['Doctor']!, urgent: true);
    final id = o['id'];
    expect(o['status'], 'ordered');
    expect(inbox('uradiology'), ['rad_order']);
    final urgent = s.appDb.db.select("SELECT params FROM notifications WHERE type = 'rad_order';").single['params'] as String;
    expect(urgent, contains('"urgent":true'));
    // Done: image taken; then it can no longer be cancelled.
    var r = await s.json(await s.call('POST', '/api/radiology/orders/$id/done', token: t['Radiology'])) as Map;
    expect(r['status'], 'done');
    expect((await s.call('POST', '/api/radiology/orders/$id/cancel', token: t['Doctor'], body: {'reason': 'x'})).statusCode, 400);
    expect((await s.call('POST', '/api/radiology/orders/$id/report', token: t['Radiology'], body: {'findings': ' '})).statusCode, 400);
    r = await s.json(await s.call('POST', '/api/radiology/orders/$id/report', token: t['Radiology'],
        body: {'findings': 'Right lower lobe opacity.', 'impression': 'Pneumonia', 'abnormal': true})) as Map;
    expect([r['status'], r['abnormal'], r['version']], ['reported', true, 1]);
    expect(inbox('udoctor'), ['rad_result']);
    expect(s.appDb.db.select("SELECT params FROM notifications WHERE type = 'rad_result';").single['params'], contains('"abnormal":true'));
    // A correction keeps the first version; Admin's is logged.
    r = await s.json(await s.call('POST', '/api/radiology/orders/$id/report', token: s.admin,
        body: {'findings': 'Right lower lobe consolidation.', 'impression': 'Pneumonia', 'abnormal': true})) as Map;
    expect([r['version'], (r['versions'] as List).length], [2, 2]);
    expect([for (final v in r['versions'] as List) v['findings']], ['Right lower lobe consolidation.', 'Right lower lobe opacity.']);
    expect(s.count("SELECT COUNT(*) FROM edit_log WHERE area = 'imaging';"), 1);
    expect(s.count("SELECT COUNT(*) FROM patient_movements WHERE pid = 'P1' AND action = 'Imaging report';"), 2);
  });

  test('cancel needs a reason, tells whoever ordered; exams linked to a price go on the stay invoice once', () async {
    final exams = await s.json(await s.call('GET', '/api/radiology/exams', token: s.admin)) as List;
    await s.call('POST', '/api/billing/services',
        token: s.admin, body: {'name': 'Chest X-ray', 'price': 25000, 'radiologyExamId': exams.first['id']});
    final a = await order(t['Doctor']!);
    final b = await order(t['Doctor']!);
    for (var i = 0; i < 3; i++) {
      await s.call('GET', '/api/money/patients/P1/account', token: s.admin);
    }
    expect(s.count("SELECT COUNT(*) FROM invoice_items WHERE auto_source LIKE 'rad:%';"), 2);
    expect((await s.call('POST', '/api/radiology/orders/${a['id']}/cancel', token: t['Radiology'], body: {})).statusCode, 400);
    final c = await s.json(await s.call('POST', '/api/radiology/orders/${a['id']}/cancel',
        token: t['Radiology'], body: {'reason': 'Patient refused'})) as Map;
    expect([c['status'], c['cancelReason']], ['cancelled', 'Patient refused']);
    expect(inbox('udoctor'), ['rad_cancelled']);
    expect(s.count("SELECT COUNT(*) FROM invoice_items WHERE auto_source LIKE 'rad:%';"), 1);
    expect(s.count("SELECT COUNT(*) FROM invoice_items WHERE auto_source = 'rad:${b['id']}';"), 1);
  });

  test('images: JPG/PNG/PDF and DICOM up to 20 MB, kept on disk; others refused', () async {
    final o = await order(t['Doctor']!);
    final id = o['id'] as int;
    var r = await upload(t['Radiology']!, id, [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3], 'chest.jpg');
    expect(r.statusCode, 201);
    final dicom = [...List.filled(128, 0), 0x44, 0x49, 0x43, 0x4D, 1, 2];
    r = await upload(t['Radiology']!, id, dicom, 'chest.dcm');
    expect(r.statusCode, 201);
    final images = ((await s.json(r)) as Map)['images'] as List;
    expect([for (final i in images) i['mime']], ['image/jpeg', 'application/dicom']);
    expect((await upload(t['Radiology']!, id, 'hello'.codeUnits, 'a.txt')).statusCode, 400);
    expect((await upload(t['Radiology']!, id, List.filled(20 * 1024 * 1024 + 1, 0xFF), 'big.jpg')).statusCode, 413);
    // Stored as files, never inside the database.
    expect(s.appDb.db.select("SELECT * FROM sqlite_master WHERE sql LIKE '%BLOB%' AND name LIKE 'radiology%';"), isEmpty);
    final file = await s.call('GET', '/api/radiology/orders/$id/images/${images.first['id']}', token: t['Nurse']);
    expect([file.statusCode, file.headers['content-type']], [200, 'image/jpeg']);
    expect(await file.read().expand((c) => c).toList(), [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
  });

  test('an old database learns the Radiology role', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_rad_');
    final path = '${dir.path}/old.db';
    final raw = sqlite3.open(path);
    raw.execute('''
      CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL,
        role TEXT NOT NULL CHECK (role IN ('Admin', 'Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'Member', 'RoomManager')),
        must_change_password INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL DEFAULT (datetime('now')));
    ''');
    raw.execute("INSERT INTO users (username, password_hash, role) VALUES ('rooms1', 'x', 'RoomManager');");
    raw.dispose();
    final db = AppDatabase.open(path: path);
    db.db.execute("INSERT INTO users (username, password_hash, role) VALUES ('xray1', 'x', 'Radiology');");
    expect([for (final r in db.db.select('SELECT role FROM users ORDER BY id;')) r['role']], ['RoomManager', 'Radiology']);
    db.close();
    await dir.delete(recursive: true);
  });
}
