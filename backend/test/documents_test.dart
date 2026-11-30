import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';

import 'helpers.dart';

/// Patient documents: drafts, issuing with a number, cancel, history,
/// and who may do what.
void main() {
  late TestServer s;
  late String doc, doc2, rec, nurse;
  final year = DateTime.now().year;

  setUp(() async {
    s = await TestServer.start();
    doc = await s.makeUser('karim', 'Doctor');
    doc2 = await s.makeUser('huda', 'Doctor');
    rec = await s.makeUser('rec', 'Reception');
    nurse = await s.makeUser('nina', 'Nurse');
    await s.addPatient('P1', extra: {'pName': 'علي حسن', 'pAge': '42', 'pSex': 'M'});
  });
  tearDown(() => s.close());

  Future<Response> create(Map<String, Object?> body, {String? token}) =>
      s.call('POST', '/api/documents', token: token ?? doc, body: {'pid': 'P1', 'language': 'ar', ...body});

  Future<Map<String, dynamic>> expectJson(Response r, int status) async {
    final body = await r.readAsString();
    expect(r.statusCode, status, reason: body);
    return (jsonDecode(body) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> draft(String type, Map<String, Object?> content, {String? token}) async =>
      expectJson(await create({'type': type, 'content': content}, token: token), 201);

  Future<Map<String, dynamic>> issued(String type, Map<String, Object?> content, {String? token}) async {
    final d = await draft(type, content, token: token);
    return expectJson(await s.call('POST', '/api/documents/${d['id']}/issue', token: token ?? doc), 200);
  }

  const discharge = {'finalDiagnosis': 'Appendicitis', 'procedures': 'Appendectomy'};
  const report = {'diagnosis': 'Fracture', 'reportText': 'Cast applied'};
  const leave = {'fromDate': '2026-10-01', 'toDate': '2026-10-05', 'diagnosis': 'Flu'};
  const referral = {'referredTo': 'Baghdad Teaching Hospital — Cardiology', 'reason': 'Arrhythmia'};

  group('drafts and issuing', () {
    test('a draft has no number; issuing gives one per type and year', () async {
      final d = await draft('discharge_summary', discharge);
      expect([d['status'], d['number'], d['createdBy']], ['draft', null, 'karim']);
      expect(d['patient']['name'], 'علي حسن');

      final r = await s.json(await s.call('POST', '/api/documents/${d['id']}/issue', token: doc));
      expect([r['status'], r['number'], r['issuedBy']], ['issued', 'DIS-$year-0001', 'karim']);
      expect((await issued('discharge_summary', discharge))['number'], 'DIS-$year-0002');
      expect((await issued('medical_report', report))['number'], 'MED-$year-0001');
      expect((await issued('sick_leave', leave))['number'], 'SL-$year-0001');
      expect((await issued('referral', referral))['number'], 'REF-$year-0001');
    });

    test('numbers are unique when many are issued, and never reused after cancel', () async {
      final numbers = <String>[];
      for (var i = 0; i < 25; i++) {
        numbers.add((await issued('medical_report', report))['number'] as String);
      }
      expect(numbers.toSet().length, 25);
      final first = (await s.json(await s.call('GET', '/api/documents?q=MED-$year-0001', token: doc)))['items'][0];
      await s.call('POST', '/api/documents/${first['id']}/cancel', token: doc, body: {'reason': 'Wrong patient'});
      final next = await issued('medical_report', report);
      expect(next['number'], 'MED-$year-0026');
      final cancelled = await s.json(await s.call('GET', '/api/documents/${first['id']}', token: doc));
      expect([cancelled['status'], cancelled['number']], ['cancelled', 'MED-$year-0001']);
    });

    test('required fields are checked at issue, not while drafting', () async {
      final d = await draft('referral', {'referredTo': 'Cardiology'});
      final r = await s.call('POST', '/api/documents/${d['id']}/issue', token: doc);
      expect(r.statusCode, 400);
      expect([(await s.json(r))['code'], (await s.json(await s.call('POST', '/api/documents/${d['id']}/issue', token: doc)))['params']['field']],
          ['document_field_required', 'reason']);
      expect(s.count('SELECT COUNT(*) FROM patient_documents WHERE number IS NOT NULL;'), 0);
    });

    test('drafts can be edited by their author; issued documents cannot', () async {
      final d = await draft('medical_report', {'diagnosis': 'X'});
      final edited = await s.json(await s.call('PUT', '/api/documents/${d['id']}',
          token: doc, body: {'language': 'en', 'content': report}));
      expect([edited['language'], edited['content']['reportText']], ['en', 'Cast applied']);
      expect((await s.call('PUT', '/api/documents/${d['id']}', token: doc2, body: {'content': report})).statusCode, 403);
      expect((await s.call('PUT', '/api/documents/${d['id']}', token: s.admin, body: {'content': report})).statusCode, 200);

      await s.call('POST', '/api/documents/${d['id']}/issue', token: doc);
      final again = await s.call('PUT', '/api/documents/${d['id']}', token: doc, body: {'content': {'diagnosis': 'Y'}});
      expect((await s.json(again))['code'], 'document_not_draft');
      expect((await s.json(await s.call('POST', '/api/documents/${d['id']}/issue', token: doc)))['code'],
          'document_not_draft');
    });

    test('the issued document keeps the patient as they were', () async {
      final d = await issued('medical_report', report);
      await s.call('PUT', '/api/patients/P1', token: s.admin, body: {'pName': 'Renamed'});
      final again = await s.json(await s.call('GET', '/api/documents/${d['id']}', token: doc));
      expect(again['patient'], {'name': 'علي حسن', 'age': '42', 'sex': 'M'});
    });

    test('content is validated', () async {
      Future<String?> code(String type, Map<String, Object?> content) async =>
          (await s.json(await create({'type': type, 'content': content})))['code'] as String?;
      expect(await code('referral', {'unknownField': 'x'}), 'document_field_invalid');
      expect(await code('referral', {'urgency': 'yesterday'}), 'document_field_invalid');
      expect(await code('referral', {'reason': 5}), 'document_field_invalid');
      expect(await code('referral', {'reason': 'x' * 8001}), 'document_field_invalid');
      expect(await code('sick_leave', {'fromDate': '2026-02-31'}), 'invalid_date');
      expect(await code('sick_leave', {'fromDate': '2026-10-05', 'toDate': '2026-10-01'}), 'invalid_time_range');
      expect(await code('sick_leave', {'showDiagnosis': 'yes'}), 'document_field_invalid');
      expect(await code('passport', {}), 'document_type_invalid');
      expect((await s.json(await s.call('POST', '/api/documents',
          token: doc, body: {'pid': 'NOPE', 'type': 'referral'})))['code'], 'patient_not_found');
    });
  });

  test('sick-leave days are worked out by the server, never taken from the app', () async {
    final r = await create({'type': 'sick_leave', 'content': {...leave, 'days': 99}});
    expect((await s.json(r))['code'], 'document_field_invalid');
    final plain = await issued('sick_leave', leave);
    expect([plain['content']['days'], plain['content']['showDiagnosis']], [5, null]);
    final shown = await draft('sick_leave', {...leave, 'showDiagnosis': true});
    expect([shown['content']['days'], shown['content']['showDiagnosis']], [5, true]);
  });

  group('cancel and delete', () {
    test('cancelling needs a reason, keeps the number and is recorded', () async {
      final d = await issued('referral', referral);
      expect((await s.json(await s.call('POST', '/api/documents/${d['id']}/cancel', token: doc, body: {'reason': ' '})))['code'],
          'reason_required');
      final c = await s.json(await s.call('POST', '/api/documents/${d['id']}/cancel',
          token: doc, body: {'reason': 'Wrong hospital'}));
      expect([c['status'], c['number'], c['cancelReason'], c['cancelledBy']],
          ['cancelled', 'REF-$year-0001', 'Wrong hospital', 'karim']);
      expect((await s.json(await s.call('POST', '/api/documents/${d['id']}/cancel',
          token: doc, body: {'reason': 'again'})))['code'], 'document_not_issued');
      final moves = await s.json(await s.call('GET', '/api/patients/P1/movements', token: s.admin)) as List;
      expect(moves.map((m) => m['action']), containsAll(['Document issued', 'Document cancelled']));
    });

    test('drafts can be deleted by their author or Admin; issued documents never', () async {
      final a = await draft('referral', referral);
      expect((await s.call('DELETE', '/api/documents/${a['id']}', token: doc2)).statusCode, 403);
      expect((await s.call('DELETE', '/api/documents/${a['id']}', token: doc)).statusCode, 200);
      expect((await s.call('GET', '/api/documents/${a['id']}', token: doc)).statusCode, 404);
      // Its trail is kept.
      expect(s.count("SELECT COUNT(*) FROM patient_document_history WHERE doc_id = ? AND action = 'deleted';", [a['id']]), 1);

      final b = await issued('referral', referral);
      expect((await s.json(await s.call('DELETE', '/api/documents/${b['id']}', token: s.admin)))['code'],
          'document_not_draft');
      expect(s.count('SELECT COUNT(*) FROM patient_documents WHERE id = ?;', [b['id']]), 1);
    });

    test('only the issuer or Admin can cancel', () async {
      final d = await issued('referral', referral);
      expect((await s.call('POST', '/api/documents/${d['id']}/cancel', token: doc2, body: {'reason': 'x'})).statusCode, 403);
      expect((await s.call('POST', '/api/documents/${d['id']}/cancel', token: s.admin, body: {'reason': 'x'})).statusCode, 200);
    });
  });

  test('history: created, edited, issued, printed, cancelled', () async {
    final d = await draft('medical_report', {'diagnosis': 'X'});
    await s.call('PUT', '/api/documents/${d['id']}', token: doc, body: {'content': report});
    await s.call('POST', '/api/documents/${d['id']}/issue', token: doc);
    await s.call('POST', '/api/documents/${d['id']}/printed', token: s.admin);
    await s.call('POST', '/api/documents/${d['id']}/cancel', token: doc, body: {'reason': 'Typo'});
    final h = (await s.json(await s.call('GET', '/api/documents/${d['id']}', token: doc)))['history'] as List;
    expect(h.map((e) => '${e['action']}:${e['username']}').toList().reversed,
        ['created:karim', 'edited:karim', 'issued:karim', 'printed:admin', 'cancelled:karim']);
    expect(h.first['note'], 'Typo');
  });

  test('issuing is all-or-nothing', () async {
    final d = await draft('medical_report', report);
    s.failNext('patient_movements');
    expect((await s.call('POST', '/api/documents/${d['id']}/issue', token: doc)).statusCode, 409);
    final row = s.appDb.db.select('SELECT status, number FROM patient_documents WHERE id = ?;', [d['id']]).first;
    expect([row['status'], row['number']], ['draft', null]);
    expect(s.appDb.setting('docseq_MED_$year'), isNull, reason: 'the counter did not move');
  });

  group('who may do what', () {
    test('role matrix', () async {
      final billing = await s.makeUser('cash', 'Billing');
      final lab = await s.makeUser('lab1', 'Lab');
      final member = await s.makeUser('old', 'Member');
      final d = await issued('medical_report', report);
      final dr = await draft('referral', referral);
      final id = d['id'], draftId = dr['id'];

      Future<int> st(String m, String path, String token, [Object? body]) async =>
          (await s.call(m, path, token: token, body: body)).statusCode;

      // 1.21: reception no longer has patient documents (the user's marks).
      for (final t in [nurse, billing, lab, member, rec]) {
        expect(await st('GET', '/api/documents?pid=P1', t), 403);
        expect(await st('GET', '/api/documents/$id', t), 403);
        expect(await st('POST', '/api/documents', t, {'pid': 'P1', 'type': 'referral'}), 403);
        expect(await st('PUT', '/api/documents/$draftId', t, {'content': referral}), 403);
        expect(await st('POST', '/api/documents/$draftId/issue', t), 403);
        expect(await st('POST', '/api/documents/$id/cancel', t, {'reason': 'x'}), 403);
        expect(await st('POST', '/api/documents/$id/printed', t), 403);
        expect(await st('DELETE', '/api/documents/$draftId', t), 403);
      }
      expect((await s.call('GET', '/api/documents')).statusCode, 401);

      // Another doctor can read colleagues' documents but not change their drafts.
      expect(await st('GET', '/api/documents/$draftId', doc2), 200);
      expect(await st('POST', '/api/documents/$draftId/issue', doc2), 403);
    });

    test("hidden patients' documents are Admin only", () async {
      final d = await issued('medical_report', report);
      await s.call('DELETE', '/api/patients/P1', token: s.admin);
      expect((await s.call('GET', '/api/documents/${d['id']}', token: doc)).statusCode, 404);
      expect((await s.json(await s.call('GET', '/api/documents', token: doc)))['total'], 0);
      expect((await s.call('GET', '/api/documents/${d['id']}', token: s.admin)).statusCode, 200);
      expect((await create({'type': 'referral'})).statusCode, 404);
      expect((await create({'type': 'referral'}, token: s.admin)).statusCode, 201);
    });

    test('documents can be issued for discharged patients', () async {
      await s.call('POST', '/api/patients/P1/discharge', token: s.admin);
      expect((await issued('discharge_summary', discharge))['status'], 'issued');
    });
  });

  group('register', () {
    test('search, filters and paging', () async {
      await s.addPatient('P2', extra: {'pName': 'Sara Ahmed'});
      for (var i = 0; i < 3; i++) {
        await issued('medical_report', report);
      }
      final other = await draft('referral', referral);
      await s.call('PUT', '/api/documents/${other['id']}', token: doc, body: {'content': referral});
      final sara = await s.json(await s.call('POST', '/api/documents',
          token: doc, body: {'pid': 'P2', 'type': 'sick_leave', 'content': leave}));
      await s.call('POST', '/api/documents/${sara['id']}/issue', token: doc);

      Future<Map> list(String query) async =>
          (await s.json(await s.call('GET', '/api/documents?$query', token: doc))) as Map;
      expect((await list(''))['total'], 5);
      expect((await list('type=medical_report'))['total'], 3);
      expect((await list('status=draft'))['total'], 1);
      expect((await list('q=Sara'))['items'][0]['number'], 'SL-$year-0001');
      expect((await list('q=SL-$year'))['total'], 1);
      expect((await list('pid=P2'))['total'], 1);
      final page1 = await list('pageSize=2&page=1'), page3 = await list('pageSize=2&page=3');
      expect([(page1['items'] as List).length, (page3['items'] as List).length, page1['total']], [2, 1, 5]);
      expect((await list('pageSize=9999'))['pageSize'], 200);
      expect((await list(''))['pageSize'], 50);
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      expect((await list('from=${Uri.encodeQueryComponent(tomorrow.toIso8601String())}'))['total'], 0);
      expect((await list('to=${Uri.encodeQueryComponent(tomorrow.toIso8601String())}'))['total'], 5);
      expect((await s.json(await s.call('GET', '/api/documents?from=soon', token: doc)))['code'], 'invalid_date');
    });
  });

  test('an existing database gets the document tables and keeps its data', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_docs_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/old.db';
    final first = AppDatabase.open(path: path);
    first.db.execute('DROP TABLE patient_documents;');
    first.db.execute('DROP TABLE patient_document_history;');
    first.db.execute("INSERT INTO patients (pid, p_name) VALUES ('OLD1', 'Legacy');");
    first.db.execute("INSERT INTO invoices (number, pid, created_by) VALUES ('INV-1', 'OLD1', 'x');");
    first.close();

    final again = AppDatabase.open(path: path);
    final tables = again.db
        .select("SELECT name FROM sqlite_master WHERE type = 'table';")
        .map((r) => r['name'])
        .toSet();
    expect(tables, containsAll(['patient_documents', 'patient_document_history']));
    expect(again.db.select('SELECT p_name FROM patients;').single['p_name'], 'Legacy');
    expect(again.db.select('SELECT number FROM invoices;').single['number'], 'INV-1');
    again.close();
    // A raw read-only open confirms the file is a valid database.
    final raw = sqlite3.open(path, mode: OpenMode.readOnly);
    expect(raw.select('PRAGMA integrity_check;').first.values.first, 'ok');
    raw.dispose();
  });
}
