import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'idem.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';

/// Nurse tasks and billing, end to end against an in-memory database.
void main() {
  late AppDatabase appDb;
  late Handler handler;
  late String admin;

  Future<Response> call(String method, String path, {String? token, Object? body}) =>
      Future.value(handler(Request(
        method,
        Uri.parse('http://localhost$path'),
        headers: {
          'content-type': 'application/json',
          ...idem(method),
          if (token != null) 'authorization': 'Bearer $token',
          'x-app-version': '1.17.0',
        },
        body: body == null ? null : jsonEncode(body),
      )));

  Future<dynamic> json(Response r) async => jsonDecode(await r.readAsString());

  Future<String> login(String user, String pass) async {
    final r = await call('POST', '/api/login', body: {'username': user, 'password': pass});
    expect(r.statusCode, 200, reason: 'login $user');
    final token = (await json(r))['token'] as String;
    // 1.30.0: step-up right away (these tests reset passwords, delete
    // users and refund); security_test.dart checks the gate itself.
    final up = await call('POST', '/api/security/step-up', token: token, body: {'password': pass});
    expect(up.statusCode, 200, reason: 'step-up $user');
    return token;
  }

  Future<String> makeUser(String name, String role) async {
    final r = await call('POST', '/api/users',
        token: admin, body: {'username': name, 'password': 'pw12', 'role': role});
    expect(r.statusCode, 201, reason: 'create $name ($role)');
    return login(name, 'pw12');
  }

  Future<void> addPatient(String pid, {String room = '12', String floor = '3'}) async {
    expect((await call('POST', '/api/patients',
                token: admin, body: {'pid': pid, 'pName': 'Patient $pid'}))
            .statusCode,
        201);
    await call('POST', '/api/patients/$pid/assign-floor',
        token: admin, body: {'roomNumber': room, 'floor': floor});
  }

  setUpAll(() => Passwords.iterations = 1000);

  setUp(() async {
    appDb = AppDatabase.open(path: ':memory:');
    appDb.putSetting('sec_passwordMinLength', '1');
    handler = buildHandler(appDb, SessionStore(appDb.db), logging: false);
    appDb.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.hash('admin-pw')]);
    admin = await login('admin', 'admin-pw');
  });

  tearDown(() => appDb.close());

  group('roles', () {
    test('Billing is a valid role on new databases', () async {
      await makeUser('cashier', 'Billing');
    });

    test('an old database gets the Billing role without losing users or sessions', () async {
      final dir = await Directory.systemTemp.createTemp('hospital_roles_');
      final path = '${dir.path}/old.db';
      final old = sqlite3.open(path);
      old.execute('''
        CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE,
          password_hash TEXT NOT NULL,
          role TEXT NOT NULL CHECK (role IN ('Admin', 'Reception', 'Nurse', 'Doctor', 'Member')),
          created_at TEXT NOT NULL DEFAULT (datetime('now')));
      ''');
      old.execute("INSERT INTO users (username, password_hash, role) VALUES ('boss', ?, 'Admin');",
          [Passwords.legacyHash('boss-pw')]);
      old.execute("INSERT INTO users (username, password_hash, role) VALUES ('nina', ?, 'Nurse');",
          [Passwords.legacyHash('x')]);
      old.close();

      final db = AppDatabase.open(path: path);
      final h = buildHandler(db, SessionStore(db.db), logging: false);
      final users = db.db.select('SELECT username, role FROM users ORDER BY id;');
      expect(users.map((r) => '${r['username']}:${r['role']}'), ['boss:Admin', 'nina:Nurse']);

      final login = await h(Request('POST', Uri.parse('http://localhost/api/login'),
          body: jsonEncode({'username': 'boss', 'password': 'boss-pw'})));
      final token = (jsonDecode(await login.readAsString()) as Map)['token'];
      // 1.30.0: a new account needs the password again (step-up).
      await h(Request('POST', Uri.parse('http://localhost/api/security/step-up'),
          headers: {'authorization': 'Bearer $token'}, body: jsonEncode({'password': 'boss-pw'})));
      final r = await h(Request('POST', Uri.parse('http://localhost/api/users'),
          headers: {'authorization': 'Bearer $token'},
          body: jsonEncode({'username': 'cash', 'password': 'pw-billing-1', 'role': 'Billing'})));
      expect(r.statusCode, 201);
      // Opening it again doesn't rebuild anything.
      db.close();
      AppDatabase.open(path: path).close();
      await dir.delete(recursive: true);
    });
  });

  test('an older payments table is upgraded without losing payments', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_payments_');
    final path = '${dir.path}/old.db';
    final first = AppDatabase.open(path: path);
    first.db.execute('DROP TABLE payments;');
    first.db.execute('''CREATE TABLE payments (id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL, amount INTEGER NOT NULL CHECK (amount > 0),
        method TEXT NOT NULL CHECK (method IN ('cash', 'card')), note TEXT,
        received_by TEXT NOT NULL, received_at TEXT NOT NULL DEFAULT (datetime('now')));''');
    first.db.execute("INSERT INTO invoices (number, pid, created_by) VALUES ('INV-1', 'P1', 'x');");
    first.db.execute("INSERT INTO payments (invoice_id, amount, method, received_by) VALUES (1, 500, 'card', 'x');");
    first.close();

    final db = AppDatabase.open(path: path);
    final row = db.db.select('SELECT amount, method, payer FROM payments;').single;
    expect([row['amount'], row['method'], row['payer']], [500, 'card', 'patient']);
    db.db.execute("INSERT INTO payments (invoice_id, amount, method, payer, received_by) VALUES (1, 1, 'transfer', 'insurance', 'x');");
    db.close();
    await dir.delete(recursive: true);
  });

  group('nurse tasks', () {
    test('doctor writes a note, nurse sees it by room and ticks it off', () async {
      await addPatient('P1', room: '7', floor: '2');
      final doc = await makeUser('doc', 'Doctor');
      final nurse = await makeUser('nina', 'Nurse');

      final r = await call('POST', '/api/tasks',
          token: doc, body: {'pid': 'P1', 'type': 'note', 'text': 'Keep NPO until 6pm'});
      expect(r.statusCode, 201);
      final note = await json(r);
      expect(note['createdBy'], 'doc');
      expect(note['createdByRole'], 'Doctor');

      final list = await json(await call('GET', '/api/tasks', token: nurse)) as List;
      expect(list.single['text'], 'Keep NPO until 6pm');
      expect(list.single['roomNumber'], '7');
      expect(list.single['floor'], '2');
      expect(list.single['patientName'], 'Patient P1');

      // Doctors write notes; nurses (and Admin) complete them.
      expect((await call('POST', '/api/tasks/${note['id']}/done', token: doc)).statusCode, 403);
      final done = await json(await call('POST', '/api/tasks/${note['id']}/done', token: nurse));
      expect(done['done']['status'], 'done');
      expect(done['done']['doneBy'], 'nina');
      expect(done['next'], isNull);
      expect(await json(await call('GET', '/api/tasks', token: nurse)), isEmpty);
      // …but it stays in the patient's history.
      final history =
          await json(await call('GET', '/api/tasks?pid=P1&status=all', token: doc)) as List;
      expect(history.single['status'], 'done');
    });

    test('overdue and due-soon flags', () async {
      await addPatient('P1');
      final now = DateTime.now().toUtc();
      Future<Map> add(Duration offset) async => await json(await call('POST', '/api/tasks',
          token: admin,
          body: {
            'pid': 'P1',
            'type': 'vitals',
            'text': 'BP',
            'dueAt': now.add(offset).toIso8601String(),
          })) as Map;
      final late = await add(const Duration(minutes: -5));
      final soon = await add(const Duration(minutes: 10));
      final later = await add(const Duration(hours: 3));
      expect([late['overdue'], late['dueSoon']], [true, false]);
      expect([soon['overdue'], soon['dueSoon']], [false, true]);
      expect([later['overdue'], later['dueSoon']], [false, false]);

      // Most urgent first.
      final list = await json(await call('GET', '/api/tasks', token: admin)) as List;
      expect(list.map((t) => t['id']), [late['id'], soon['id'], later['id']]);
    });

    test('repeating medication schedules the next dose on the same rhythm', () async {
      await addPatient('P1');
      final nurse = await makeUser('nina', 'Nurse');
      // Due 9 hours ago, every 4 hours: slots at -5h and -1h were also
      // missed, so the next one is 3 hours from now.
      final due = DateTime.now().toUtc().subtract(const Duration(hours: 9));
      final t = await json(await call('POST', '/api/tasks', token: nurse, body: {
        'pid': 'P1',
        'type': 'medication',
        'text': 'Paracetamol 1g IV',
        'dueAt': due.toIso8601String(),
        'repeatHours': 4,
      }));
      final r = await json(await call('POST', '/api/tasks/${t['id']}/done', token: nurse));
      final next = r['next'] as Map;
      expect(next['text'], 'Paracetamol 1g IV');
      expect(next['repeatHours'], 4);
      expect(next['status'], 'open');
      final nextDue = DateTime.parse('${next['dueAt']}Z');
      final expected = due.add(const Duration(hours: 12));
      expect(nextDue.difference(expected).inSeconds.abs(), lessThanOrEqualTo(1));
    });

    test('validation and permissions', () async {
      await addPatient('P1');
      final rec = await makeUser('rec', 'Reception');
      final billing = await makeUser('cash', 'Billing');
      final nurse = await makeUser('nina', 'Nurse');
      final nurse2 = await makeUser('nora', 'Nurse');

      expect((await call('GET', '/api/tasks', token: rec)).statusCode, 403);
      expect((await call('GET', '/api/tasks', token: billing)).statusCode, 403);
      expect((await call('POST', '/api/tasks', token: nurse,
              body: {'pid': 'P1', 'type': 'party', 'text': 'x'})).statusCode, 400);
      expect((await call('POST', '/api/tasks', token: nurse,
              body: {'pid': 'P1', 'type': 'note', 'text': ' '})).statusCode, 400);
      expect((await call('POST', '/api/tasks', token: nurse,
              body: {'pid': 'P1', 'type': 'note', 'text': 'x', 'repeatHours': 4})).statusCode, 400);
      expect((await call('POST', '/api/tasks', token: nurse,
              body: {'pid': 'NOPE', 'type': 'note', 'text': 'x'})).statusCode, 404);

      final t = await json(await call('POST', '/api/tasks',
          token: nurse, body: {'pid': 'P1', 'type': 'note', 'text': 'mine'}));
      // Only the author (or Admin) can cancel.
      expect((await call('DELETE', '/api/tasks/${t['id']}', token: nurse2)).statusCode, 403);
      final cancelled = await json(await call('DELETE', '/api/tasks/${t['id']}', token: nurse));
      expect(cancelled['status'], 'cancelled');
      expect((await call('POST', '/api/tasks/${t['id']}/done', token: nurse)).statusCode, 400);
    });

    test('discharge closes open tasks and blocks new ones', () async {
      await addPatient('P1');
      await call('POST', '/api/tasks',
          token: admin, body: {'pid': 'P1', 'type': 'vitals', 'text': 'BP', 'repeatHours': 6});
      await call('POST', '/api/patients/P1/discharge', token: admin);

      expect(await json(await call('GET', '/api/tasks', token: admin)), isEmpty);
      final all = await json(await call('GET', '/api/tasks?pid=P1&status=all', token: admin)) as List;
      expect(all.single['status'], 'closed');
      expect(all.single['closedReason'], 'discharged');
      expect((await call('POST', '/api/tasks',
              token: admin, body: {'pid': 'P1', 'type': 'note', 'text': 'x'})).statusCode, 400);
    });
  });

  group('billing', () {
    // 1.17.0: Billing's price changes wait for Admin; approved here.
    Future<Response> approved(Future<Response> asked) async {
      final r = await asked;
      if (r.statusCode != 202) return r;
      final id = ((await json(r)) as Map)['change']['id'];
      final d = await call('POST', '/api/changes/$id/decide', token: admin, body: {'decision': 'approve'});
      final body = (await json(d)) as Map;
      expect(d.statusCode, 200, reason: '$body');
      return Response(body['resultStatus'] as int, body: jsonEncode(body['result']));
    }

    Future<Map> createInvoice(String token, Map body) async {
      final r = await call('POST', '/api/billing/invoices', token: token, body: body);
      final data = await json(r) as Map;
      expect(r.statusCode, 201, reason: '$data');
      return data;
    }

    test('only Billing and Admin can use billing', () async {
      await addPatient('P1');
      for (final role in ['Nurse', 'Doctor', 'Reception']) {
        final t = await makeUser('u$role', role);
        expect((await call('GET', '/api/billing/invoices', token: t)).statusCode, 403, reason: role);
        expect((await call('GET', '/api/billing/services', token: t)).statusCode, 403, reason: role);
        expect((await call('POST', '/api/billing/invoices', token: t, body: {
          'pid': 'P1',
          'items': [{'description': 'x', 'qty': 1, 'unitPrice': 1}],
        })).statusCode, 403, reason: role);
      }
      final cashier = await makeUser('cash', 'Billing');
      expect((await call('GET', '/api/billing/invoices', token: cashier)).statusCode, 200);
      // Billing can look patients up…
      expect((await call('GET', '/api/patients?q=P1', token: cashier)).statusCode, 200);
      // …but not change medical data or see nurse tasks.
      expect((await call('POST', '/api/patients', token: cashier, body: {'pid': 'X'})).statusCode, 403);
      expect((await call('POST', '/api/patients/P1/discharge', token: cashier)).statusCode, 403);
      expect((await call('GET', '/api/tasks', token: cashier)).statusCode, 403);
    });

    test('price list: add, change, disable — all audited', () async {
      final cashier = await makeUser('cash', 'Billing');
      final s = await json(await approved(call('POST', '/api/billing/services',
          token: cashier, body: {'name': 'Room per night', 'price': 50000})));
      expect(s['price'], 50000);
      expect((await call('POST', '/api/billing/services',
              token: cashier, body: {'name': 'Bad', 'price': -1})).statusCode, 400);
      expect((await call('POST', '/api/billing/services',
              token: cashier, body: {'name': 'Bad', 'price': 1.5})).statusCode, 400);

      await approved(call('PUT', '/api/billing/services/${s['id']}', token: cashier, body: {'price': 60000}));
      await call('PUT', '/api/billing/services/${s['id']}', token: admin, body: {'active': false});
      expect(await json(await call('GET', '/api/billing/services', token: cashier)), isEmpty);
      final all = await json(
          await call('GET', '/api/billing/services?includeInactive=true', token: cashier)) as List;
      expect(all.single['price'], 60000);

      final audit = await json(await call('GET', '/api/billing/audit', token: admin)) as List;
      final prices = [for (final a in audit) if ('${a['action']}'.startsWith('Price')) a];
      expect(prices.map((a) => a['action']), ['Price changed', 'Price changed', 'Price added']);
      expect(prices[1]['details'], contains('50000 → 60000'));
      expect(audit.where((a) => a['action'] == 'Change approved'), hasLength(2));
    });

    test('invoice totals, numbering, partial and full payment', () async {
      await addPatient('P1');
      final cashier = await makeUser('cash', 'Billing');
      final room = await json(await approved(call('POST', '/api/billing/services',
          token: cashier, body: {'name': 'Room per night', 'price': 50000})));

      final inv = await createInvoice(cashier, {
        'pid': 'P1',
        'items': [
          {'serviceId': room['id'], 'qty': 3}, // price + name from the list
          {'description': 'Cataract surgery', 'qty': 1, 'unitPrice': 750000},
          {'serviceId': room['id'], 'description': 'ICU night', 'qty': 1, 'unitPrice': 120000},
        ],
        'discount': 20000,
        'discountReason': 'Agreed with the family',
        // A wrong total from the client is ignored — the server computes it.
        'total': 1,
      });
      final year = DateTime.now().year;
      expect(inv['number'], 'INV-$year-0001');
      expect(inv['patientName'], 'Patient P1');
      expect((inv['items'] as List).map((i) => i['description']),
          ['Room per night', 'Cataract surgery', 'ICU night']);
      expect((inv['items'] as List).map((i) => i['lineTotal']), [150000, 750000, 120000]);
      expect(inv['subtotal'], 1020000);
      expect(inv['discount'], 20000);
      expect(inv['total'], 1000000);
      expect(inv['balance'], 1000000);
      expect(inv['status'], 'unpaid');

      final second = await createInvoice(cashier, {
        'pid': 'P1',
        'items': [{'description': 'Lab', 'qty': 2, 'unitPrice': 15000}],
      });
      expect(second['number'], 'INV-$year-0002');

      final id = inv['id'];
      var r = await call('POST', '/api/billing/invoices/$id/payments',
          token: cashier, body: {'amount': 400000, 'method': 'cash'});
      expect(r.statusCode, 201);
      var d = await json(r);
      expect([d['paid'], d['balance'], d['status']], [400000, 600000, 'partial']);

      // Overpaying, bad methods and fractions are refused.
      for (final bad in [
        {'amount': 600001, 'method': 'card'},
        {'amount': 1000, 'method': 'cheque'},
        {'amount': 0, 'method': 'cash'},
        {'amount': 10.5, 'method': 'cash'},
      ]) {
        expect((await call('POST', '/api/billing/invoices/$id/payments', token: cashier, body: bad))
            .statusCode, 400, reason: '$bad');
      }

      // Once money has been taken the invoice can't be edited or cancelled.
      expect((await call('PUT', '/api/billing/invoices/$id', token: cashier, body: {
        'items': [{'description': 'x', 'qty': 1, 'unitPrice': 1}],
      })).statusCode, 400);
      expect((await call('POST', '/api/billing/invoices/$id/cancel',
              token: cashier, body: {'reason': 'oops'})).statusCode, 400);

      d = await json(await call('POST', '/api/billing/invoices/$id/payments',
          token: admin, body: {'amount': 600000, 'method': 'card', 'note': 'Visa'}));
      expect([d['paid'], d['balance'], d['status']], [1000000, 0, 'paid']);
      expect((d['payments'] as List).map((p) => '${p['method']}:${p['receivedBy']}'),
          ['cash:cash', 'card:admin']);
      expect((d['history'] as List).map((h) => h['action']), ['Payment', 'Payment', 'Discount', 'Created']);
    });

    test('editing recalculates; discount cannot exceed subtotal', () async {
      await addPatient('P1');
      expect((await call('POST', '/api/billing/invoices', token: admin, body: {
        'pid': 'P1',
        'items': [{'description': 'Lab', 'qty': 1, 'unitPrice': 1000}],
        'discount': 1001,
        'discountReason': 'Agreed with the family',
      })).statusCode, 400);
      expect((await call('POST', '/api/billing/invoices', token: admin,
              body: {'pid': 'P1', 'items': []})).statusCode, 400);
      expect((await call('POST', '/api/billing/invoices', token: admin, body: {
        'pid': 'NOPE',
        'items': [{'description': 'Lab', 'qty': 1, 'unitPrice': 1}],
      })).statusCode, 404);

      final inv = await createInvoice(admin, {
        'pid': 'P1',
        'items': [{'description': 'Lab', 'qty': 1, 'unitPrice': 1000}],
      });
      final r = await call('PUT', '/api/billing/invoices/${inv['id']}', token: admin, body: {
        'items': [
          {'description': 'Lab', 'qty': 2, 'unitPrice': 1000},
          {'description': 'X-ray', 'qty': 1, 'unitPrice': 5000},
        ],
        'discount': 500,
        'discountReason': 'Agreed with the family',
        'notes': 'Family discount',
      });
      final d = await json(r);
      expect([d['subtotal'], d['discount'], d['total'], d['notes']], [7000, 500, 6500, 'Family discount']);
      expect((d['history'] as List).map((h) => h['details']), containsAll(['total 1000 → 6500', '500 · Agreed with the family']));
    });

    test('cancel needs a reason; cancelled invoices accept nothing', () async {
      await addPatient('P1');
      final inv = await createInvoice(admin, {
        'pid': 'P1',
        'items': [{'description': 'Lab', 'qty': 1, 'unitPrice': 1000}],
      });
      final id = inv['id'];
      expect((await call('POST', '/api/billing/invoices/$id/cancel', token: admin, body: {}))
          .statusCode, 400);
      final d = await json(await call('POST', '/api/billing/invoices/$id/cancel',
          token: admin, body: {'reason': 'Duplicate'}));
      expect([d['status'], d['cancelReason'], d['cancelledBy']], ['cancelled', 'Duplicate', 'admin']);
      expect((await call('POST', '/api/billing/invoices/$id/payments',
              token: admin, body: {'amount': 1, 'method': 'cash'})).statusCode, 400);
    });

    test('report: invoiced, paid, outstanding and by method for a date range', () async {
      await addPatient('P1');
      Future<Map> inv(int price) => createInvoice(admin, {
            'pid': 'P1',
            'items': [{'description': 'Item $price', 'qty': 1, 'unitPrice': price}],
          });
      final a = await inv(100000);
      final b = await inv(50000);
      final c = await inv(30000);
      await call('POST', '/api/billing/invoices/${a['id']}/payments',
          token: admin, body: {'amount': 100000, 'method': 'cash'});
      await call('POST', '/api/billing/invoices/${b['id']}/payments',
          token: admin, body: {'amount': 20000, 'method': 'card'});
      await call('POST', '/api/billing/invoices/${c['id']}/cancel',
          token: admin, body: {'reason': 'Error'});

      final today = DateTime.now();
      final from = DateTime(today.year, today.month, today.day).toIso8601String();
      final to = DateTime(today.year, today.month, today.day + 1).toIso8601String();
      final r = await json(await call('GET',
          '/api/billing/report?from=${Uri.encodeQueryComponent(from)}&to=${Uri.encodeQueryComponent(to)}',
          token: admin));
      expect(r['invoiceCount'], 2);
      expect(r['cancelledCount'], 1);
      expect(r['invoiced'], 150000);
      expect(r['paid'], 120000);
      expect(r['outstanding'], 30000);
      expect(r['byMethod'], {'cash': 100000, 'card': 20000, 'transfer': 0});
      expect((r['byItem'] as List).first['label'], 'Item 100000');

      // A range with nothing in it.
      final empty = await json(await call('GET', '/api/billing/report?to=2000-01-01', token: admin));
      expect([empty['invoiced'], empty['paid'], empty['outstanding']], [0, 0, 0]);

      final cashier = await makeUser('cash', 'Billing');
      expect((await call('GET', '/api/billing/report', token: cashier)).statusCode, 200);
    });

    test('insurance: shares, separate balances and payments, report by insurer', () async {
      await addPatient('P1');
      final cashier = await makeUser('cash', 'Billing');
      final ins = await json(await call('POST', '/api/billing/insurers', token: cashier, body: {'name': 'Iraq Health'}));

      // Total 1,000,000: insurer covers 800,000, patient 200,000.
      final inv = await createInvoice(cashier, {
        'pid': 'P1',
        'items': [{'description': 'Surgery', 'unitPrice': 1000000}],
        'insuranceCompanyId': ins['id'],
        'policyNumber': 'POL-77',
        'insuranceShare': 800000,
      });
      expect([inv['insuranceCompanyName'], inv['policyNumber'], inv['insuranceShare'], inv['patientShare']],
          ['Iraq Health', 'POL-77', 800000, 200000]);

      Future<Response> pay(int amount, String payer, [String method = 'cash']) => call(
          'POST', '/api/billing/invoices/${inv['id']}/payments',
          token: cashier, body: {'amount': amount, 'method': method, 'payer': payer});

      // The patient can't pay more than their own share.
      final over = await json(await pay(200001, 'patient'));
      expect([over['code'], over['params']['balance']], ['amount_over_balance', 200000]);
      var d = await json(await pay(200000, 'patient'));
      expect([d['patientBalance'], d['insuranceBalance'], d['status']], [0, 800000, 'partial']);
      d = await json(await pay(500000, 'insurance', 'transfer'));
      expect([d['insurancePaid'], d['insuranceBalance'], d['payments'].last['payer']], [500000, 300000, 'insurance']);

      final r = await json(await call('GET', '/api/billing/report', token: cashier));
      expect(r['insurance'], {'billed': 800000, 'paid': 500000, 'outstanding': 300000});
      expect(r['patients'], {'billed': 200000, 'paid': 200000, 'outstanding': 0});
      expect(r['byInsurer'].single['label'], 'Iraq Health');
      expect(r['byInsurer'].single['outstanding'], 300000);
      expect(r['byMethod']['transfer'], 500000);

      d = await json(await pay(300000, 'insurance', 'transfer'));
      expect(d['status'], 'paid');
    });

    test('insurance validation', () async {
      await addPatient('P1');
      final ins = await json(await call('POST', '/api/billing/insurers', token: admin, body: {'name': 'X'}));
      Future<String?> code(Map<String, Object?> extra) async => (await json(await call('POST',
          '/api/billing/invoices', token: admin, body: {
        'pid': 'P1',
        'items': [{'description': 'Lab', 'unitPrice': 1000}],
        ...extra,
      })))['code'] as String?;
      expect(await code({'insuranceShare': 500}), 'insurer_required');
      expect(await code({'insuranceCompanyId': ins['id'], 'insuranceShare': 1001}), 'insurance_share_too_high');
      expect(await code({'insuranceCompanyId': 999, 'insuranceShare': 1}), 'insurer_not_found');
      // A discount that brings the total below the insurer's share caps it.
      final inv = await createInvoice(admin, {
        'pid': 'P1',
        'items': [{'description': 'Lab', 'unitPrice': 1000}],
        'insuranceCompanyId': ins['id'],
        'insuranceShare': 1000,
      });
      final r = await call('PUT', '/api/billing/invoices/${inv['id']}', token: admin, body: {
        'items': [{'description': 'Lab', 'unitPrice': 1000}],
        'discount': 300,
        'discountReason': 'Agreed with the family',
        'insuranceCompanyId': ins['id'],
        'insuranceShare': 1000,
      });
      expect((await json(r))['code'], 'insurance_share_too_high');
    });

    test('currency is part of the hospital profile (IQD by default)', () async {
      var b = await json(await call('GET', '/api/settings/branding'));
      expect([b['currency'], b['currencyDecimals']], ['IQD', 0]);
      final r = await call('PUT', '/api/settings/branding',
          token: admin, body: {'currency': 'USD', 'currencyDecimals': 2});
      expect(r.statusCode, 200);
      b = await json(await call('GET', '/api/settings/branding'));
      expect([b['currency'], b['currencyDecimals']], ['USD', 2]);
      expect((await call('PUT', '/api/settings/branding',
              token: admin, body: {'currencyDecimals': 5})).statusCode, 400);
    });
  });
}
