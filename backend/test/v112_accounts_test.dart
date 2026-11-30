import 'dart:convert';

import 'package:test/test.dart';

import 'package:hospital_backend/utils/accounts.dart';

import 'helpers.dart';

/// 1.12.0, stage A: the Accountant role and the Accounts module (the old
/// revenue distribution program).
void main() {
  late TestServer s;
  late Map<String, String> t;
  const roles = ['Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'RoomManager', 'Radiology', 'Accountant'];
  setUp(() async {
    s = await TestServer.start();
    t = {'Admin': s.admin};
    for (final r in roles) {
      t[r] = await s.makeUser('u${r.toLowerCase()}', r);
    }
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String role, String m, String path, [Object? body]) async {
    final r = await s.call(m, path, token: t[role], body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  Map<String, Object?> ops({int? number, String patient = 'Ali Hasan', Map<String, num>? amounts, num perc = 10}) => {
        if (number != null) 'number': number,
        'date': '2026-10-01',
        'tableNo': 'T-5',
        'patient': patient,
        'job': 'Teacher',
        'opName': 'Appendectomy',
        'surgeon': 'Dr Karim',
        'anesth': 'Dr Huda',
        'din': '2026-09-28',
        'dout': '2026-10-01',
        'days': 3,
        'amounts': amounts ??
            {'AA': 500000, 'B': 100000, 'C': 200000, 'D': 50000, 'E': 25000, 'F': 10000, 'G': 0, 'H': 75000, 'I': 0, 'II': 0, //
              'J': 30000, 'K': 150000, 'L': 40000},
        'perc': perc,
      };

  test('opsCalc gives the same totals as the old program', () {
    // Worked out by the old program's own opsCalc for these amounts.
    expect(
        opsCalc({'AA': 500000, 'B': 100000, 'C': 200000, 'D': 50000, 'E': 25000, 'F': 10000, 'G': 0, 'H': 75000, 'I': 0, 'II': 0, //
          'J': 30000, 'K': 150000, 'L': 40000}, 10),
        {'T1': 1180000, 'T2': 980000, 'CC': 20000, 'T3': 1000000, 'T4': 180000});
    expect(opsCalc({'C': 100}, 1), {'T1': 100, 'T2': 0, 'CC': 1, 'T3': 1, 'T4': 99});
    expect(opsCalc(const {}, null), {'T1': 0, 'T2': 0, 'CC': 0, 'T3': 0, 'T4': 0});
  });

  test('only the Accountant and Admin reach the module (role × route)', () async {
    final (_, made) = await call('Accountant', 'POST', '/api/accounts/sheets/ops', ops());
    final n = (made as Map)['number'];
    for (final role in ['Admin', ...roles]) {
      final ok = role == 'Admin' || role == 'Accountant';
      for (final (m, path, body) in [
        ('GET', '/api/accounts/settings', null),
        ('PUT', '/api/accounts/settings', {'perc': 1}),
        ('GET', '/api/accounts/sheets/ops', null),
        ('GET', '/api/accounts/sheets/cath/next', null),
        ('GET', '/api/accounts/sheets/ops/$n', null),
        ('PUT', '/api/accounts/sheets/ops/$n', ops()),
        ('GET', '/api/accounts/suggest', null),
      ]) {
        expect((await call(role, m, path, body)).$1, ok ? isNot(403) : 403, reason: '$role $m $path');
      }
      expect((await call(role, 'POST', '/api/accounts/sheets/endo', {'patient': 'x', 'doc': 'y'})).$1, ok ? 201 : 403,
          reason: '$role create');
      // Delete, the log and the import: Admin only.
      for (final (m, path, body) in [
        ('GET', '/api/accounts/log', null),
        ('POST', '/api/accounts/import', {'data': {'ops': []}}),
      ]) {
        expect((await call(role, m, path, body)).$1, role == 'Admin' ? 200 : 403, reason: '$role $m $path');
      }
      if (role != 'Admin') {
        expect((await call(role, 'POST', '/api/accounts/sheets/ops/$n/delete', {'reason': 'x'})).$1, 403, reason: '$role delete');
      }
    }
  });

  test('sheets: numbers per kind, totals, a taken number is refused, required fields', () async {
    final (c1, a) = await call('Accountant', 'POST', '/api/accounts/sheets/ops', ops());
    expect(c1, 201);
    expect(a, containsPair('number', 1));
    expect(a, containsPair('T1', 1180000));
    expect(a, containsPair('CC', 20000));
    expect(a, containsPair('T4', 180000));
    expect(a, containsPair('total', 1180000));
    expect((await call('Accountant', 'GET', '/api/accounts/sheets/ops/next')).$2, {'number': 2});
    // Each kind has its own series.
    expect((await call('Accountant', 'GET', '/api/accounts/sheets/cath/next')).$2, {'number': 1});
    final (c2, dup) = await call('Accountant', 'POST', '/api/accounts/sheets/ops', ops(number: 1));
    expect([c2, (dup as Map)['code'], (dup['params'] as Map)['next']], [409, 'acc_number_taken', 2]);
    final (c3, miss) = await call('Accountant', 'POST', '/api/accounts/sheets/ops', {'patient': 'x'});
    expect([c3, (miss as Map)['code'], (miss['params'] as Map)['fields']], [400, 'acc_fields_required', ['opName', 'surgeon']]);
    // A number chosen by hand continues the series after it.
    expect((await call('Accountant', 'POST', '/api/accounts/sheets/ops', ops(number: 40))).$1, 201);
    expect((await call('Accountant', 'GET', '/api/accounts/sheets/ops/next')).$2, {'number': 41});

    final (c4, cath) = await call('Accountant', 'POST', '/api/accounts/sheets/cath', {
      'date': '2026-10-02',
      'patient': 'Sara',
      'diag': 'IHD',
      'doc': 'Dr Laith',
      'amounts': [100000, 50000, 40000, 0, 0, 0, 300000, 200000, 0],
    });
    expect([c4, (cath as Map)['total'], cath['number']], [201, 690000, 1]);
    final (c5, supp) = await call('Accountant', 'POST', '/api/accounts/sheets/supp', {
      'patient': 'Omar',
      'doc': 'Dr Ali',
      'items': [
        {'name': 'سكرين', 'price': 150000},
        {'name': '', 'price': 0},
        {'name': 'Q Wire', 'price': 25000}
      ],
    });
    expect([c5, (supp as Map)['total'], (supp['items'] as List).length], [201, 175000, 2]);
    expect((await call('Accountant', 'POST', '/api/accounts/sheets/supp', {'patient': 'Omar', 'doc': 'Dr Ali', 'items': []})).$1, 400);
  });

  test('lists filter like the old program; edits and deletes are logged', () async {
    await call('Accountant', 'POST', '/api/accounts/sheets/ops', ops());
    await call('Accountant', 'POST', '/api/accounts/sheets/ops', {...ops(patient: 'Zainab'), 'surgeon': 'Dr Layla', 'date': '2026-10-05'});
    await call('Accountant', 'POST', '/api/accounts/sheets/ops', {...ops(patient: 'Hussein'), 'date': '2026-11-01'});
    Future<List> list(String q) async => (await call('Accountant', 'GET', '/api/accounts/sheets/ops$q')).$2 as List;
    expect((await list('')).length, 3);
    expect((await list('?surgeon=Layla')).single['patient'], 'Zainab');
    expect((await list('?from=2026-10-02&to=2026-10-31')).single['patient'], 'Zainab');
    expect((await list('?number=3')).single['patient'], 'Hussein');
    expect((await list('?patient=ain')).single['patient'], 'Zainab');
    // Totals add up across the list.
    final all = await list('');
    expect(all.fold<num>(0, (a, r) => a + (r['T1'] as num)), 3 * 1180000);

    // 1.17.0: the Accountant's edit waits for Admin's approval.
    final asked = await s.approved(s.call('PUT', '/api/accounts/sheets/ops/1',
        token: t['Accountant'], body: {...ops(), 'amounts': {'AA': 1000}}));
    final edited = await s.json(asked) as Map;
    expect([asked.statusCode, edited['T1'], edited['updatedBy']], [200, 1000, 'uaccountant']);
    expect((await call('Admin', 'POST', '/api/accounts/sheets/ops/1/delete', {})).$2['code'], 'reason_required');
    expect((await call('Admin', 'POST', '/api/accounts/sheets/ops/1/delete', {'reason': 'Entered twice'})).$1, 200);
    expect((await call('Admin', 'GET', '/api/accounts/sheets/ops/1')).$1, 404);
    final log = (await call('Admin', 'GET', '/api/accounts/log')).$2 as List;
    final del = log.firstWhere((l) => l['action'] == 'delete');
    expect([del['reason'], del['number'], (del['before'] as Map)['amounts']['AA']], ['Entered twice', 1, 1000]);
    final edit = log.firstWhere((l) => l['action'] == 'edit');
    expect([(edit['before'] as Map)['amounts']['AA'], (edit['after'] as Map)['amounts']['AA']], [500000, 1000]);
    final sug = (await call('Accountant', 'GET', '/api/accounts/suggest')).$2 as Map;
    expect(sug['surgeon'], containsAll(['Dr Karim', 'Dr Layla']));
  });

  test('settings: labels, materials and the default %', () async {
    final (_, d) = await call('Accountant', 'GET', '/api/accounts/settings');
    expect((d as Map)['opsLabels']['AA'], 'الطبيب الجراح');
    expect(d['materials'], contains('Q Wire'));
    expect(d['perc'], 1);
    final (c, saved) = await call('Accountant', 'PUT', '/api/accounts/settings', {
      'opsLabels': {'AA': 'الجراح'},
      'materials': ['A', 'B'],
      'perc': 5,
    });
    expect([c, (saved as Map)['opsLabels']['AA'], saved['opsLabels']['B'], saved['materials'], saved['perc']],
        [200, 'الجراح', 'مساعد الجراح', ['A', 'B'], 5]);
    // A new operation sheet without a % takes the default.
    final m = Map.of(ops())..remove('perc');
    expect((await call('Accountant', 'POST', '/api/accounts/sheets/ops', m)).$2['perc'], 5);
    expect((await call('Accountant', 'PUT', '/api/accounts/settings', {'perc': 150})).$1, 400);
  });

  test('a patient fills the sheet: name, doctor, dates, days, and the OR booking', () async {
    await s.addPatient('P9', extra: {'pName': 'Test Nine', 'doctorName': 'Dr Karim', 'surgType': 'Hernia', 'drAnest': 'Dr Huda'});
    final (c, p) = await call('Accountant', 'GET', '/api/accounts/prefill/P9');
    expect(c, 200);
    expect(p, containsPair('patient', 'Test Nine'));
    expect(p, containsPair('surgeon', 'Dr Karim'));
    expect(p, containsPair('anesth', 'Dr Huda'));
    expect(p, containsPair('opName', 'Hernia'));
    expect((p as Map)['din'], isNotNull);
    expect((await call('Accountant', 'GET', '/api/accounts/prefill/NOPE')).$1, 404);
    // A sheet linked to the patient keeps the link.
    final (_, sheet) = await call('Accountant', 'POST', '/api/accounts/sheets/ops', {...ops(patient: 'Test Nine'), 'pid': 'P9'});
    expect((sheet as Map)['pid'], 'P9');
  });

  test('import: the old backup or Access data, merged by number, clashes listed, never users', () async {
    await call('Accountant', 'POST', '/api/accounts/sheets/ops', ops(number: 2));
    final data = {
      'app': 'doctor-cash',
      'kind': 'backup',
      'users': [
        {'name': 'x', 'pass': 'never-read', 'admin': true}
      ],
      'settings': {
        'opsLabels': {'K': 'المستشفى (قديم)'},
        'materials': ['M1', 'M2'],
      },
      'ops': [
        {'id': 1, 'date': '2025-01-02', 'patient': 'Old A', 'opName': 'X', 'surgeon': 'S', 'AA': 1000, 'C': 500, 'perc': 1},
        {'id': 2, 'date': '2025-01-03', 'patient': 'Old B', 'opName': 'Y', 'surgeon': 'S', 'AA': 2000},
        {'id': 3, 'patient': ''},
      ],
      'cath': [
        {'id': 7, 'date': '2025-02-01', 'patient': 'C1', 'doc': 'D', 's': [1, 2, 3]}
      ],
      'endo': [],
      'supp': [
        {'id': 4, 'date': '2025-03-01', 'patient': 'S1', 'doc': 'D', 'items': [{'name': 'سكرين', 'price': 9000}]}
      ],
    };
    final (c1, prev) = await call('Admin', 'POST', '/api/accounts/import', {'data': data, 'dryRun': true});
    expect(c1, 200);
    expect(prev, containsPair('ops', 1));
    expect(prev, containsPair('cath', 1));
    expect(prev, containsPair('supp', 1));
    expect((prev as Map)['clashes']['ops'], [2]);
    expect(prev['invalid']['ops'], 1);
    expect(prev['settings'], isTrue);
    // Nothing written by the preview.
    expect((await call('Admin', 'GET', '/api/accounts/sheets/ops')).$2, hasLength(1));
    final (c2, _) = await call('Admin', 'POST', '/api/accounts/import', {'data': data, 'dryRun': false});
    expect(c2, 200);
    final opsList = (await call('Admin', 'GET', '/api/accounts/sheets/ops')).$2 as List;
    expect(opsList.map((r) => r['patient']), ['Old A', 'Ali Hasan']);
    expect(opsList.first['T1'], 1500);
    expect(((await call('Admin', 'GET', '/api/accounts/sheets/cath/7')).$2 as Map)['amounts'], [1, 2, 3, 0, 0, 0, 0, 0, 0]);
    expect((await call('Admin', 'GET', '/api/accounts/sheets/ops/next')).$2, {'number': 3});
    final st = (await call('Admin', 'GET', '/api/accounts/settings')).$2 as Map;
    expect([st['opsLabels']['K'], st['materials']], ['المستشفى (قديم)', ['M1', 'M2']]);
    // Its users never come in.
    final users = (await call('Admin', 'GET', '/api/users')).$2 as List;
    expect(users.any((u) => u['username'] == 'x'), isFalse);
    expect((await call('Admin', 'POST', '/api/accounts/import', {'data': {'foo': 1}})).$2['code'], 'acc_import_invalid');
  });
}
