import 'package:test/test.dart';

import 'package:hospital_backend/utils/blood.dart';

import 'helpers.dart';

/// 1.18.0: the blood bank program's emergency release (O- without waiting
/// for the crossmatch).
void main() {
  late TestServer s;
  late String lab, doc;
  setUp(() async {
    s = await TestServer.start();
    lab = await s.makeUser('lab1', 'Lab');
    doc = await s.makeUser('doc1', 'Doctor');
    await s.addPatient('P1');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, {Object? body, String? token}) async {
    final r = await s.call(m, path, token: token ?? lab, body: body);
    return (r.statusCode, await s.json(r));
  }

  Future<Map> bag(String no, String component, String group) async {
    final (c, j) = await call('POST', '/api/blood/units', body: {
      'unitNo': no,
      'component': component,
      'group': group,
      'expiry': localDay(DateTime.now().add(const Duration(days: 20))),
    });
    expect(c, 201, reason: '$j');
    return j as Map;
  }

  test('an O- bag is issued at once, logged with the doctor; the checks still hold', () async {
    final o = await bag('ONEG-1', 'RBC', 'O-');
    final a = await bag('APOS-1', 'RBC', 'A+');
    final ffp = await bag('FFP-1', 'FFP', 'AB+');
    final body = {'pid': 'P1', 'patientGroup': 'B-', 'doctor': 'Dr K', 'receivedBy': 'Nurse S', 'ward': 'ER'};
    // A+ red cells can't go to a B- patient; plasma isn't released this way.
    expect((await call('POST', '/api/blood/emergency', body: {...body, 'unitId': a['id']})).$1, 409);
    expect((await call('POST', '/api/blood/emergency', body: {...body, 'unitId': ffp['id']})).$1, 400);
    expect((await call('POST', '/api/blood/emergency', body: {...body, 'unitId': o['id'], 'doctor': ''})).$1, 400);
    expect((await call('POST', '/api/blood/emergency', body: {...body, 'unitId': o['id']}, token: doc)).$1, 403);
    final (c, issued) = await call('POST', '/api/blood/emergency', body: {...body, 'unitId': o['id']});
    expect(c, 200, reason: '$issued');
    expect((issued['status'], issued['issuedWard'], issued['issuedToNurse']), ('issued', 'ER', 'Nurse S'));
    expect(s.count("SELECT COUNT(*) FROM blood_log WHERE action = 'emergency' AND details LIKE '%Dr K%'"), 1);
    // Not twice.
    expect((await call('POST', '/api/blood/emergency', body: {...body, 'unitId': o['id']})).$1, 400);
  });
}
