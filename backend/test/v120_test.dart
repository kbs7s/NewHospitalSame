import 'package:test/test.dart';

import 'helpers.dart';

/// 1.20.0: payment requests ("طلب حساب") — a department asks Billing to
/// collect a test or a service; every department sees that the patient
/// owes until Billing settles it; a cancel by anyone but Admin waits for
/// Admin. Also: the lab and imaging order for a patient themselves, and
/// the band's gradient in the branding.
void main() {
  late TestServer s;
  late String lab, rad, bill, nurse, writer, doc;
  setUp(() async {
    s = await TestServer.start();
    lab = await s.makeUser('lab1', 'Lab');
    rad = await s.makeUser('rad1', 'Radiology');
    bill = await s.makeUser('bill1', 'Billing');
    nurse = await s.makeUser('nurse1', 'Nurse');
    writer = await s.makeUser('wr1', 'Writer');
    doc = await s.makeUser('doc1', 'Doctor');
    await s.addPatient('P1', extra: {'pName': 'Ali Hasan'});
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, {Object? body, required String token, String? appVersion = '1.20.0'}) async {
    final r = await s.call(m, path, token: token, body: body, appVersion: appVersion);
    return (r.statusCode, await s.json(r));
  }

  Map<String, Object?> request({String pid = 'P1'}) => {
        'pid': pid,
        'items': [
          {'description': 'CBC', 'amount': 15000},
          {'description': 'Blood sugar'},
          {'description': '  '},
        ],
        'note': 'done this morning',
      };

  Future<Map> patient(String token) async => (await call('GET', '/api/patients/P1', token: token)).$2 as Map;

  test('a department asks; the patient owes for everyone; Billing is told', () async {
    final (c, r) = await call('POST', '/api/charges', token: lab, body: request());
    expect(c, 201, reason: '$r');
    expect((r['status'], r['amount'], r['department'], (r['items'] as List).length), ('open', 15000, 'Lab', 2));
    expect(r['patientName'], 'Ali Hasan');
    // The flag in the patient's payload, for every role that sees patients.
    for (final t in [nurse, doc, bill, s.admin]) {
      expect((await patient(t))['openCharges'], 1);
    }
    final list = (await call('GET', '/api/patients', token: nurse)).$2;
    final rows = list is Map ? list['patients'] ?? list['items'] ?? list['rows'] : list;
    expect((rows as List).firstWhere((p) => p['pid'] == 'P1')['openCharges'], 1);
    // Billing is notified.
    expect(s.count("SELECT COUNT(*) FROM notifications WHERE type = 'charge_request'"), greaterThan(0));
    final (_, open) = await call('GET', '/api/charges?status=open', token: bill);
    expect((open as List).single['id'], r['id']);
  });

  test('wrong requests are refused', () async {
    expect((await call('POST', '/api/charges', token: lab, body: request(pid: 'NOPE'))).$1, 404);
    expect((await call('POST', '/api/charges', token: lab, body: {'pid': 'P1', 'items': []})).$1, 400);
    expect((await call('POST', '/api/charges', token: lab, body: {
      'pid': 'P1',
      'items': [
        {'description': 'X', 'amount': -5}
      ]
    })).$1, 400);
  });

  test('roles: departments ask, Billing settles, the Writer does neither', () async {
    expect((await call('POST', '/api/charges', token: writer, body: request())).$1, 403);
    expect((await call('GET', '/api/charges', token: writer)).$1, 403);
    final (_, r) = await call('POST', '/api/charges', token: nurse, body: request());
    expect((await call('POST', '/api/charges/${r['id']}/settle', token: lab, body: {})).$1, 403);
    final (c, done) = await call('POST', '/api/charges/${r['id']}/settle', token: bill, body: {});
    expect((c, done['status'], done['settledBy']), (200, 'settled', 'bill1'));
    expect((await patient(nurse))['openCharges'], 0);
    expect((await call('POST', '/api/charges/${r['id']}/settle', token: bill, body: {})).$1, 409);
  });

  test('settling links the invoice the lines went on (the patient\'s only)', () async {
    final (_, r) = await call('POST', '/api/charges', token: lab, body: request());
    final inv = s.appDb.db
      ..execute("INSERT INTO invoices (number, pid, status, subtotal, total, paid, created_by) "
          "VALUES ('INV-T1', 'P1', 'unpaid', 15000, 15000, 0, 'bill1');");
    final invoiceId = inv.lastInsertRowId;
    await s.addPatient('P2', extra: {'pName': 'Other'});
    expect((await call('POST', '/api/charges/${r['id']}/settle', token: bill, body: {'invoiceId': 99999})).$1, 400);
    final (c, done) = await call('POST', '/api/charges/${r['id']}/settle', token: bill, body: {'invoiceId': invoiceId});
    expect((c, done['invoiceId']), (200, invoiceId));
  });

  test('a cancel by anyone but Admin waits for Admin\'s approval', () async {
    final (_, r) = await call('POST', '/api/charges', token: lab, body: request());
    expect((await call('POST', '/api/charges/${r['id']}/cancel', token: lab, body: {})).$1, 400);
    final asked = await s.call('POST', '/api/charges/${r['id']}/cancel',
        token: lab, body: {'reason': 'wrong patient'}, appVersion: '1.20.0');
    expect(asked.statusCode, 202);
    expect((await patient(nurse))['openCharges'], 1, reason: 'still open while it waits');
    final id = ((await s.json(asked)) as Map)['change']['id'];
    final d = await s.call('POST', '/api/changes/$id/decide', token: s.admin, body: {'decision': 'approve'});
    expect(d.statusCode, 200);
    expect((await patient(nurse))['openCharges'], 0, reason: 'cancelled once Admin approved');
    // Admin cancels at once.
    final (_, r2) = await call('POST', '/api/charges', token: lab, body: request());
    final (c2, gone) = await call('POST', '/api/charges/${r2['id']}/cancel', token: s.admin, body: {'reason': 'duplicate'});
    expect((c2, gone['status']), (200, 'cancelled'));
  });

  test('an older app ignores the new field and still reads patients', () async {
    await call('POST', '/api/charges', token: lab, body: request());
    final (c, p) = await call('GET', '/api/patients/P1', token: nurse, appVersion: '1.19.0');
    expect(c, 200);
    expect(p['pid'], 'P1');
  });

  test('the lab and imaging order for a patient themselves', () async {
    final (_, made) = await call('POST', '/api/lab/tests', token: lab, body: {'name': 'CBC'});
    final testId = made['id'];
    final (c, _) = await call('POST', '/api/lab/orders', token: lab, body: {'pid': 'P1', 'testIds': [testId]});
    expect(c, anyOf(200, 201));
    final (_, exams) = await call('GET', '/api/radiology/exams', token: rad);
    final examId = (exams as List).first['id'];
    final (c2, _) = await call('POST', '/api/radiology/orders', token: rad, body: {'pid': 'P1', 'examIds': [examId]});
    expect(c2, anyOf(200, 201));
    // Others still may not.
    expect((await call('POST', '/api/lab/orders', token: bill, body: {'pid': 'P1', 'testIds': [testId]})).$1, 403);
  });

  test('the band\'s gradient and the royal violet preset in the branding', () async {
    final (c, b) = await call('PUT', '/api/settings/branding', token: s.admin, body: {'brandColor': 'royal', 'headerGradient': 'ocean'});
    expect((c, b['brandColor'], b['headerGradient']), (200, 'royal', 'ocean'));
    expect((await call('PUT', '/api/settings/branding', token: s.admin, body: {'headerGradient': 'pink'})).$1, 400);
    final (_, pub) = await call('GET', '/api/settings/branding', token: s.admin);
    expect(pub['headerGradient'], 'ocean');
  });
}
