import 'package:test/test.dart';

import 'package:hospital_backend/utils/blood.dart';

import 'helpers.dart';

/// 1.11.0, stage B: the blood bank.
void main() {
  // The rules exactly as in the Blood Bank Manager file.
  group('ABO/Rh compatibility, every bag group × patient group', () {
    const groups = ['O+', 'O-', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-'];
    String abo(String g) => g.substring(0, g.length - 1);
    bool rhOk(String bag, String patient) => patient.endsWith('+') || bag.endsWith('-');
    const rbc = {
      'O': ['O'],
      'A': ['A', 'O'],
      'B': ['B', 'O'],
      'AB': ['AB', 'A', 'B', 'O'],
    };
    const plasma = {
      'O': ['O', 'A', 'B', 'AB'],
      'A': ['A', 'AB'],
      'B': ['B', 'AB'],
      'AB': ['AB'],
    };
    for (final component in bloodComponents) {
      test(component, () {
        var allowed = 0;
        for (final bag in groups) {
          for (final patient in groups) {
            final expected = switch (component) {
              'RBC' => rbc[abo(patient)]!.contains(abo(bag)) && rhOk(bag, patient),
              'WB' => abo(bag) == abo(patient) && rhOk(bag, patient),
              'FFP' || 'CRYO' => plasma[abo(patient)]!.contains(abo(bag)),
              _ => true,
            };
            expect(bloodCompatible(component, bag, patient), expected, reason: '$component $bag → $patient');
            if (expected) allowed++;
          }
        }
        // 27 of 64 for red cells, 12 for whole blood, 36 for plasma, all 64 for platelets.
        expect(allowed, {'RBC': 27, 'WB': 12, 'FFP': 36, 'CRYO': 36, 'PLT': 64}[component]);
      });
    }
  });

  late TestServer s;
  late Map<String, String> t;
  const roles = ['Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'RoomManager', 'Radiology'];
  setUp(() async {
    s = await TestServer.start();
    t = {'Admin': s.admin};
    for (final r in roles) {
      t[r] = await s.makeUser('u${r.toLowerCase()}', r);
    }
    await s.addPatient('P1');
    await s.addPatient('P2');
  });
  tearDown(() => s.close());

  String future(int days) => localDay(DateTime.now().add(Duration(days: days)));

  Future<Map> bag(String no, String component, String group, {int days = 20, String token = '', int status = 201}) async {
    final r = await s.call('POST', '/api/blood/units',
        token: token.isEmpty ? t['Lab'] : token,
        body: {'unitNo': no, 'component': component, 'group': group, 'expiry': future(days), 'location': 'Fridge 1', 'source': 'Main bank'});
    final j = await s.json(r);
    expect(r.statusCode, status, reason: '$j');
    return j as Map;
  }

  Future<(int, Map)> post(String role, String path, [Object? body]) async {
    final r = await s.call('POST', path, token: t[role], body: body ?? const {});
    final j = await s.json(r);
    return (r.statusCode, j is Map ? j : {'list': j});
  }

  List<String> inbox(String user) => [
        for (final r in s.appDb.db
            .select("SELECT type FROM notifications WHERE username = ? AND type LIKE 'blood_%' ORDER BY id;", [user]))
          r['type'] as String
      ];

  test('bags: unique number (any case), expiry required and not past, collection before expiry', () async {
    final b = await bag('BAG-001', 'RBC', 'O+');
    expect([b['state'], b['usable'], b['receivedOn']], ['available', true, localDay()]);
    await bag('bag-001', 'RBC', 'O+', status: 409);
    await bag('BAG-OLD', 'RBC', 'O+', days: -1, status: 400);
    final r = await s.call('POST', '/api/blood/units', token: t['Lab'], body: {
      'unitNo': 'B2', 'component': 'FFP', 'group': 'A+', 'expiry': future(5), 'collectedOn': future(10),
    });
    expect((await s.json(r))['code'], 'bag_expiry_before_collection');
    final found = await s.json(await s.call('GET', '/api/blood/units/by-no/bag-001', token: t['Lab'])) as Map;
    expect(found['unitNo'], 'BAG-001');
    expect((await s.call('GET', '/api/blood/units/by-no/NOPE', token: t['Lab'])).statusCode, 404);
  });

  test('who may do what (role × route)', () async {
    final b = await bag('R1', 'FFP', 'AB+');
    for (final role in ['Admin', ...roles]) {
      // 1.16.0: the blood bank is the Lab's and Admin's; doctors see a
      // patient's blood (and ask for it) from the patient record only.
      final viewer = ['Admin', 'Lab'].contains(role);
      final worker = viewer;
      for (final path in ['/api/blood/dashboard', '/api/blood/units', '/api/blood/checks', '/api/blood/crossmatches',
        '/api/blood/requests', '/api/blood/settings']) {
        expect((await s.call('GET', path, token: t[role])).statusCode, viewer ? 200 : 403, reason: '$role $path');
      }
      for (final path in ['/api/blood/patients/P1', '/api/blood/requests?pid=P1']) {
        expect((await s.call('GET', path, token: t[role])).statusCode, viewer || role == 'Doctor' ? 200 : 403,
            reason: '$role $path');
      }
      expect((await s.call('GET', '/api/blood/log', token: t[role])).statusCode, role == 'Admin' ? 200 : 403, reason: '$role log');
      if (!worker) {
        expect((await post(role, '/api/blood/units', {'unitNo': 'X$role'})).$1, 403, reason: '$role add');
        expect((await post(role, '/api/blood/checks', {'fridge': 4})).$1, 403, reason: '$role check');
        expect((await post(role, '/api/blood/crossmatches', {'unitId': b['id']})).$1, 403, reason: '$role xm');
        expect((await post(role, '/api/blood/units/${b['id']}/issue', {'pid': 'P1'})).$1, 403, reason: '$role issue');
        expect((await post(role, '/api/blood/units/${b['id']}/discard', {'reason': 'other'})).$1, 403, reason: '$role discard');
      }
      expect((await s.call('PUT', '/api/blood/settings', token: t[role], body: {'xmValidHours': 48})).statusCode,
          role == 'Admin' ? 200 : 403, reason: '$role settings');
      expect((await post(role, '/api/blood/import', {'data': {}})).$1, role == 'Admin' ? 400 : 403, reason: '$role import');
      final requester = ['Admin', 'Doctor'].contains(role);
      expect((await post(role, '/api/blood/requests', {'pid': 'P1', 'component': 'RBC', 'bags': 1})).$1,
          requester ? 201 : 403, reason: '$role request');
    }
  });

  test('crossmatch → held → issue; incompatible and cancelled bags stay in stock; checked again at issue', () async {
    final oNeg = await bag('RBC-ON', 'RBC', 'O-', days: 10);
    final aPos = await bag('RBC-AP', 'RBC', 'A+', days: 5);
    // A blood request from the ward (emergency) — the Lab hears.
    var (code, req) = await post('Doctor', '/api/blood/requests',
        {'pid': 'P1', 'component': 'RBC', 'bags': 1, 'urgency': 'emergency', 'note': 'Hb 6'});
    expect(code, 201);
    expect(inbox('ulab'), ['blood_request']);
    expect(s.appDb.db.select("SELECT params FROM notifications WHERE type = 'blood_request';").single['params'], contains('emergency'));

    // A+ bag to an O+ patient: refused by the server whatever the test result.
    var (c1, r1) = await post('Lab', '/api/blood/crossmatches',
        {'unitId': aPos['id'], 'pid': 'P1', 'patientGroup': 'O+', 'method': 'gel', 'result': 'compatible'});
    expect([c1, r1['code']], [409, 'blood_incompatible']);
    // An incompatible test result: the bag stays in stock.
    var (c2, r2) = await post('Lab', '/api/blood/crossmatches',
        {'unitId': oNeg['id'], 'pid': 'P1', 'patientGroup': 'O+', 'method': 'ahg', 'result': 'incompatible'});
    expect([c2, r2['status']], [201, 'incompatible']);
    expect((await s.json(await s.call('GET', '/api/blood/units/by-no/RBC-ON', token: t['Lab'])))['status'], 'available');
    // The first crossmatch filled the patient's group.
    expect(s.appDb.db.select("SELECT blood_group FROM patients WHERE pid = 'P1';").single['blood_group'], 'O+');
    // A different group from the record is blocked.
    var (c3, r3) = await post('Lab', '/api/blood/crossmatches',
        {'unitId': oNeg['id'], 'pid': 'P1', 'patientGroup': 'O-', 'method': 'gel', 'result': 'compatible'});
    expect([c3, r3['code'], (r3['params'] as Map)['recorded']], [409, 'blood_group_mismatch', 'O+']);
    // Compatible: held for the patient; the requester hears.
    var (c4, x) = await post('Lab', '/api/blood/crossmatches',
        {'unitId': oNeg['id'], 'pid': 'P1', 'patientGroup': 'O+', 'method': 'gel', 'result': 'compatible'});
    expect([c4, x['status']], [201, 'reserved']);
    expect(inbox('udoctor'), ['blood_ready']);
    final held = await s.json(await s.call('GET', '/api/blood/units/by-no/RBC-ON', token: t['Lab'])) as Map;
    expect([held['status'], (held['crossmatch'] as Map)['pid']], ['reserved', 'P1']);
    // Red cells can't be issued directly, nor discarded while held.
    expect((await post('Lab', '/api/blood/units/${oNeg['id']}/issue', {'pid': 'P1', 'receivedBy': 'n'})).$2['code'],
        'bag_needs_crossmatch');
    expect((await post('Lab', '/api/blood/units/${oNeg['id']}/discard', {'reason': 'other'})).$2['code'], 'bag_reserved');
    // Cancel: back in stock. Crossmatch again, then issue.
    await post('Lab', '/api/blood/crossmatches/${x['id']}/cancel');
    expect((await s.json(await s.call('GET', '/api/blood/units/by-no/RBC-ON', token: t['Lab'])))['status'], 'available');
    (_, x) = await post('Lab', '/api/blood/crossmatches',
        {'unitId': oNeg['id'], 'pid': 'P1', 'patientGroup': 'O+', 'method': 'saline', 'result': 'compatible'});
    expect((await post('Lab', '/api/blood/crossmatches/${x['id']}/issue', {})).$2['code'], 'received_by_required');
    // Flagged since the crossmatch: refused at issue.
    s.appDb.db.execute("UPDATE blood_units SET flag_reason = 'clots' WHERE id = ?;", [oNeg['id']]);
    expect((await post('Lab', '/api/blood/crossmatches/${x['id']}/issue', {'receivedBy': 'Nurse Zainab'})).$2['code'],
        'bag_not_usable');
    s.appDb.db.execute('UPDATE blood_units SET flag_reason = NULL WHERE id = ?;', [oNeg['id']]);
    var (c5, issued) = await post('Lab', '/api/blood/crossmatches/${x['id']}/issue', {'receivedBy': 'Nurse Zainab'});
    expect([c5, issued['status']], [200, 'issued']);
    final u = await s.json(await s.call('GET', '/api/blood/units/by-no/RBC-ON', token: t['Lab'])) as Map;
    expect([u['status'], u['issuedPid'], u['issuedToNurse']], ['issued', 'P1', 'Nurse Zainab']);
    // The request is done once its bags are issued.
    final reqs = await s.json(await s.call('GET', '/api/blood/requests?status=all&pid=P1', token: t['Doctor'])) as List;
    expect([reqs.single['status'], reqs.single['issued']], ['done', 1]);
    final patient = await s.json(await s.call('GET', '/api/blood/patients/P1', token: t['Doctor'])) as Map;
    expect([patient['bloodGroup'], (patient['received'] as List).length, (patient['crossmatches'] as List).length], ['O+', 1, 3]);
    req = req;
  });

  test('FFP, platelets and cryo are issued directly; expired and flagged bags are blocked', () async {
    final ffp = await bag('FFP-1', 'FFP', 'A+', days: 100);
    final plt = await bag('PLT-1', 'PLT', 'B-', days: 3);
    final old = await bag('FFP-OLD', 'FFP', 'AB+', days: 1);
    s.appDb.db.execute("UPDATE blood_units SET expiry = ? WHERE id = ?;", [future(-2), old['id']]);
    // Patient P2 is O+: plasma from A is fine for an O patient? No: O patients get any plasma.
    expect((await post('Lab', '/api/blood/units/${ffp['id']}/issue', {'pid': 'P2', 'patientGroup': 'B+', 'receivedBy': 'n'})).$2['code'],
        'blood_incompatible');
    var (c, r) = await post('Lab', '/api/blood/units/${ffp['id']}/issue', {'pid': 'P2', 'patientGroup': 'O+', 'receivedBy': 'Nurse Ali'});
    expect([c, r['status']], [200, 'issued']);
    // Platelets are never blocked by group.
    expect((await post('Lab', '/api/blood/units/${plt['id']}/issue', {'pid': 'P2', 'receivedBy': 'Nurse Ali'})).$1, 200);
    expect((await post('Lab', '/api/blood/units/${old['id']}/issue', {'pid': 'P2', 'receivedBy': 'n'})).$2['code'], 'bag_not_usable');
    final units = await s.json(await s.call('GET', '/api/blood/units?status=expired', token: t['Lab'])) as List;
    expect([for (final u in units) u['unitNo']], ['FFP-OLD']);
    final (dc, d) = await post('Lab', '/api/blood/units/${old['id']}/discard', {'reason': 'expired', 'note': 'past date'});
    expect([dc, d['status'], d['discardReason']], [200, 'discarded', 'expired']);
  });

  test('daily check: problems flag the bag until re-checked OK; temperatures out of range alert Lab and Admin', () async {
    final a = await bag('C-1', 'RBC', 'O+');
    final b = await bag('C-2', 'FFP', 'O+');
    var dash = await s.json(await s.call('GET', '/api/blood/dashboard', token: t['Lab'])) as Map;
    expect([for (final x in dash['alerts'] as List) x['alert']], contains('no_check'));
    expect((await post('Lab', '/api/blood/checks', {'results': []})).$2['code'], 'fridge_required');
    // Admin does today's check; whoever did it is not told.
    final (c, r) = await post('Admin', '/api/blood/checks', {
      'fridge': 8.5,
      'freezer': -25,
      'results': [
        {'unitId': a['id'], 'result': 'hemolysis'},
        {'unitId': b['id'], 'result': 'ok'}
      ],
    });
    expect([c, r['bags'], (r['problems'] as List).length], [201, 2, 1]);
    expect(inbox('ulab'), ['blood_temp']);
    expect(inbox('admin'), isEmpty);
    final flagged = await s.json(await s.call('GET', '/api/blood/units/by-no/C-1', token: t['Lab'])) as Map;
    expect([flagged['state'], flagged['usable'], flagged['flagReason']], ['flagged', false, 'hemolysis']);
    dash = await s.json(await s.call('GET', '/api/blood/dashboard', token: t['Lab'])) as Map;
    final codes = [for (final x in dash['alerts'] as List) x['alert']];
    expect(codes, containsAll(['temp_fridge', 'flagged']));
    expect(codes, isNot(contains('no_check')));
    expect(dash['todayCheck'], isNotNull);
    await post('Lab', '/api/blood/units/${a['id']}/clear-flag');
    expect((await s.json(await s.call('GET', '/api/blood/units/by-no/C-1', token: t['Lab'])))['usable'], true);
    final checks = await s.json(await s.call('GET', '/api/blood/checks', token: t['Lab'])) as List;
    expect([checks.single['fridge'], (checks.single['problems'] as List).single['reason']], [8.5, 'hemolysis']);
  });

  test('dashboard stock against the minimum; low stock reminded once a day; settings checked', () async {
    await bag('S-1', 'RBC', 'O+');
    await bag('S-2', 'RBC', 'O+');
    final dash = await s.json(await s.call('GET', '/api/blood/dashboard', token: t['Lab'])) as Map;
    final oPos = ((dash['stock'] as Map)['RBC'] as Map)['O+'] as Map;
    expect([oPos['n'], oPos['min'], oPos['level']], [2, 6, 'low']);
    expect((((dash['stock'] as Map)['RBC'] as Map)['AB-'] as Map)['level'], 'none');
    expect(dash['available'], 2);
    for (var i = 0; i < 3; i++) {
      await s.call('GET', '/api/notifications', token: t['Lab']);
    }
    // RBC under the minimum for O+, O-, A+, A-, B+, B-, AB+ (AB- has no minimum): 7, once each.
    expect(inbox('ulab').where((x) => x == 'blood_low').length, 7);
    final bad = await s.call('PUT', '/api/blood/settings', token: s.admin, body: {'fridgeMin': 9, 'fridgeMax': 6});
    expect(bad.statusCode, 400);
    final ok = await s.json(await s.call('PUT', '/api/blood/settings', token: s.admin, body: {
      'minStock': {'RBC': {'O+': 1}},
      'xmValidHours': 48,
    })) as Map;
    expect([((ok['minStock'] as Map)['RBC'] as Map)['O+'], ok['xmValidHours'], (ok['shelfDays'] as Map)['PLT']], [1, 48, 5]);
  });

  test('issued bags and the crossmatch fee go on the stay invoice, never twice', () async {
    await s.call('POST', '/api/billing/services', token: s.admin, body: {'name': 'Red cells unit', 'price': 60000, 'bloodComponent': 'RBC'});
    await s.call('POST', '/api/billing/services', token: s.admin, body: {'name': 'Crossmatch', 'price': 10000, 'bloodComponent': 'XM'});
    final b = await bag('BILL-1', 'RBC', 'O+');
    final (_, x) = await post('Lab', '/api/blood/crossmatches',
        {'unitId': b['id'], 'pid': 'P1', 'patientGroup': 'O+', 'method': 'gel', 'result': 'compatible'});
    await post('Lab', '/api/blood/crossmatches/${x['id']}/issue', {'receivedBy': 'n'});
    for (var i = 0; i < 3; i++) {
      await s.call('GET', '/api/money/patients/P1/account', token: s.admin);
    }
    final lines = [
      for (final r in s.appDb.db.select("SELECT auto_source, line_total FROM invoice_items WHERE auto_source IS NOT NULL ORDER BY id;"))
        '${(r['auto_source'] as String).split(':').first}:${r['line_total']}'
    ];
    expect(lines, ['xm:10000', 'blood:60000']);
  });

  test('importing a Blood Bank Manager backup: preview, then bags, checks and crossmatches; never its users', () async {
    await bag('IMP-DUP', 'RBC', 'O+');
    final data = {
      'app': 'blood-bank-manager',
      'version': 2,
      'users': [
        {'username': 'old', 'hash': 'x', 'salt': 'y', 'role': 'admin'}
      ],
      'audit': [
        {'action': 'login'}
      ],
      'units': [
        {'id': 'u1', 'no': 'IMP-1', 'component': 'RBC', 'group': 'A+', 'expiry': future(10), 'status': 'reserved', 'location': 'F1'},
        {'id': 'u2', 'no': 'imp-dup', 'component': 'RBC', 'group': 'O+', 'expiry': future(10), 'status': 'available'},
        {'id': 'u3', 'no': 'IMP-3', 'component': 'FFP', 'group': 'B+', 'expiry': future(90), 'status': 'issued',
          'patientFile': 'P2', 'patientName': 'Somebody', 'ward': 'ICU', 'issuedAt': DateTime.now().toIso8601String()},
        {'id': 'u4', 'no': 'IMP-4', 'component': 'PLT', 'group': 'O-', 'expiry': future(2), 'status': 'quarantine',
          'flag': {'reason': 'clots'}},
        {'id': 'u5', 'no': '', 'component': 'RBC', 'group': 'O+', 'expiry': future(2)},
      ],
      'checks': [
        {'date': localDay(), 'ts': DateTime.now().toIso8601String(), 'user': 'tech', 'fridge': 4, 'freezer': -20, 'bags': 3, 'problems': []}
      ],
      'crossmatches': [
        {'unitId': 'u1', 'unitNo': 'IMP-1', 'patientFile': 'F-999', 'patientName': 'Text Only', 'patientGroup': 'A+',
          'method': 'gel', 'result': 'compatible', 'status': 'reserved', 'ts': DateTime.now().toIso8601String(), 'user': 'tech', 'ward': 'W2'}
      ],
    };
    final usersBefore = s.count('SELECT COUNT(*) FROM users;');
    var (c, r) = await post('Admin', '/api/blood/import', {'data': data, 'dryRun': true});
    expect([c, r['units'], r['skippedExisting'], r['invalid'], r['patientsMatched'], r['patientsAsText']], [200, 3, 1, 1, 1, 1]);
    expect(s.count('SELECT COUNT(*) FROM blood_units;'), 1, reason: 'a preview changes nothing');
    (c, r) = await post('Admin', '/api/blood/import', {'data': data, 'dryRun': false});
    expect(c, 200);
    expect(s.count('SELECT COUNT(*) FROM blood_units;'), 4);
    expect(s.count('SELECT COUNT(*) FROM blood_checks;'), 1);
    expect(s.count('SELECT COUNT(*) FROM users;'), usersBefore);
    final imp3 = await s.json(await s.call('GET', '/api/blood/units/by-no/IMP-3', token: t['Lab'])) as Map;
    expect([imp3['status'], imp3['issuedPid']], ['issued', 'P2']);
    final imp4 = await s.json(await s.call('GET', '/api/blood/units/by-no/IMP-4', token: t['Lab'])) as Map;
    expect([imp4['status'], imp4['flagReason']], ['available', 'clots']);
    final xm = s.appDb.db.select('SELECT pid, patient_name FROM blood_crossmatches;').single;
    expect([xm['pid'], xm['patient_name']], ['', 'Text Only (F-999)']);
    // Importing again adds nothing.
    (c, r) = await post('Admin', '/api/blood/import', {'data': data, 'dryRun': false});
    expect([r['units'], r['skippedExisting']], [0, 4]);
    expect((await post('Admin', '/api/blood/import', {'data': {'app': 'other'}})).$2['code'], 'blood_import_invalid');
  });

  test('the patient\'s blood group: Doctor and Lab set it, others can\'t; Admin logged', () async {
    for (final role in ['Admin', ...roles]) {
      final value = switch (role) { 'Admin' => 'B+', 'Doctor' => 'O-', 'Lab' => 'A+', _ => 'AB-' };
      final r = await s.call('PUT', '/api/patients/P2', token: t[role], body: {'bloodGroup': value});
      final ok = ['Admin', 'Doctor', 'Lab'].contains(role);
      expect(r.statusCode, ok ? 200 : 403, reason: role);
    }
    expect((await s.call('PUT', '/api/patients/P2', token: t['Lab'], body: {'bloodGroup': 'Z+'})).statusCode, 400);
    expect(s.count("SELECT COUNT(*) FROM edit_log WHERE details = 'bloodGroup';"), 1);
    final p = await s.json(await s.call('GET', '/api/patients/P2', token: t['Nurse'])) as Map;
    expect(p['bloodGroup'], 'A+');
  });
}
