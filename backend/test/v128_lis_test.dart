import 'dart:convert';

import 'package:test/test.dart';

import 'helpers.dart';

/// 1.28.0: the lab as the BioMed LIS program — the lab's patients, samples
/// with their chain of custody, results through review → verified →
/// released, the critical log, cultures, QC with Westgard, analyzer
/// imports, reagents and the audit trail.
void main() {
  late TestServer s;
  late String tech;
  late String director;
  setUp(() async {
    s = await TestServer.start();
    tech = await s.makeUser('tech1', 'Lab');
    director = await s.makeUser('dir1', 'Lab');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, [Object? body, String? token]) async {
    final r = await s.call(m, path, token: token ?? tech, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  Future<int> labTest(String code, String name, {num? low, num? high, String unit = 'mg/dL'}) async {
    final (c, t) = await call('POST', '/api/lab/tests', {'name': name, 'code': code, 'unit': unit, 'refLow': low, 'refHigh': high, 'dept': 'Chemistry'}, s.admin);
    expect(c, 201, reason: '$t');
    return t['id'] as int;
  }

  Future<Map> patient([Map<String, Object?> extra = const {}]) async {
    final (c, p) = await call('POST', '/api/lis/patients', {'nameEn': 'Ahmed Kareem', 'nameAr': 'أحمد كريم', 'gender': 'Male', 'dob': '1978-04-12', 'phone': '0770', ...extra});
    expect(c, 201, reason: '$p');
    return p as Map;
  }

  test('patients get a code; samples a number, barcode and the chain of custody', () async {
    final k = await labTest('k', 'Potassium', low: 3.5, high: 5.1, unit: 'mmol/L');
    final p = await patient();
    expect(p['code'], matches(RegExp(r'^LP-\d{4}-0001$')));
    expect((await call('POST', '/api/lis/patients', {'nameEn': ''})).$2['code'], 'lis_name_required');
    expect((await call('GET', '/api/lis/patients?q=ahmed')).$2.length, 1);

    expect((await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': []})).$2['code'], 'lis_tests_required');
    final (c, smp) = await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [k], 'specimen': 'Serum', 'priority': 'STAT'});
    expect(c, 201, reason: '$smp');
    expect(smp['sampleId'], matches(RegExp(r'^SMP-\d{4}-0001$')));
    expect(smp['barcode'], startsWith('BC-'));
    expect(smp['status'], 'Collected');
    expect(smp['gender'], 'Male');
    expect(smp['age'], isNotNull);

    expect((await call('POST', '/api/lis/samples/${smp['id']}/status', {'status': 'Rejected'})).$2['code'], 'reason_required');
    final (_, acc) = await call('POST', '/api/lis/samples/${smp['id']}/status', {'status': 'Accepted'});
    expect(acc['status'], 'Accepted');
    expect(acc['receivedAt'], isNotNull);
    expect((await call('GET', '/api/lis/patients')).$2.first['visits'], 1);
  });

  test('results: review → verified → released; only approvers release; amend keeps the reason', () async {
    final k = await labTest('k', 'Potassium', low: 3.5, high: 5.1, unit: 'mmol/L');
    final na = await labTest('na', 'Sodium', low: 135, high: 145, unit: 'mmol/L');
    final p = await patient();
    final smp = (await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [k, na]})).$2 as Map;
    final id = smp['id'];
    final (c, saved) = await call('PUT', '/api/lis/samples/$id/results', {
      'results': {'$k': '6.55', '$na': '136'},
      'stage': 'review',
      'criticals': [{'testId': k, 'testName': 'Potassium', 'value': '6.55 mmol/L', 'flag': 'HH', 'limits': '≤2.8 / ≥6.2'}],
    });
    expect(c, 200, reason: '$saved');
    expect(saved['status'], 'Processing');
    expect(saved['stages']['$k']['stage'], 'review');
    // The same critical value is logged once.
    await call('PUT', '/api/lis/samples/$id/results', {'results': {'$k': '6.55'}, 'stage': 'review',
      'criticals': [{'testId': k, 'testName': 'Potassium', 'value': '6.55 mmol/L', 'flag': 'HH'}]});
    final crit = (await call('GET', '/api/lis/critical')).$2 as List;
    expect(crit.length, 1);
    expect((await call('GET', '/api/lis/summary')).$2['criticalOpen'], 1);
    expect((await call('POST', '/api/lis/critical/${crit.first['id']}/ack', {'contacted': 'Dr. Mustafa', 'readBack': false})).$2['code'],
        'lis_readback_required');
    final (_, ack) = await call('POST', '/api/lis/critical/${crit.first['id']}/ack', {'contacted': 'Dr. Mustafa', 'method': 'Phone', 'readBack': true});
    expect(ack['acknowledged'], true);
    expect((await call('GET', '/api/lis/critical')).$2, isEmpty);

    // Only the director releases once Admin names the approvers.
    expect((await call('PUT', '/api/lis/settings', {'approvers': ['dir1']})).$1, 403);
    expect((await call('PUT', '/api/lis/settings', {'approvers': ['dir1']}, s.admin)).$1, 200);
    expect((await call('GET', '/api/lis/settings')).$2['canRelease'], false);
    final (_, ver) = await call('POST', '/api/lis/samples/$id/verify', {'stage': 'verified'});
    expect(ver['stages']['$na']['stage'], 'verified');
    expect(ver['stages']['$na']['verifiedBy'], 'tech1');
    expect((await call('POST', '/api/lis/samples/$id/verify', {'stage': 'released'})).$2['code'], 'lis_cannot_release');
    final (_, rel) = await call('POST', '/api/lis/samples/$id/verify', {'stage': 'released', 'testIds': [na]}, director);
    expect(rel['stages']['$na']['stage'], 'released');
    expect(rel['status'], 'Processing');
    final (_, done) = await call('POST', '/api/lis/samples/$id/verify', {'stage': 'released'}, director);
    expect(done['status'], 'Completed');
    expect(done['releasedAt'], isNotNull);

    // A released value is not changed by saving; it is amended with a reason.
    final (_, same) = await call('PUT', '/api/lis/samples/$id/results', {'results': {'$na': '150'}, 'stage': 'review'});
    expect(same['results']['$na'], '136');
    expect((await call('POST', '/api/lis/samples/$id/amend', {'testId': na, 'value': '138', 'reason': 'repeat'})).$1, 403);
    expect((await call('POST', '/api/lis/samples/$id/amend', {'testId': na, 'value': '138'}, director)).$2['code'], 'reason_required');
    final (_, am) = await call('POST', '/api/lis/samples/$id/amend', {'testId': na, 'value': '138', 'reason': 'repeat run'}, director);
    expect(am['results']['$na'], '138');
    expect(am['stages']['$na']['amendments'].single['from'], '136');

    final audit = (await call('GET', '/api/lis/audit')).$2 as List;
    expect(audit.map((a) => a['action']), containsAll(['SAMPLE_CREATED', 'RESULTS_SAVED', 'CRITICAL_DETECTED', 'CRITICAL_READBACK',
      'RESULTS_VERIFIED', 'RESULTS_RELEASED', 'RESULT_AMENDED', 'SETTINGS_RBAC']));
  });

  test('a report from before 1.28 reads as completed, its results released', () async {
    final k = await labTest('k', 'Potassium', low: 3.5, high: 5.1);
    final (c, rep) = await call('POST', '/api/lab/reports', {'patientName': 'Old', 'gender': 'Male', 'day': '2026-01-01', 'results': {'$k': '4.0'}});
    expect(c, 201, reason: '$rep');
    final smp = (await call('GET', '/api/lis/samples/${rep['id']}')).$2;
    expect(smp['status'], 'Completed');
    expect(smp['legacy'], true);
    expect(smp['stages']['$k']['stage'], 'released');
    expect((await call('GET', '/api/lis/samples?pending=1')).$2, isEmpty);
  });

  test('analyzer import: matched by sample or barcode, the rest held; assign and discard', () async {
    final glu = await labTest('fbs', 'Glucose', low: 70, high: 99);
    final p = await patient();
    final smp = (await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [glu]})).$2 as Map;
    final (c, res) = await call('POST', '/api/lis/import', {
      'analyzer': 'Cobas c311',
      'frames': [
        {'sample': smp['barcode'], 'results': [{'code': 'FBS', 'value': '118', 'unit': 'mg/dL'}]},
        {'sample': 'SMP-UNKNOWN-99', 'results': [{'code': 'FBS', 'value': '90'}]},
      ],
    });
    expect(c, 200, reason: '$res');
    expect(res, {'matched': 1, 'held': 1, 'skipped': 0});
    final after = (await call('GET', '/api/lis/samples/${smp['id']}')).$2;
    expect(after['results']['$glu'], '118');
    expect(after['stages']['$glu']['stage'], 'review');
    final un = (await call('GET', '/api/lis/unmatched')).$2 as List;
    expect(un.single['rawSample'], 'SMP-UNKNOWN-99');
    final (_, assigned) = await call('POST', '/api/lis/unmatched/${un.single['id']}/assign', {'sampleId': smp['id']});
    expect(assigned['results']['$glu'], '90');
    expect((await call('GET', '/api/lis/unmatched')).$2, isEmpty);
    await call('POST', '/api/lis/import', {'analyzer': 'x', 'frames': [{'sample': 'NOPE', 'results': [{'code': 'zzz', 'value': '1'}]}]});
    final un2 = (await call('GET', '/api/lis/unmatched')).$2 as List;
    expect((await call('DELETE', '/api/lis/unmatched/${un2.single['id']}')).$1, 200);
    expect((await call('GET', '/api/lis/unmatched')).$2, isEmpty);
  });

  test('QC runs get their Westgard rule; cultures, reagents and billing are kept', () async {
    final (c, lot) = await call('POST', '/api/lis/qc', {'name': 'Glucose L1', 'mean': 100, 'sd': 2.5, 'unit': 'mg/dL'});
    expect(c, 201, reason: '$lot');
    Future<String> run(num v) async => ((await call('POST', '/api/lis/qc/${lot['id']}/runs', {'value': v})).$2['runs'] as List).last['rule'] as String;
    expect(await run(99.5), 'Pass');
    expect(await run(105.6), '1-2s');
    expect(await run(105.5), '2-2s');
    expect(await run(108), '1-3s');
    expect(await run(94), 'R-4s');

    final glu = await labTest('fbs', 'Glucose', low: 70, high: 99);
    final p = await patient();
    final smp = (await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [glu], 'specimen': 'Urine'})).$2 as Map;
    final (c2, cul) = await call('PUT', '/api/lis/cultures/${smp['id']}', {
      'stage': '8. AST', 'organism': 'Escherichia coli', 'colonyCount': '>100,000 CFU/mL',
      'antibiotics': [{'agent': 'Meropenem', 'mic': '<= 0.25', 'method': 'VITEK-2', 'call': 'S'}, {'agent': 'Ampicillin', 'call': 'R'}],
    });
    expect(c2, 200, reason: '$cul');
    expect((await call('GET', '/api/lis/cultures')).$2.single['antibiotics'].length, 2);
    expect((await call('PUT', '/api/lis/cultures/${smp['id']}', {'antibiotics': [{'agent': 'X', 'call': 'Q'}]})).$1, 400);

    final (c3, item) = await call('POST', '/api/lis/inventory', {'name': 'Cellpack', 'qty': 3, 'minQty': 5, 'unit': 'Boxes'});
    expect(c3, 201, reason: '$item');
    expect((await call('POST', '/api/lis/inventory/${item['id']}/move', {'delta': -4})).$2['code'], 'lis_not_enough_stock');
    expect((await call('POST', '/api/lis/inventory/${item['id']}/move', {'delta': -1})).$2['qty'], 2);
    expect((await call('GET', '/api/lis/summary')).$2['lowStock'], 1);

    final (_, bill) = await call('PUT', '/api/lis/samples/${smp['id']}/billing', {'fee': 42000, 'paid': true});
    expect(bill['fee'], 42000);
    expect(bill['paid'], true);
  });

  test('1.28.1: a name is enough; results are written once, final at once, and can be corrected', () async {
    final na = await labTest('na', 'Sodium', low: 135, high: 145, unit: 'mmol/L');
    final (c, p) = await call('POST', '/api/lis/patients', {'nameAr': 'زينب علي'});
    expect(c, 201, reason: '$p');
    expect(p['nameEn'], 'زينب علي');
    final smp = (await call('POST', '/api/lis/samples', {'labPatientId': p['id'], 'tests': [na], 'status': 'Accepted'})).$2 as Map;
    expect(smp['specimen'], isNull);
    final (_, fin) = await call('PUT', '/api/lis/samples/${smp['id']}/results', {'results': {'$na': '136'}, 'stage': 'released'});
    expect(fin['stages']['$na']['stage'], 'released');
    expect(fin['stages']['$na']['releasedBy'], 'tech1');
    expect(fin['status'], 'Completed');
    final (_, fix) = await call('PUT', '/api/lis/samples/${smp['id']}/results', {'results': {'$na': '138'}, 'stage': 'released'});
    expect(fix['results']['$na'], '138');
    expect(fix['stages']['$na']['note'], 'Corrected from 136');
    expect((await call('GET', '/api/lis/audit')).$2.map((a) => a['action']), contains('RESULTS_FINAL'));
  });

  test('only Admin and Lab', () async {
    final nurse = await s.makeUser('n1', 'Nurse');
    expect((await call('GET', '/api/lis/samples', null, nurse)).$1, 403);
    expect((await call('GET', '/api/lis/summary', null, s.admin)).$1, 200);
  });
}
