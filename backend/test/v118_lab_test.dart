import 'dart:convert';

import 'package:test/test.dart';

import 'package:hospital_backend/utils/lab_catalog.dart';

import 'helpers.dart';

/// 1.18.0: the lab program's catalog (panels, women's and children's
/// ranges), results read against the patient's range, import, and the A4
/// report's settings.
void main() {
  late TestServer s;
  late String lab, doc;
  setUp(() async {
    s = await TestServer.start();
    lab = await s.makeUser('lab1', 'Lab');
    doc = await s.makeUser('doc1', 'ResidentDoctor');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, {Object? body, String? token}) async {
    final r = await s.call(m, path, token: token ?? lab, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  test('who is a child, a woman or a man for the ranges', () {
    expect(labProfileOf('M', '34'), 'Male');
    expect(labProfileOf('F', '34 سنة'), 'Female');
    expect(labProfileOf('F', '8'), 'Child');
    expect(labProfileOf('M', '٣ أشهر'), 'Child');
    expect(labProfileOf('M', '20 days'), 'Child');
    expect(labProfileOf('M', ''), 'Male');
    expect(labProfileOf(null, '12'), 'Male');
  });

  test('the program\'s catalog goes in once, with groups and the three ranges', () async {
    final (c, r) = await call('POST', '/api/lab/tests/catalog');
    expect(c, 200);
    final n = labProgramCatalog.fold<int>(0, (a, p) => a + p.tests.length);
    expect(r['added'], n);
    expect((await call('POST', '/api/lab/tests/catalog')).$2['added'], 0);
    final tests = (await call('GET', '/api/lab/tests')).$2 as List;
    final hgb = tests.firstWhere((t) => t['code'] == 'hgb');
    expect([hgb['group'], hgb['refLow'], hgb['refHigh'], hgb['refLowF'], hgb['refHighF'], hgb['refLowC']],
        ['Complete Blood Count (CBC)', 13.5, 17.5, 12.0, 16.0, 11.5]);
    expect(tests.firstWhere((t) => t['code'] == 'mcv')['calculated'], isTrue);
    expect(tests.firstWhere((t) => t['code'] == 'abo')['options'], hasLength(8));
    // Doctors can't add it.
    expect((await call('POST', '/api/lab/tests/catalog', token: doc)).$1, 403);
  });

  test('a result is read against the woman\'s or the child\'s range; the order keeps them', () async {
    await call('POST', '/api/lab/tests/catalog');
    await s.addPatient('W1', extra: {'pName': 'Sara', 'pSex': 'F', 'pAge': '30'});
    final hgb = ((await call('GET', '/api/lab/tests')).$2 as List).firstWhere((t) => t['code'] == 'hgb');
    final (c, orders) = await call('POST', '/api/lab/orders', token: doc, body: {'pid': 'W1', 'testIds': [hgb['id']]});
    expect(c, 201);
    final id = orders.first['id'];
    expect(orders.first['group'], 'Complete Blood Count (CBC)');
    // 13.0 is low for a man but normal for a woman.
    final (_, r) = await call('POST', '/api/lab/orders/$id/result', body: {'value': '13.0'});
    expect((r['flag'], r['profile'], r['refLow'], r['refHigh']), ('N', 'Female', 12.0, 16.0));
    // The lab may read it as a man's.
    final (_, r2) = await call('POST', '/api/lab/orders/$id/result', body: {'value': '13.0', 'profile': 'Male'});
    expect((r2['flag'], r2['refLow'], r2['amended']), ('L', 13.5, true));
    expect(r2['ranges']['Female'], [12.0, 16.0]);
  });

  test('import adds by code and updates what is there; ranges must make sense', () async {
    final (c, r) = await call('POST', '/api/lab/tests/import', body: {
      'tests': [
        {'code': 'x1', 'name': 'Test X', 'unit': 'U', 'group': 'Panel', 'refLow': 1, 'refHigh': 2, 'refLowC': 0.5, 'refHighC': 1.5},
        {'name': 'Test Y', 'refLow': 3, 'refHigh': 1},
      ]
    });
    expect(c, 200);
    expect(r, {'added': 1, 'updated': 0});
    final (_, r2) = await call('POST', '/api/lab/tests/import', body: {
      'tests': [
        {'code': 'x1', 'name': 'Test X2', 'unit': 'U', 'refLow': 1, 'refHigh': 3},
      ]
    });
    expect(r2, {'added': 0, 'updated': 1});
    final x = ((await call('GET', '/api/lab/tests')).$2 as List).single;
    expect((x['name'], x['refHigh'], x['refLowC'], x['group']), ('Test X2', 3.0, 0.5, 'Panel'));
    expect((await call('POST', '/api/lab/tests', body: {'name': 'Z', 'refLowF': 5, 'refHighF': 1})).$1, 400);
  });

  test('the A4 report settings: defaults, the lab saves them, values are checked', () async {
    final (_, d) = await call('GET', '/api/lab/settings');
    expect((d['headerMode'], d['rowDensity'], d['showGraph']), ('digital', 'normal', true));
    expect((await call('PUT', '/api/lab/settings', body: {'rowDensity': 'tiny'})).$1, 400);
    expect((await call('PUT', '/api/lab/settings', body: {'director': 'x'}, token: doc)).$1, 403);
    final (c, saved) = await call('PUT', '/api/lab/settings',
        body: {'headerMode': 'letterhead', 'letterheadMm': 40, 'director': 'Dr H', 'includeEmpty': true});
    expect(c, 200);
    expect((saved['headerMode'], saved['letterheadMm'], saved['director'], saved['includeEmpty']),
        ('letterhead', 40, 'Dr H', true));
  });
}
