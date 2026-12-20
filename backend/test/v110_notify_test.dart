import 'package:test/test.dart';

import 'helpers.dart';

/// 1.10.0, stage C: notifications go to the right users only, never to
/// the person who caused them, and each type can be switched off.
void main() {
  late TestServer s;
  late Map<String, String> t;
  final seen = <String, int>{};
  setUp(() async {
    s = await TestServer.start();
    seen.clear();
    t = {'admin': s.admin};
    for (final (name, role) in [
      ('desk', 'Reception'),
      ('nina', 'Nurse'),
      ('noor', 'Nurse'),
      ('rooms', 'RoomManager'),
      ('karim', 'Doctor'),
      ('laith', 'Doctor'),
      ('rami', 'ResidentDoctor'),
      ('lab1', 'Lab'),
      ('cash', 'Billing'),
      ('writer', 'Writer'),
    ]) {
      t[name] = await s.makeUser(name, role);
    }
    // Dr Karim's sign-in is linked on the doctor (Admin → Doctors).
    final d = await s.json(await s.call('POST', '/api/doctors', token: s.admin, body: {'name': 'Dr Karim', 'type': 'surgeon'})) as Map;
    await s.call('PUT', '/api/doctors/${d['id']}', token: s.admin, body: {'username': 'karim'});
  });
  tearDown(() => s.close());

  /// Each user's new notifications since the last look, as "type"
  /// (oldest first).
  Future<Map<String, List<String>>> inbox() async {
    final out = <String, List<String>>{};
    for (final MapEntry(key: name, value: token) in t.entries) {
      final r = await s.json(await s.call('GET', '/api/notifications?after=${seen[name] ?? 0}', token: token)) as Map;
      final items = (r['items'] as List).reversed.toList();
      if (items.isNotEmpty) {
        out[name] = [for (final n in items) n['type'] as String];
        seen[name] = items.last['id'] as int;
      }
      await s.call('POST', '/api/notifications/read-all', token: token);
    }
    return out;
  }

  test('a stay, step by step: who hears what', () async {
    // Reception registers a patient of Dr Karim.
    expect((await s.call('POST', '/api/patients', token: t['desk'], body: {'pid': 'P1', 'pName': 'Sara', 'doctorName': 'Dr Karim'}))
        .statusCode, 201);
    expect(await inbox(), {
      'nina': ['patient_admitted'],
      'noor': ['patient_admitted'],
      'rooms': ['patient_admitted'],
      'karim': ['patient_assigned'],
    });

    // Nina assigns a room; the room manager moves the patient.
    await s.call('POST', '/api/patients/P1/assign-floor', token: t['nina'], body: {'roomNumber': '12', 'floor': '3'});
    expect(await inbox(), {'noor': ['room_assigned'], 'rooms': ['room_assigned']});
    await s.call('POST', '/api/patients/P1/assign-floor', token: t['rooms'], body: {'roomNumber': '14', 'floor': '3'});
    expect(await inbox(), {'nina': ['transfer'], 'noor': ['transfer']});

    // The doctor writes an order and orders a lab test; the lab enters an abnormal result.
    await s.call('POST', '/api/tasks', token: t['karim'], body: {'pid': 'P1', 'type': 'note', 'text': 'Keep fasting'});
    s.appDb.db.execute("INSERT INTO lab_tests (name, ref_low, ref_high) VALUES ('K', 3.5, 5.1);");
    final testId = s.appDb.db.lastInsertRowId;
    // 1.21: the resident doctor asks for lab tests.
    final orders = await s.json(await s.call('POST', '/api/lab/orders', token: t['rami'], body: {'pid': 'P1', 'testIds': [testId]})) as List;
    expect(await inbox(), {
      'nina': ['doctor_order'],
      'noor': ['doctor_order'],
      'rooms': ['doctor_order'],
      'lab1': ['lab_order'],
    });
    await s.call('POST', '/api/lab/orders/${orders.single['id']}/result', token: t['lab1'], body: {'value': '6.2'});
    final karim = await s.json(await s.call('GET', '/api/notifications', token: t['karim'])) as Map;
    expect((karim['items'] as List).first['params'], containsPair('abnormal', true));
    expect((await inbox()).keys, ['karim'], reason: 'only the patient\'s own doctor');

    // A bill, then the discharge is blocked until Billing allows it.
    await s.call('POST', '/api/billing/invoices', token: t['cash'], body: {
      'pid': 'P1',
      'items': [{'description': 'Visit', 'qty': 1, 'unitPrice': 50000}],
    });
    expect((await s.call('POST', '/api/patients/P1/discharge', token: t['nina'])).statusCode, 409);
    expect(await inbox(), {'cash': ['discharge_blocked'], 'admin': ['discharge_override']});
    await s.call('POST', '/api/money/patients/P1/discharge-approval', token: t['cash'], body: {'reason': 'Pays tomorrow'});
    expect(await inbox(), {'desk': ['discharge_approved']});
    expect((await s.call('POST', '/api/patients/P1/discharge', token: t['nina'])).statusCode, 200);
    expect(await inbox(), {'noor': ['bed_to_clean'], 'rooms': ['bed_to_clean']});
  });

  test('Admin switches a type off; reminders come once; read and unread are per user', () async {
    final settings = await s.json(await s.call('GET', '/api/notifications/settings', token: s.admin)) as Map;
    // 25 in 1.10, 8 more in 1.11, 2 in 1.13; 1.16 retired the clinic's
    // two; 1.17 added the money changes' two; 1.20 the payment requests.
    expect((settings['types'] as List).length, 36);
    expect((await s.call('GET', '/api/notifications/settings', token: t['desk'])).statusCode, 403);
    expect((await s.call('PUT', '/api/notifications/settings', token: s.admin, body: {'nope': false})).statusCode, 400);
    await s.call('PUT', '/api/notifications/settings', token: s.admin, body: {'patient_admitted': false});
    await s.call('POST', '/api/patients', token: t['desk'], body: {'pid': 'P2', 'pName': 'Ali'});
    expect(await inbox(), isEmpty);

    // A medication due: one reminder, however often the app asks.
    s.appDb.db.execute('''
      INSERT INTO nurse_tasks (pid, type, text, due_at, created_by, created_by_role)
      VALUES ('P2', 'medication', 'Paracetamol 1 g', datetime('now', '-5 minutes'), 'karim', 'Doctor');
    ''');
    for (var i = 0; i < 3; i++) {
      await s.call('GET', '/api/notifications', token: t['nina']);
    }
    expect(s.count("SELECT COUNT(*) FROM notifications WHERE username = 'nina' AND type = 'medication_due';"), 1);
    expect(s.count("SELECT COUNT(*) FROM notifications WHERE username = 'rooms' AND type = 'medication_due';"), 0,
        reason: 'medication is for nurses only');

    var mine = await s.json(await s.call('GET', '/api/notifications', token: t['nina'])) as Map;
    expect(mine['unread'], 1);
    final id = (mine['items'] as List).single['id'];
    // Someone else can't mark it read.
    await s.call('POST', '/api/notifications/$id/read', token: t['noor']);
    expect((await s.json(await s.call('GET', '/api/notifications', token: t['nina'])) as Map)['unread'], 1);
    await s.call('POST', '/api/notifications/$id/read', token: t['nina']);
    mine = await s.json(await s.call('GET', '/api/notifications', token: t['nina'])) as Map;
    expect([mine['unread'], (mine['items'] as List).single['read']], [0, true]);

    // A cash shift left open from yesterday (Billing), an account locked (Admin).
    s.appDb.db.execute("INSERT INTO cash_shifts (username, opened_at) VALUES ('cash', datetime('now', '-1 day', '-2 hours'));");
    await s.call('GET', '/api/notifications', token: t['cash']);
    for (var i = 0; i < 5; i++) {
      await s.call('POST', '/api/login', body: {'username': 'desk', 'password': 'wrong'});
    }
    final box = await inbox();
    expect(box['cash'], ['shift_left_open']);
    expect(box['admin'], ['account_locked']);
  });

  test('the doctor hears about their own OR bookings, made by someone else', () async {
    await s.call('POST', '/api/patients', token: t['desk'], body: {'pid': 'P3', 'pName': 'Omar', 'doctorName': 'Dr Karim'});
    await inbox();
    s.appDb.db.execute("INSERT INTO operating_rooms (name) VALUES ('OR 1');");
    final start = DateTime.now().add(const Duration(days: 1)).toUtc();
    final b = await s.json(await s.call('POST', '/api/or/bookings', token: t['desk'], body: {
      'roomId': 1, 'pid': 'P3', 'surgeon': 'Dr Karim',
      'startAt': start.toIso8601String(), 'endAt': start.add(const Duration(hours: 1)).toIso8601String(),
    })) as Map;
    await s.call('POST', '/api/or/bookings/${b['id']}/cancel', token: t['desk']);
    expect(await inbox(), {'karim': ['or_booking_changed', 'or_booking_changed']});
    // Notifications are kept 90 days (Data kept).
    final r = await s.json(await s.call('GET', '/api/settings/retention', token: s.admin)) as Map;
    expect([for (final x in r['rules'] as List) if (x['key'] == 'notifications') x['days']], [90]);
  });

  test('papers, letters and money: Reception, Writer, Billing and Admin', () async {
    await s.call('POST', '/api/patients', token: t['desk'], body: {'pid': 'P4', 'pName': 'Huda', 'doctorName': 'Dr Karim'});
    await inbox();
    // A doctor issues a sick leave: Reception can print it, the Writer can write a letter.
    final d = await s.json(await s.call('POST', '/api/documents', token: t['karim'], body: {
      'pid': 'P4', 'type': 'sick_leave', 'content': {'fromDate': '2026-10-01', 'toDate': '2026-10-05'},
    })) as Map;
    await s.call('POST', '/api/documents/${d['id']}/issue', token: t['karim']);
    expect(await inbox(), {'desk': ['paper_ready'], 'writer': ['document_issued']});

    // An incoming letter left 3 days without an answer.
    final l = await s.json(await s.call('POST', '/api/letters', token: t['writer'], body: {
      'direction': 'incoming', 'correspondent': 'Ministry', 'subject': 'Training', 'letterDate': '2026-10-01',
    })) as Map;
    s.appDb.db.execute("UPDATE letters SET received_at = datetime('now', '-4 days'), created_at = datetime('now', '-4 days') WHERE id = ?;",
        [l['id']]);
    expect(await inbox(), {'writer': ['letter_unanswered']});

    // A discount over Billing's limit waits for Admin; the answer goes back to the cashier.
    final inv = await s.json(await s.call('POST', '/api/billing/invoices', token: t['cash'], body: {
      'pid': 'P4',
      'items': [{'description': 'Visit', 'qty': 1, 'unitPrice': 100000}],
      'discount': 50000,
      'discountReason': 'Family',
    })) as Map;
    expect(await inbox(), {'admin': ['discount_pending']});
    await s.call('POST', '/api/billing/invoices/${inv['id']}/discount', token: s.admin, body: {'decision': 'approve'});
    expect(await inbox(), {'cash': ['discount_decided']});

    // Paid in full: Reception hears the patient is clear.
    await s.call('POST', '/api/billing/invoices/${inv['id']}/payments', token: t['cash'], body: {'amount': 50000, 'method': 'cash'});
    expect(await inbox(), {'desk': ['patient_cleared']});
  });
}
