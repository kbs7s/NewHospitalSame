import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';

import 'helpers.dart';

/// Saves that touch several tables are all-or-nothing: a failure in a
/// later step (simulated with a trigger) undoes the earlier steps.
void main() {
  late TestServer s;

  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  group('inTransaction', () {
    test('commits on success and undoes everything on failure', () {
      final db = s.appDb.db;
      db.execute('CREATE TABLE t (v INTEGER);');
      inTransaction(db, () => db.execute('INSERT INTO t VALUES (1);'));
      expect(
          () => inTransaction(db, () {
                db.execute('INSERT INTO t VALUES (2);');
                throw StateError('boom');
              }),
          throwsStateError);
      expect(db.select('SELECT v FROM t;').map((r) => r['v']), [1]);
      expect(db.autocommit, isTrue, reason: 'no transaction left open');
    });

    test('nests: a caught inner failure undoes only the inner part', () {
      final db = s.appDb.db;
      db.execute('CREATE TABLE t (v INTEGER);');
      inTransaction(db, () {
        db.execute('INSERT INTO t VALUES (1);');
        try {
          inTransaction(db, () {
            db.execute('INSERT INTO t VALUES (2);');
            throw StateError('inner');
          });
        } on StateError catch (_) {}
        inTransaction(db, () => db.execute('INSERT INTO t VALUES (3);'));
      });
      expect(db.select('SELECT v FROM t ORDER BY v;').map((r) => r['v']), [1, 3]);
    });

    test('nests: an outer failure also undoes inner parts that succeeded', () {
      final db = s.appDb.db;
      db.execute('CREATE TABLE t (v INTEGER);');
      expect(
          () => inTransaction(db, () {
                inTransaction(db, () => db.execute('INSERT INTO t VALUES (1);'));
                throw StateError('outer');
              }),
          throwsStateError);
      expect(s.count('SELECT COUNT(*) FROM t;'), 0);
      expect(db.autocommit, isTrue);
    });

    test('returns the body result and refuses an async body', () {
      final db = s.appDb.db;
      expect(inTransaction(db, () => 42), 42);
      db.execute('CREATE TABLE t (v INTEGER);');
      expect(
          () => inTransaction(db, () async => db.execute('INSERT INTO t VALUES (1);')), throwsStateError);
      expect(s.count('SELECT COUNT(*) FROM t;'), 0);
    });
  });

  group('billing', () {
    Future<int> invoice() async {
      await s.addPatient('P1');
      final r = await s.call('POST', '/api/billing/invoices', token: s.admin, body: {
        'pid': 'P1',
        'items': [
          {'description': 'Room', 'qty': 1, 'unitPrice': 1000}
        ],
      });
      expect(r.statusCode, 201);
      return (await s.json(r))['id'] as int;
    }

    test('a payment whose audit line fails leaves no payment and unchanged totals', () async {
      final id = await invoice();
      s.failNext('billing_audit');
      final r = await s.call('POST', '/api/billing/invoices/$id/payments',
          token: s.admin, body: {'amount': 400, 'method': 'cash'});
      expect(r.statusCode, 409);
      expect(s.count('SELECT COUNT(*) FROM payments;'), 0);
      final inv = s.appDb.db.select('SELECT paid, status FROM invoices WHERE id = ?;', [id]).first;
      expect([inv['paid'], inv['status']], [0, 'unpaid']);
      expect(s.count("SELECT COUNT(*) FROM billing_audit WHERE action = 'Payment';"), 0);
    });

    test('a payment whose totals update fails is not recorded', () async {
      final id = await invoice();
      s.failNext('invoices', op: 'UPDATE');
      final r = await s.call('POST', '/api/billing/invoices/$id/payments',
          token: s.admin, body: {'amount': 400, 'method': 'cash'});
      expect(r.statusCode, 409);
      expect(s.count('SELECT COUNT(*) FROM payments;'), 0);
    });

    test('a cancel whose audit line fails leaves the invoice open', () async {
      final id = await invoice();
      s.failNext('billing_audit');
      final r = await s.call('POST', '/api/billing/invoices/$id/cancel', token: s.admin, body: {'reason': 'dup'});
      expect(r.statusCode, 409);
      final inv = s.appDb.db.select('SELECT status, cancel_reason FROM invoices WHERE id = ?;', [id]).first;
      expect([inv['status'], inv['cancel_reason']], ['unpaid', null]);
    });

    test('creating an invoice is still all-or-nothing', () async {
      await s.addPatient('P1');
      s.failNext('billing_audit');
      final r = await s.call('POST', '/api/billing/invoices', token: s.admin, body: {
        'pid': 'P1',
        'items': [
          {'description': 'Room', 'qty': 1, 'unitPrice': 1000}
        ],
      });
      expect(r.statusCode, 409);
      expect(s.count('SELECT COUNT(*) FROM invoices;'), 0);
      expect(s.count('SELECT COUNT(*) FROM invoice_items;'), 0);
    });

    test('payments and cancel still work normally', () async {
      final id = await invoice();
      final paid = await s.json(await s.call('POST', '/api/billing/invoices/$id/payments',
          token: s.admin, body: {'amount': 1000, 'method': 'cash'}));
      expect(paid['status'], 'paid');
      expect(s.count("SELECT COUNT(*) FROM billing_audit WHERE action = 'Payment';"), 1);
    });
  });

  test('a discharge whose task closing fails changes nothing', () async {
    await s.addPatient('P1');
    await s.call('POST', '/api/tasks', token: s.admin, body: {'pid': 'P1', 'type': 'note', 'text': 'check'});
    s.failNext('nurse_tasks', op: 'UPDATE');
    final r = await s.call('POST', '/api/patients/P1/discharge', token: s.admin);
    expect(r.statusCode, 409);
    final p = s.appDb.db.select('SELECT discharged, in_surgery, time_out FROM patients;').first;
    expect([p['discharged'], p['in_surgery'], p['time_out']], [0, 1, null]);
    expect(s.count("SELECT COUNT(*) FROM patient_movements WHERE action = 'Discharged';"), 0);
    expect(s.count("SELECT COUNT(*) FROM nurse_tasks WHERE status = 'open';"), 1);

    // Without the fault it goes through and closes the task.
    s.appDb.db.execute('DROP TRIGGER fail_nurse_tasks_update;');
    expect((await s.call('POST', '/api/patients/P1/discharge', token: s.admin)).statusCode, 200);
    expect(s.count("SELECT COUNT(*) FROM nurse_tasks WHERE status = 'closed';"), 1);
  });

  group('operating room', () {
    Future<int> booking() async {
      await s.addPatient('P1');
      // Off the Surgery board until the booking starts.
      await s.call('POST', '/api/patients/P1/finish-surgery', token: s.admin);
      final room = await s.json(await s.call('POST', '/api/or/rooms', token: s.admin, body: {'name': 'OR 1'}));
      final start = DateTime.now().add(const Duration(hours: 1));
      final r = await s.call('POST', '/api/or/bookings', token: s.admin, body: {
        'roomId': room['id'],
        'pid': 'P1',
        'surgeon': 'Dr Karim',
        'startAt': start.toIso8601String(),
        'endAt': start.add(const Duration(hours: 1)).toIso8601String(),
      });
      expect(r.statusCode, 201);
      return (await s.json(r))['id'] as int;
    }

    String status(int id) =>
        s.appDb.db.select('SELECT status FROM or_bookings WHERE id = ?;', [id]).first['status'] as String;
    int inSurgery() => s.appDb.db.select('SELECT in_surgery FROM patients;').first['in_surgery'] as int;

    test('a start whose history line fails leaves the booking scheduled', () async {
      final id = await booking();
      s.failNext('patient_movements', when: "NEW.action = 'Surgery started'");
      final r = await s.call('POST', '/api/or/bookings/$id/start', token: s.admin);
      expect(r.statusCode, 409);
      expect([status(id), inSurgery()], ['scheduled', 0]);
    });

    test('a finish whose booking update fails leaves the patient in surgery', () async {
      final id = await booking();
      expect((await s.call('POST', '/api/or/bookings/$id/start', token: s.admin)).statusCode, 200);
      s.failNext('or_bookings', op: 'UPDATE');
      final r = await s.call('POST', '/api/or/bookings/$id/finish', token: s.admin);
      expect(r.statusCode, 409);
      expect([status(id), inSurgery()], ['in_progress', 1]);
      expect(s.count("SELECT COUNT(*) FROM patient_movements WHERE action = 'Surgery finished';"), 1,
          reason: 'only the earlier finish-surgery from setup');

      // Same for "Finish surgery" on the Surgery board.
      final board = await s.call('POST', '/api/patients/P1/finish-surgery', token: s.admin);
      expect(board.statusCode, 409);
      expect([status(id), inSurgery()], ['in_progress', 1]);
    });
  });

  test('a multi-test lab order whose second test fails orders nothing', () async {
    await s.addPatient('P1');
    final ids = <int>[];
    for (final name in ['CBC', 'Glucose', 'Urea']) {
      ids.add((await s.json(await s.call('POST', '/api/lab/tests', token: s.admin, body: {'name': name})))['id'] as int);
    }
    s.failNext('lab_orders', when: "NEW.test_name = 'Glucose'");
    final r = await s.call('POST', '/api/lab/orders', token: s.admin, body: {'pid': 'P1', 'testIds': ids});
    expect(r.statusCode, 409);
    expect(s.count('SELECT COUNT(*) FROM lab_orders;'), 0);

    s.appDb.db.execute('DROP TRIGGER fail_lab_orders_insert;');
    final ok = await s.call('POST', '/api/lab/orders', token: s.admin, body: {'pid': 'P1', 'testIds': ids});
    expect(ok.statusCode, 201);
    expect((await s.json(ok) as List).length, 3);
  });
}
