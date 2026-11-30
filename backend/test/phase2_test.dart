import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/retention.dart';

import 'helpers.dart';

/// 1.7.0: patients sync, paging instead of silent caps, data retention,
/// password checks off the main thread, all-or-nothing registration,
/// room assignment and hiding, and the missed-doses report.
void main() {
  late TestServer s;
  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  Future<Map<String, dynamic>> sync([int? since]) async {
    final r = await s.call('GET', '/api/patients/sync${since == null ? '' : '?since=$since'}', token: s.admin);
    expect(r.statusCode, 200);
    return (await s.json(r) as Map).cast<String, dynamic>();
  }

  List<String> pids(Map<String, dynamic> sync) => [for (final p in sync['patients'] as List) p['pid'] as String];

  group('patients sync', () {
    test('first load: only patients in the hospital now', () async {
      await s.addPatient('A1');
      await s.addPatient('A2');
      await s.addPatient('D1');
      await s.addPatient('H1');
      await s.call('POST', '/api/patients/D1/discharge', token: s.admin);
      await s.call('DELETE', '/api/patients/H1', token: s.admin);

      final first = await sync();
      expect(first['full'], isTrue);
      expect(pids(first)..sort(), ['A1', 'A2']);
      expect(first['removed'], isEmpty);
      expect(first['cursor'], isA<int>());
    });

    test('later refreshes carry only what changed, and who left', () async {
      await s.addPatient('A1');
      await s.addPatient('A2');
      await s.addPatient('A3');
      final first = await sync();

      // Nothing changed: nothing comes back.
      final quiet = await sync(first['cursor'] as int);
      expect(quiet['full'], isFalse);
      expect(quiet['patients'], isEmpty);
      expect(quiet['removed'], isEmpty);
      expect(quiet['cursor'], first['cursor']);

      await s.call('POST', '/api/patients/A1/assign-floor',
          token: s.admin, body: {'roomNumber': '12', 'floor': '3'});
      await s.call('POST', '/api/patients/A2/discharge', token: s.admin);
      await s.call('DELETE', '/api/patients/A3', token: s.admin);
      await s.addPatient('A4');

      final next = await sync(first['cursor'] as int);
      expect(next['full'], isFalse);
      expect(pids(next)..sort(), ['A1', 'A4']);
      expect((next['patients'] as List).firstWhere((p) => p['pid'] == 'A1')['roomNumber'], '12');
      expect((next['removed'] as List)..sort(), ['A2', 'A3']);
      expect(next['cursor'] as int, greaterThan(first['cursor'] as int));
    });

    test('a new invoice or an issued document changes the patient in the next refresh', () async {
      await s.addPatient('B1');
      await s.addPatient('B2');
      final first = await sync();

      final inv = await s.call('POST', '/api/billing/invoices', token: s.admin, body: {
        'pid': 'B1',
        'items': [
          {'description': 'Room', 'qty': 1, 'unitPrice': 5000}
        ],
      });
      expect(inv.statusCode, 201);
      final afterInvoice = await sync(first['cursor'] as int);
      expect(pids(afterInvoice), ['B1']);
      expect((afterInvoice['patients'] as List).single['unpaid'], isTrue);

      s.appDb.db.execute(
          "INSERT INTO patient_documents (pid, type, language, content, created_by, status) VALUES ('B2', 'medical_report', 'ar', '{}', 'admin', 'issued');");
      final afterDoc = await sync(afterInvoice['cursor'] as int);
      expect(pids(afterDoc), ['B2']);
      expect((afterDoc['patients'] as List).single['hasDocuments'], isTrue);
    });

    test('a cursor the server never gave (database restored) gets a full answer', () async {
      await s.addPatient('C1');
      final r = await sync(999999);
      expect(r['full'], isTrue);
      expect(pids(r), ['C1']);
    });

    test('older apps keep the old list endpoint, unchanged', () async {
      await s.addPatient('E1');
      await s.addPatient('E2');
      await s.call('POST', '/api/patients/E2/discharge', token: s.admin);
      final r = await s.call('GET', '/api/patients', token: s.admin);
      expect([for (final p in await s.json(r) as List) p['pid']]..sort(), ['E1', 'E2']);
    });
  });

  group('All Patients search', () {
    Future<(List, int, bool)> search(String query) async {
      final r = await s.call('GET', '/api/patients/search?$query', token: s.admin);
      expect(r.statusCode, 200, reason: query);
      return (
        await s.json(r) as List,
        int.parse(r.headers['x-total-count']!),
        r.headers['x-has-more'] == '1',
      );
    }

    test('pages 50 at a time with a total and Load more', () async {
      for (var i = 0; i < 60; i++) {
        await s.addPatient('P${1000 + i}');
      }
      final (first, total, more) = await search('');
      expect(first, hasLength(50));
      expect(total, 60);
      expect(more, isTrue);
      expect(first.first['pid'], 'P1059'); // newest first

      final (second, _, more2) = await search('offset=50');
      expect(second, hasLength(10));
      expect(more2, isFalse);
      expect({...first.map((p) => p['pid']), ...second.map((p) => p['pid'])}, hasLength(60));
    });

    test('filters on the server: stay, text (name, ID, phone, doctor), room, sort', () async {
      await s.addPatient('S1', extra: {'pName': 'Zainab', 'phone': '0770111', 'doctorName': 'Karim'});
      await s.addPatient('S2', extra: {'pName': 'Ali', 'doctorName': 'Huda'});
      await s.addPatient('S3', extra: {'pName': 'Basim'});
      await s.call('POST', '/api/patients/S3/discharge', token: s.admin);
      await s.call('POST', '/api/patients/S2/assign-floor', token: s.admin, body: {'roomNumber': '4', 'floor': '1'});

      List<String> ids(List l) => [for (final p in l) p['pid'] as String];
      expect(ids((await search('')).$1)..sort(), ['S1', 'S2']); // active by default
      expect(ids((await search('stay=discharged')).$1), ['S3']);
      expect(ids((await search('stay=all')).$1)..sort(), ['S1', 'S2', 'S3']);
      expect(ids((await search('q=0770')).$1), ['S1']);
      expect(ids((await search('q=huda')).$1), ['S2']);
      expect(ids((await search('q=S3&stay=all')).$1), ['S3']);
      expect(ids((await search('room=assigned')).$1), ['S2']);
      expect(ids((await search('room=unassigned')).$1), ['S1']);
      expect(ids((await search('doctor=Karim')).$1), ['S1']);
      expect(ids((await search('stay=all&sort=nameAsc')).$1), ['S2', 'S3', 'S1']);

      final names = await s.call('GET', '/api/patients/doctor-names', token: s.admin);
      expect(await s.json(names), ['Huda', 'Karim']);
    });

    test('the overview counts come from the server, including today\'s discharges', () async {
      await s.addPatient('O1');
      await s.addPatient('O2');
      await s.call('POST', '/api/patients/O2/discharge', token: s.admin);
      final r = await s.json(await s.call('GET', '/api/dashboard/summary', token: s.admin)) as Map;
      expect(r['totalActive'], 1);
      expect(r['todayAdmissions'], 2);
      expect(r['todayDischarges'], 1);
      // Recent admissions, newest first, including those since discharged.
      expect([for (final p in r['recent'] as List) p['pid']], ['O2', 'O1']);
    });
  });

  group('paging instead of silent caps', () {
    test('login audit pages with a total; apps that send no limit get the old first page', () async {
      for (var i = 0; i < 5; i++) {
        s.appDb.db.execute("INSERT INTO login_audit (username, status) VALUES ('u$i', 'FAILED');");
      }
      final all = await s.call('GET', '/api/audit', token: s.admin);
      final allRows = await s.json(all) as List;
      expect(all.headers['x-has-more'], '0');
      final total = int.parse(all.headers['x-total-count']!);
      expect(allRows, hasLength(total));

      final page1 = await s.call('GET', '/api/audit?limit=2', token: s.admin);
      expect(await s.json(page1), hasLength(2));
      expect(page1.headers['x-has-more'], '1');
      final last = await s.call('GET', '/api/audit?limit=2&offset=${total - 1}', token: s.admin);
      expect(await s.json(last), hasLength(1));
      expect(last.headers['x-has-more'], '0');
    });

    test('every list that used to stop at a cap now pages', () async {
      await s.addPatient('L1');
      s.appDb.db.execute(
          "INSERT INTO whatsapp_log (pid, recipient_number, message, sent_by) VALUES ('L1', '1', 'a', 'admin'), ('L1', '2', 'b', 'admin');");
      s.appDb.db.execute(
          "INSERT INTO print_jobs (kind, pid, file_path, created_by) VALUES ('receipt', 'L1', 'x.pdf', 'admin'), ('receipt', 'L1', 'y.pdf', 'admin');");
      for (var i = 0; i < 2; i++) {
        await s.call('POST', '/api/tasks', token: s.admin, body: {'pid': 'L1', 'type': 'note', 'text': 'n$i'});
        await s.call('POST', '/api/billing/invoices', token: s.admin, body: {
          'pid': 'L1',
          'items': [
            {'description': 'X', 'qty': 1, 'unitPrice': 100}
          ],
        });
      }
      for (final path in [
        '/api/whatsapp/log',
        '/api/print/jobs',
        '/api/tasks',
        '/api/billing/invoices',
        '/api/billing/audit',
        '/api/lab/orders?status=all',
        '/api/or/bookings',
        '/api/appointments',
      ]) {
        final sep = path.contains('?') ? '&' : '?';
        final r = await s.call('GET', '$path${sep}limit=1', token: s.admin);
        expect(r.statusCode, 200, reason: path);
        expect(r.headers['x-total-count'], isNotNull, reason: path);
        final total = int.parse(r.headers['x-total-count']!);
        expect(r.headers['x-has-more'], total > 1 ? '1' : '0', reason: path);
        expect((await s.json(r) as List).length, total == 0 ? 0 : 1, reason: path);
      }
    });
  });

  group('retention', () {
    String daysAgo(int d) => DateTime.now().toUtc().subtract(Duration(days: d)).toIso8601String().replaceFirst('T', ' ').substring(0, 19);

    test('defaults: old logs go, movements and billing audit are kept forever', () async {
      await s.addPatient('R1');
      final db = s.appDb.db;
      db.execute('INSERT INTO login_audit (username, status, timestamp) VALUES (?, ?, ?), (?, ?, ?);',
          ['old', 'FAILED', daysAgo(400), 'new', 'FAILED', daysAgo(10)]);
      db.execute('INSERT INTO whatsapp_log (recipient_number, message, timestamp) VALUES (?, ?, ?), (?, ?, ?);',
          ['1', 'old', daysAgo(400), '2', 'new', daysAgo(10)]);
      db.execute('''
        INSERT INTO print_jobs (kind, file_path, created_by, status, created_at, finished_at) VALUES
          ('receipt', 'a.pdf', 'admin', 'printed', ?, ?),
          ('receipt', 'b.pdf', 'admin', 'failed', ?, ?),
          ('receipt', 'c.pdf', 'admin', 'queued', ?, NULL),
          ('receipt', 'd.pdf', 'admin', 'printed', ?, ?);
      ''', [daysAgo(100), daysAgo(100), daysAgo(95), daysAgo(95), daysAgo(200), daysAgo(5), daysAgo(5)]);
      db.execute("INSERT INTO sessions (token, user_id, last_seen) VALUES ('stale', 1, ?);", [daysAgo(8)]);
      db.execute("INSERT INTO patient_movements (pid, action, timestamp) VALUES ('R1', 'Old move', ?);", [daysAgo(4000)]);
      db.execute("INSERT INTO billing_audit (action, username, timestamp) VALUES ('old', 'admin', ?);", [daysAgo(4000)]);
      final patientsBefore = s.count('SELECT COUNT(*) FROM patients;');

      final deleted = Retention.run(db);
      expect(deleted['loginAudit'], 1);
      expect(deleted['whatsappLog'], 1);
      expect(deleted['printJobs'], 2); // finished ones only; the queued job stays
      expect(deleted['sessions'], 1);
      expect(deleted.containsKey('patientMovements'), isFalse);
      expect(deleted.containsKey('billingAudit'), isFalse);
      expect(s.count("SELECT COUNT(*) FROM print_jobs WHERE file_path IN ('c.pdf', 'd.pdf');"), 2);
      expect(s.count("SELECT COUNT(*) FROM patient_movements WHERE action = 'Old move';"), 1);
      expect(s.count("SELECT COUNT(*) FROM billing_audit WHERE action = 'old';"), 1);
      expect(s.count('SELECT COUNT(*) FROM patients;'), patientsBefore);
      expect(Retention.lastRun(db)!['deleted'], isA<Map>());
      expect(Retention.due(db), isFalse);
    });

    test('Admin settings: read, change (0 = forever), checked, and run in batches', () async {
      final get = await s.json(await s.call('GET', '/api/settings/retention', token: s.admin)) as Map;
      final rules = {for (final r in get['rules'] as List) r['key']: r['days']};
      expect(rules, {
        'sessions': 7,
        'loginAudit': 365,
        'whatsappLog': 365,
        'printJobs': 90,
        'patientMovements': 0,
        'billingAudit': 0,
        'notifications': 90, // 1.10.0
      });

      final bad = await s.call('PUT', '/api/settings/retention', token: s.admin, body: {'loginAudit': -1});
      expect(bad.statusCode, 400);
      expect((await s.json(bad))['code'], 'invalid_days');
      expect((await s.call('PUT', '/api/settings/retention', token: s.admin, body: {'nope': 3})).statusCode, 400);

      final put = await s.call('PUT', '/api/settings/retention',
          token: s.admin, body: {'patientMovements': 30, 'loginAudit': 0});
      expect(put.statusCode, 200);

      // 2,500 old movements: removed over several batches.
      final db = s.appDb.db;
      inTx() {
        db.execute('BEGIN;');
        for (var i = 0; i < 2500; i++) {
          db.execute("INSERT INTO patient_movements (pid, action, timestamp) VALUES ('X', 'm', ?);", [daysAgo(40)]);
        }
        db.execute('COMMIT;');
      }

      inTx();
      db.execute("INSERT INTO login_audit (username, status, timestamp) VALUES ('ancient', 'FAILED', ?);", [daysAgo(5000)]);
      final run = await s.call('POST', '/api/settings/retention/run', token: s.admin);
      expect(run.statusCode, 200);
      expect(((await s.json(run))['lastRun']['deleted'] as Map)['patientMovements'], 2500);
      expect(s.count("SELECT COUNT(*) FROM login_audit WHERE username = 'ancient';"), 1); // 0 = forever
    });

    test('only Admin', () async {
      final nurse = await s.makeUser('nurse1', 'Nurse');
      expect((await s.call('GET', '/api/settings/retention', token: nurse)).statusCode, 403);
      expect((await s.call('PUT', '/api/settings/retention', token: nurse, body: {'loginAudit': 1})).statusCode, 403);
      expect((await s.call('POST', '/api/settings/retention/run', token: nurse)).statusCode, 403);
    });
  });

  group('password checks', () {
    test('other requests are answered while a sign-in is being checked', () async {
      // A deliberately slow stored hash (many iterations) for one user.
      s.appDb.db.execute(
          "INSERT INTO users (username, password_hash, role) VALUES ('slow', ?, 'Nurse');",
          ['pbkdf2_sha256\$600000\$AAAAAAAAAAAAAAAAAAAAAA==\$${base64.encode(List.filled(32, 1))}']);
      var loginDone = false;
      final login = s
          .call('POST', '/api/login', body: {'username': 'slow', 'password': 'wrong'})
          .then((r) {
        loginDone = true;
        return r;
      });
      final health = await s.call('GET', '/api/health');
      expect(health.statusCode, 200);
      expect(loginDone, isFalse, reason: 'the health check had to wait for the password check');
      expect((await login).statusCode, 401);
      expect(loginDone, isTrue);
    });

    test('old hashes are still upgraded at sign-in, off the main thread', () async {
      s.appDb.db.execute("INSERT INTO users (username, password_hash, role) VALUES ('legacy', ?, 'Nurse');",
          [Passwords.legacyHash('pw-legacy')]);
      await s.login('legacy', 'pw-legacy');
      final stored = s.appDb.db.select("SELECT password_hash FROM users WHERE username = 'legacy';").first.values[0] as String;
      expect(stored, startsWith('pbkdf2_sha256\$${Passwords.iterations}\$'));
    });
  });

  group('all-or-nothing saves', () {
    final pdf = base64.encode(utf8.encode('%PDF-1.4 test paper'));

    int pdfFiles() {
      final dir = Directory(s.appDb.dataPath(['pdfs']));
      if (!dir.existsSync()) return 0;
      return dir.listSync(recursive: true).whereType<File>().length;
    }

    test('registration saves the patient, history, paper and WhatsApp log together', () async {
      final r = await s.call('POST', '/api/patients/register', token: s.admin, body: {
        'patient': {'pid': 'REG1', 'pName': 'New Patient'},
        'paper': {'pdf': pdf, 'print': true},
        'whatsapp': [
          {'recipientNumber': '0770', 'message': 'Registered'}
        ],
      });
      expect(r.statusCode, 201);
      final body = await s.json(r) as Map;
      expect(body['patient']['pid'], 'REG1');
      expect(body['paper']['jobId'], isA<int>());
      expect(body['paper']['archived'], startsWith('pdfs/'));
      expect(s.count("SELECT COUNT(*) FROM patient_movements WHERE pid = 'REG1' AND action = 'Registered';"), 1);
      expect(s.count("SELECT COUNT(*) FROM pdf_archive WHERE pid = 'REG1';"), 1);
      expect(s.count("SELECT COUNT(*) FROM print_jobs WHERE pid = 'REG1';"), 1);
      expect(s.count("SELECT COUNT(*) FROM whatsapp_log WHERE pid = 'REG1';"), 1);
      expect(pdfFiles(), 1);
    });

    for (final table in ['patient_movements', 'pdf_archive', 'print_jobs', 'whatsapp_log']) {
      test('registration keeps nothing if saving $table fails', () async {
        s.failNext(table);
        final r = await s.call('POST', '/api/patients/register', token: s.admin, body: {
          'patient': {'pid': 'REG2', 'pName': 'New Patient'},
          'paper': {'pdf': pdf, 'print': true},
          'whatsapp': [
            {'recipientNumber': '0770', 'message': 'Registered'}
          ],
        });
        expect(r.statusCode, 409);
        expect(s.count("SELECT COUNT(*) FROM patients WHERE pid = 'REG2';"), 0);
        expect(s.count("SELECT COUNT(*) FROM patient_movements WHERE pid = 'REG2';"), 0);
        expect(s.count("SELECT COUNT(*) FROM pdf_archive WHERE pid = 'REG2';"), 0);
        expect(s.count("SELECT COUNT(*) FROM print_jobs WHERE pid = 'REG2';"), 0);
        expect(s.count("SELECT COUNT(*) FROM whatsapp_log WHERE pid = 'REG2';"), 0);
        expect(pdfFiles(), 0, reason: 'the PDF file is removed again');
      });
    }

    test('registration checks its input like the plain create', () async {
      await s.addPatient('DUP');
      final dup = await s.call('POST', '/api/patients/register', token: s.admin, body: {
        'patient': {'pid': 'DUP'},
      });
      expect(dup.statusCode, 409);
      final notPdf = await s.call('POST', '/api/patients/register', token: s.admin, body: {
        'patient': {'pid': 'NP1'},
        'paper': {'pdf': base64.encode(utf8.encode('hello')), 'print': true},
      });
      expect(notPdf.statusCode, 400);
      expect(s.count("SELECT COUNT(*) FROM patients WHERE pid = 'NP1';"), 0);
      final nurse = await s.makeUser('n2', 'Nurse');
      expect((await s.call('POST', '/api/patients/register', token: nurse, body: {'patient': {'pid': 'X'}})).statusCode,
          403);
    });

    test('the plain create keeps nothing if its history line fails', () async {
      s.failNext('patient_movements');
      final r = await s.call('POST', '/api/patients', token: s.admin, body: {'pid': 'C9', 'pName': 'x'});
      expect(r.statusCode, 409);
      expect(s.count("SELECT COUNT(*) FROM patients WHERE pid = 'C9';"), 0);
    });

    test('room assignment is undone if its history line fails', () async {
      await s.addPatient('RM1');
      s.failNext('patient_movements');
      final r = await s.call('POST', '/api/patients/RM1/assign-floor',
          token: s.admin, body: {'roomNumber': '9', 'floor': '2'});
      expect(r.statusCode, 409);
      final row = s.appDb.db.select("SELECT room_number, floor_entry_time FROM patients WHERE pid = 'RM1';").first;
      expect(row['room_number'], isNull);
      expect(row['floor_entry_time'], isNull);
    });

    test('hiding is undone if its history line fails', () async {
      await s.addPatient('HD1');
      s.failNext('patient_movements');
      final r = await s.call('DELETE', '/api/patients/HD1', token: s.admin);
      expect(r.statusCode, 409);
      expect(s.count("SELECT hidden FROM patients WHERE pid = 'HD1';"), 0);
    });
  });

  group('missed-doses report', () {
    Future<int> task(String pid, String text) async {
      final r = await s.call('POST', '/api/tasks',
          token: s.admin, body: {'pid': pid, 'type': 'medication', 'text': text});
      expect(r.statusCode, 201);
      return (await s.json(r))['id'] as int;
    }

    test('lists refused and not-given doses, with a room filter, for Admin and Nurse', () async {
      await s.addPatient('M1');
      await s.addPatient('M2');
      await s.call('POST', '/api/patients/M1/assign-floor', token: s.admin, body: {'roomNumber': '5', 'floor': '1'});
      await s.call('POST', '/api/patients/M2/assign-floor', token: s.admin, body: {'roomNumber': '6', 'floor': '1'});
      for (final (pid, outcome) in [('M1', 'refused'), ('M1', 'given'), ('M2', 'not_given'), ('M2', 'given_late')]) {
        final id = await task(pid, 'Dose $outcome');
        final done = await s.call('POST', '/api/tasks/$id/done',
            token: s.admin, body: {'outcome': outcome, 'note': 'note $outcome'});
        expect(done.statusCode, 200, reason: outcome);
      }
      final nurse = await s.makeUser('nurse9', 'Nurse');
      final all = await s.call('GET', '/api/reports/missed-doses', token: nurse);
      expect(all.statusCode, 200);
      final rows = await s.json(all) as List;
      expect([for (final r in rows) r['outcome']]..sort(), ['not_given', 'refused']);
      expect(rows.firstWhere((r) => r['outcome'] == 'refused')['roomNumber'], '5');
      expect(rows.firstWhere((r) => r['outcome'] == 'refused')['note'], 'note refused');

      final room6 = await s.json(await s.call('GET', '/api/reports/missed-doses?room=6', token: nurse)) as List;
      expect([for (final r in room6) r['pid']], ['M2']);

      final future = DateTime.now().add(const Duration(days: 1)).toIso8601String();
      final none = await s.json(await s.call('GET', '/api/reports/missed-doses?from=$future', token: nurse)) as List;
      expect(none, isEmpty);

      final reception = await s.makeUser('rec1', 'Reception');
      expect((await s.call('GET', '/api/reports/missed-doses', token: reception)).statusCode, 403);
    });
  });

  test('a patient change number never goes backwards and every change bumps it', () async {
    await s.addPatient('Q1');
    int seq() => s.appDb.db.select("SELECT change_seq FROM patients WHERE pid = 'Q1';").first.values[0] as int;
    final a = seq();
    await s.call('PUT', '/api/patients/Q1', token: s.admin, body: {'pName': 'Renamed'});
    final b = seq();
    expect(b, greaterThan(a));
    await s.call('POST', '/api/patients/Q1/finish-surgery', token: s.admin);
    expect(seq(), greaterThan(b));
  });
}
