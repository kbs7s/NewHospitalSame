import 'package:test/test.dart';

import 'helpers.dart';

/// 1.21.0: the resident doctor's round (examined today, with a note), the
/// lab as its own program (its reports archive; the resident doctor asks
/// for tests, the other doctors no longer order them), and reception
/// without patient documents.
void main() {
  late TestServer s;
  late String lab, res, doc, nurse, rec;
  setUp(() async {
    s = await TestServer.start();
    lab = await s.makeUser('lab1', 'Lab');
    res = await s.makeUser('res1', 'ResidentDoctor');
    doc = await s.makeUser('doc1', 'Doctor');
    nurse = await s.makeUser('nurse1', 'Nurse');
    rec = await s.makeUser('rec1', 'Reception');
    await s.addPatient('P1', extra: {'pName': 'Ali Hasan'});
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, {Object? body, required String token}) async {
    final r = await s.call(m, path, token: token, body: body);
    return (r.statusCode, await s.json(r));
  }

  group('the round', () {
    test('the resident doctor marks a patient examined; everyone sees the last round', () async {
      final (c, r) = await call('POST', '/api/rounds', token: res, body: {'pid': 'P1', 'note': '  stable, keep fluids  '});
      expect(c, 201);
      expect((r as Map)['note'], 'stable, keep fluids');
      expect(r['by'], 'res1');
      final today = DateTime.now();
      expect(r['day'], '${today.year}-${'${today.month}'.padLeft(2, '0')}-${'${today.day}'.padLeft(2, '0')}');

      final p = (await call('GET', '/api/patients/P1', token: nurse)).$2 as Map;
      expect((p['lastRound'] as Map)['note'], 'stable, keep fluids');
      expect((p['lastRound'] as Map)['by'], 'res1');

      // A second round today: the patient shows the latest; both kept.
      await call('POST', '/api/rounds', token: res, body: {'pid': 'P1'});
      final p2 = (await call('GET', '/api/patients/P1', token: res)).$2 as Map;
      expect((p2['lastRound'] as Map)['note'], isNull);
      final history = (await call('GET', '/api/rounds?pid=P1', token: nurse)).$2 as List;
      expect(history, hasLength(2));
    });

    test('the doctors and Admin mark (1.24.3: specialists too); unknown patients refused', () async {
      expect((await call('POST', '/api/rounds', token: nurse, body: {'pid': 'P1'})).$1, 403);
      expect((await call('POST', '/api/rounds', token: doc, body: {'pid': 'P1'})).$1, 201);
      expect((await call('POST', '/api/rounds', token: s.admin, body: {'pid': 'P1'})).$1, 201);
      expect((await call('POST', '/api/rounds', token: res, body: {'pid': 'NOPE'})).$1, 404);
      expect((await call('GET', '/api/rounds?pid=P1', token: lab)).$1, 403);
    });

    test('a patient never examined has no round', () async {
      final p = (await call('GET', '/api/patients/P1', token: res)).$2 as Map;
      expect(p.containsKey('lastRound'), isFalse);
    });
  });

  group('the lab program', () {
    Map<String, Object?> report({String name = 'Walk-in Sara', String? pid}) => {
          'sampleId': 'LAB-2611-1234',
          if (pid != null) 'pid': pid,
          'patientName': name,
          'age': '7',
          'ageUnit': 'Years',
          'gender': 'Child',
          'doctor': 'Dr Omar',
          'phone': '0770',
          'day': '2026-11-07',
          'panels': ['Hematology', ' '],
          'results': {'1': '12.5', '2': ' ', '3': 'Positive'},
          'notes': 'Verified',
        };

    test('the lab saves, finds, edits and deletes a report (a walk-in or our patient)', () async {
      final (c, r) = await call('POST', '/api/lab/reports', token: lab, body: report());
      expect(c, 201);
      final id = (r as Map)['id'];
      expect(r['panels'], ['Hematology']);
      expect(r['results'], {'1': '12.5', '3': 'Positive'});
      expect(r['pid'], isNull);
      expect(r['createdBy'], 'lab1');

      await call('POST', '/api/lab/reports', token: lab, body: report(name: 'Ali Hasan', pid: 'P1'));
      expect(((await call('GET', '/api/lab/reports', token: lab)).$2 as List), hasLength(2));
      expect(((await call('GET', '/api/lab/reports?q=sara', token: lab)).$2 as List).single['id'], id);
      expect(((await call('GET', '/api/lab/reports?day=2026-11-06', token: lab)).$2 as List), isEmpty);
      // Others see a patient's reports, not the whole archive.
      expect(((await call('GET', '/api/lab/reports?pid=P1', token: res)).$2 as List), hasLength(1));
      expect((await call('GET', '/api/lab/reports', token: res)).$1, 403);

      final (c2, r2) = await call('PUT', '/api/lab/reports/$id', token: lab, body: {...report(), 'gender': 'Female'});
      expect(c2, 200);
      expect((r2 as Map)['gender'], 'Female');

      expect((await call('DELETE', '/api/lab/reports/$id', token: lab)).$1, 200);
      expect((await call('GET', '/api/lab/reports/$id', token: lab)).$1, 404);
      expect(((await call('GET', '/api/lab/reports', token: lab)).$2 as List), hasLength(1));
    });

    test('the report is checked; only the lab writes it', () async {
      expect((await call('POST', '/api/lab/reports', token: lab, body: {...report(), 'patientName': ' '})).$2['code'],
          'lab_report_name_required');
      expect((await call('POST', '/api/lab/reports', token: lab, body: {...report(), 'gender': 'X'})).$1, 400);
      expect((await call('POST', '/api/lab/reports', token: lab, body: {...report(), 'day': '7/11/2026'})).$1, 400);
      expect((await call('POST', '/api/lab/reports', token: lab, body: report(pid: 'NOPE'))).$1, 404);
      expect((await call('POST', '/api/lab/reports', token: res, body: report())).$1, 403);
      expect((await call('POST', '/api/lab/reports', token: doc, body: report())).$1, 403);
    });

    test('the doctors ask for lab tests (1.24.3: specialists again too)', () async {
      s.appDb.db.execute("INSERT INTO lab_tests (name, ref_low, ref_high) VALUES ('K', 3.5, 5.1);");
      final testId = s.appDb.db.lastInsertRowId;
      expect((await call('POST', '/api/lab/orders', token: res, body: {'pid': 'P1', 'testIds': [testId]})).$1, 201);
      expect((await call('POST', '/api/lab/orders', token: doc, body: {'pid': 'P1', 'testIds': [testId]})).$1, 201);
      expect((await call('POST', '/api/lab/orders', token: lab, body: {'pid': 'P1', 'testIds': [testId]})).$1, 201);
    });
  });

  test('reception no longer sees patient documents', () async {
    expect((await call('GET', '/api/documents?pid=P1', token: rec)).$1, 403);
    final access = (await call('GET', '/api/access', token: rec)).$2 as Map;
    expect((access['features'] as Map).containsKey('documents'), isFalse);
  });
}
