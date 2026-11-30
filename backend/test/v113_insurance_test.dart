import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/routes/insurance_routes.dart' show importDaman;
import 'package:hospital_backend/utils/insurance.dart';

import 'helpers.dart';

/// 1.13.0, stage B: health insurance (الضمان الصحي) and the Insurance role.
void main() {
  late TestServer s;
  late Map<String, String> t;
  const roles = [
    'Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'RoomManager', 'Radiology', 'Accountant', 'Insurance',
  ];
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

  Map<String, Object?> kase({String name = 'سجى', num total = 1106, String? date, String? pid, String status = 'تم الرفع'}) => {
        'date': date ?? today(),
        'healthNo': '٤٧٣٢٥٩',
        'name': name,
        'insured': 'نفسه',
        'phone': '07701234567',
        'doctor': 'لميعة',
        'operation': 'قيصرية ثالثة',
        'status': status,
        'total': total,
        'labFee': 200,
        if (pid != null) 'pid': pid,
      };

  test('shares, needsReview and suggestFix match the insurance program', () {
    (double, double) sh(num total, num pct) {
      final r = insShares(total.toDouble(), pct.toDouble());
      return (r.dir, r.patient);
    }

    void check(Map c, bool review, Map? fix) {
      expect(insNeedsReview(c), review, reason: '$c');
      expect(insSuggestFix(c, 85), fix, reason: '$c');
    }

    // The program's own shares() for these totals and percentages.
    expect(sh(1106, 85), (940.1, 166));
    expect(sh(1000, 85), (850, 150));
    expect(sh(333, 85), (283.05, 50));
    expect(sh(1250.5, 90), (1125.45, 125));
    expect(sh(777, 80), (621.6, 155));
    expect(sh(0, 85), (0, 0));
    expect(sh(99999, 85), (84999.15, 15000));
    expect(sh(12345, 70), (8641.5, 3704));
    expect(sh(1, 85), (0.85, 0));
    expect(sh(455, 85), (386.75, 68));
    expect(sh(1500, 100), (1500, 0));
    expect(sh(2000, 0), (0, 2000));
    // Its needsReview() and suggestFix() for these cases (default 85 %).
    check({'total': 1106, 'dirShare': 940.1, 'patientShare': 166}, false, {'dirPct': 85, 'dirShare': 940.1, 'patientShare': 166, 'why': {'patientPct': 15}});
    check({'total': 1106, 'dirShare': 0, 'patientShare': 1660}, true, {'dirPct': 85, 'dirShare': 940.1, 'patientShare': 166, 'why': {'patientPct': 15}});
    check({'total': 1000, 'dirShare': 0, 'patientShare': 15000}, true, {'dirPct': 85, 'dirShare': 850, 'patientShare': 150, 'why': {'patientPct': 15}});
    check({'total': 1000, 'dirShare': 0, 'patientShare': 0}, true, {'dirPct': 85, 'dirShare': 850, 'patientShare': 150, 'why': {'defaultPct': 15}});
    check({'total': 0, 'dirShare': 0, 'patientShare': 0}, true, null);
    check({'total': 1000, 'dirShare': 500, 'patientShare': 100}, true, {'dirPct': 90, 'dirShare': 900, 'patientShare': 100, 'why': {'patientPct': 10}});
    check({'total': 2000, 'dirShare': 0, 'patientShare': 200}, true, {'dirPct': 90, 'dirShare': 1800, 'patientShare': 200, 'why': {'patientPct': 10}});
    check({'total': 2000, 'dirShare': 100, 'patientShare': 777}, true, null);
    check({'total': 1000, 'dirShare': 850, 'patientShare': 150}, false, {'dirPct': 85, 'dirShare': 850, 'patientShare': 150, 'why': {'patientPct': 15}});
    check({'total': 1000, 'dirShare': 850, 'patientShare': 151}, false, {'dirPct': 85, 'dirShare': 850, 'patientShare': 150, 'why': {'patientPct': 15}});
    check({'total': 1000, 'dirShare': 850, 'patientShare': 152}, true, null);
    check({'total': 1000, 'dirShare': 850, 'patientShare': 152, 'status': 'ملغاة'}, false, null);
    check({'total': 3000, 'dirShare': 0, 'patientShare': 1500}, true, {'dirPct': 50, 'dirShare': 1500, 'patientShare': 1500, 'why': {'patientPct': 50}});
    check({'total': 3000, 'dirShare': 0, 'patientShare': 4500000}, true, null);
    check({'total': '١٢٠٠', 'dirShare': '', 'patientShare': '١٨٠'}, true, {'dirPct': 85, 'dirShare': 1020, 'patientShare': 180, 'why': {'patientPct': 15}});
    expect(insNum('1,250.5'), 1250.5);
    expect(insNum('12abc'), 12);
    expect(insNum('abc'), 0);
  });

  test('only Insurance and Admin reach the section; Reception and Billing see a patient\'s cases (role × route)', () async {
    await s.addPatient('P1');
    final (_, made) = await call('Insurance', 'POST', '/api/insurance/cases', kase(pid: 'P1'));
    final n = (made as Map)['number'];
    for (final role in ['Admin', ...roles]) {
      final worker = role == 'Admin' || role == 'Insurance';
      for (final (m, path, body, ok) in [
        ('GET', '/api/insurance/settings', null, worker),
        ('PUT', '/api/insurance/settings', {'copies': 2}, worker),
        ('GET', '/api/insurance/catalog', null, worker),
        ('PUT', '/api/insurance/catalog', {'name': 'زائدة', 'total': 500}, worker),
        ('POST', '/api/insurance/catalog/delete', {'name': 'x'}, worker),
        ('GET', '/api/insurance/cases', null, worker),
        ('GET', '/api/insurance/cases/next', null, worker),
        ('GET', '/api/insurance/cases/$n', null, worker),
        ('POST', '/api/insurance/cases', kase(), worker),
        ('PUT', '/api/insurance/cases/$n', kase(pid: 'P1'), worker),
        ('POST', '/api/insurance/cases/$n/status', {'status': 'تم الرفع'}, worker),
        ('POST', '/api/insurance/cases/$n/whatsapp', null, worker),
        ('POST', '/api/insurance/cases/$n/printed', null, worker),
        ('GET', '/api/insurance/home', null, worker),
        ('GET', '/api/insurance/report', null, worker),
        ('GET', '/api/insurance/suggest', null, worker),
        ('GET', '/api/insurance/check', null, role == 'Admin'),
        ('POST', '/api/insurance/check/apply', {'all': true}, role == 'Admin'),
        ('POST', '/api/insurance/check/undo', null, role == 'Admin'),
        ('GET', '/api/insurance/trash', null, role == 'Admin'),
        ('GET', '/api/insurance/log', null, role == 'Admin'),
        ('POST', '/api/insurance/import', {'data': {'patients': []}}, role == 'Admin'),
        ('GET', '/api/insurance/patient/P1', null, ['Admin', 'Insurance', 'Reception', 'Billing'].contains(role)),
      ]) {
        final (code, _) = await call(role, m, path, body);
        expect(code < 400, ok, reason: '$role $m $path → $code');
        if (!ok) expect(code, 403, reason: '$role $m $path');
      }
    }
    // Delete and restore: Admin only.
    for (final role in roles) {
      expect((await call(role, 'POST', '/api/insurance/cases/$n/delete')).$1, 403, reason: role);
      expect((await call(role, 'POST', '/api/insurance/trash/$n/restore')).$1, 403, reason: role);
    }
    expect((await call('Admin', 'POST', '/api/insurance/cases/$n/delete')).$1, 200);
    expect((await call('Admin', 'POST', '/api/insurance/trash/$n/restore')).$1, 200);
    // The clerk may set the receipt's size, font and copies, not the percentage.
    expect((await call('Insurance', 'PUT', '/api/insurance/settings', {'dirPct': 50})).$1, 403);
    expect((await call('Admin', 'PUT', '/api/insurance/settings', {'dirPct': 80})).$2['dirPct'], 80);
    // Admin can switch the section off for the role.
    await call('Admin', 'PUT', '/api/admin/roles/Insurance/access', {'insurance': false});
    final (code, err) = await call('Insurance', 'GET', '/api/insurance/home');
    expect([code, err['code']], [403, 'feature_off']);
  });

  test('a case: the server numbers it, works out the shares, logs every change', () async {
    final (code, c) = await call('Insurance', 'POST', '/api/insurance/cases', kase());
    expect(code, 201);
    expect(c['number'], 1);
    expect([c['dirPct'], c['dirShare'], c['patientShare'], c['labFee'], c['healthNo']], [85, 940.1, 166, 200, '473259']);
    expect(c['needsReview'], false);
    // A number sent by the app is ignored: the server gives the next one.
    final (_, c2) = await call('Insurance', 'POST', '/api/insurance/cases', {...kase(), 'number': 99, 'dirPct': 90, 'total': '١٠٠٠'});
    expect([c2['number'], c2['dirShare'], c2['patientShare']], [2, 900, 100]);
    // Missing name / total.
    final (bad, e) = await call('Insurance', 'POST', '/api/insurance/cases', {...kase(), 'name': ' ', 'total': ''});
    expect([bad, e['code'], e['params']['fields']], [400, 'ins_fields_required', ['name', 'total']]);
    expect((await call('Insurance', 'POST', '/api/insurance/cases', {...kase(), 'status': 'x'})).$1, 400);
    expect((await call('Insurance', 'POST', '/api/insurance/cases', {...kase(), 'date': 'tomorrow'})).$1, 400);
    // Edit. 1.17.0: a change of the amount waits for Admin, then is made
    // as the clerk's.
    final (asked, ch) = await call('Insurance', 'PUT', '/api/insurance/cases/1', {...kase(), 'total': 2000});
    expect(asked, 202);
    expect((await call('Admin', 'POST', '/api/changes/${ch['change']['id']}/decide', {'decision': 'approve'})).$1, 200);
    final (_, ed) = await call('Insurance', 'GET', '/api/insurance/cases/1');
    expect([ed['total'], ed['dirShare'], ed['patientShare'], ed['updatedBy']], [2000, 1700, 300, 'uinsurance']);
    // Deleted numbers are never given again; restore brings the case back.
    await call('Admin', 'POST', '/api/insurance/cases/2/delete');
    expect((await call('Insurance', 'GET', '/api/insurance/cases/2')).$1, 404);
    expect((await call('Insurance', 'GET', '/api/insurance/cases/next')).$2['number'], 3);
    final (_, c3) = await call('Insurance', 'POST', '/api/insurance/cases', kase());
    expect(c3['number'], 3);
    final (_, trash) = await call('Admin', 'GET', '/api/insurance/trash');
    expect([for (final x in trash) x['number']], [2]);
    await call('Admin', 'POST', '/api/insurance/trash/2/restore');
    expect((await call('Insurance', 'GET', '/api/insurance/cases/2')).$1, 200);
    final (_, log) = await call('Admin', 'GET', '/api/insurance/log');
    expect([for (final l in log) l['action']].reversed, ['create', 'create', 'edit', 'delete', 'create', 'restore']);
    expect((log as List).firstWhere((l) => l['action'] == 'edit')['before']['total'], 1106);
  });

  test('approved or cancelled → Billing is told; WhatsApp only marks the case', () async {
    await s.addPatient('P7');
    final (_, c) = await call('Insurance', 'POST', '/api/insurance/cases', kase(pid: 'P7'));
    final n = c['number'];
    await call('Insurance', 'POST', '/api/insurance/cases/$n/status', {'status': 'تم الموافقة'});
    // 1.17.0: cancelling waits for Admin.
    final (_, cancel) = await call('Insurance', 'POST', '/api/insurance/cases/$n/status', {'status': 'ملغاة'});
    await call('Admin', 'POST', '/api/changes/${cancel['change']['id']}/decide', {'decision': 'approve'});
    List<String> notes(String user) => [
          for (final r in s.appDb.db.select(
              "SELECT type FROM notifications WHERE username = ? AND type LIKE 'insurance_%' ORDER BY id;", [user]))
            r['type'] as String
        ];
    expect(notes('ubilling'), ['insurance_approved', 'insurance_cancelled']);
    expect(notes('ureception'), isEmpty);
    expect(notes('uinsurance'), isEmpty);
    expect(
        jsonDecode(s.appDb.db.select("SELECT params FROM notifications WHERE type = 'insurance_approved';").single['params'] as String),
        {'number': n, 'name': 'سجى'});
    // Admin's switch turns it off.
    expect((await call('Admin', 'PUT', '/api/notifications/settings', {'insurance_approved': false})).$1, 200);
    await call('Admin', 'POST', '/api/insurance/cases/$n/status', {'status': 'تم الموافقة'});
    expect(notes('ubilling').length, 2);
    // WhatsApp: the app opens the message; the server only records it.
    expect(c['waAt'], isNull);
    final (_, w) = await call('Insurance', 'POST', '/api/insurance/cases/$n/whatsapp');
    expect(w['waAt'], isNotNull);
    // The patient record's card: status and shares, not the phone.
    final (_, card) = await call('Reception', 'GET', '/api/insurance/patient/P7');
    expect((card as List).single.keys, containsAll(['number', 'status', 'total', 'dirShare', 'patientShare']));
    expect((card.single as Map).containsKey('phone'), isFalse);
    // Invoices are not touched.
    expect(s.count('SELECT COUNT(*) FROM invoices;'), 0);
  });

  test('home, search and reports leave cancelled cases out of the money', () async {
    final d = today();
    await call('Insurance', 'POST', '/api/insurance/cases', kase(total: 1000));
    await call('Insurance', 'POST', '/api/insurance/cases', {...kase(total: 2000), 'doctor': 'هدى', 'phone': ''});
    await call('Insurance', 'POST', '/api/insurance/cases', kase(total: 5000, status: 'ملغاة'));
    await call('Insurance', 'POST', '/api/insurance/cases', kase(total: 3000, date: '2020-01-05'));
    final (_, h) = await call('Insurance', 'GET', '/api/insurance/home');
    expect(h['today'], {'count': 2, 'cancelled': 1, 'total': 3000, 'dirShare': 2550, 'patientShare': 450, 'labFee': 400});
    expect((h['days'] as List).length, 14);
    expect(h['days'].last, {'date': d, 'count': 2});
    expect(h['topDoctors'], [
      {'name': 'لميعة', 'count': 1},
      {'name': 'هدى', 'count': 1}
    ]);
    expect(h['alerts'], {'noWhatsapp': 1});
    final (_, ha) = await call('Admin', 'GET', '/api/insurance/home');
    expect(ha['alerts'], {'noWhatsapp': 1, 'needsReview': 0});
    final (_, sr) = await call('Insurance', 'GET', '/api/insurance/cases?q=${Uri.encodeQueryComponent('هدى')}');
    expect([for (final c in sr['cases']) c['total']], [2000]);
    final (_, sr2) = await call('Insurance', 'GET', '/api/insurance/cases?from=2020-01-01&to=2020-12-31');
    expect(sr2['totals']['total'], 3000);
    final (_, sr3) = await call('Insurance', 'GET', '/api/insurance/cases?status=${Uri.encodeQueryComponent('ملغاة')}');
    expect(sr3['matched'], 1);
    final (_, r) = await call('Insurance', 'GET', '/api/insurance/report?from=$d&to=$d');
    expect(r['totals']['count'], 2);
    expect([for (final g in r['byDoctor']) g['key']], ['هدى', 'لميعة']);
    expect(r['byOperation'].single['total'], 3000);
  });

  test('the price list fills, and the amount check fixes and undoes', () async {
    // Admin's (the clerk's wait for Admin since 1.17.0, see v117_approvals_test).
    await call('Admin', 'PUT', '/api/insurance/catalog', {'name': 'زائدة دودية', 'total': 750, 'labFee': 50});
    final (_, cat) = await call('Admin', 'PUT', '/api/insurance/catalog', {'name': 'زائدة دودية', 'total': 800, 'labFee': ''});
    expect(cat, [
      {'name': 'زائدة دودية', 'total': 800, 'labFee': null}
    ]);
    final (_, sg) = await call('Insurance', 'GET', '/api/insurance/suggest');
    expect(sg['operations'], contains('زائدة دودية'));
    // Imported figures that don't add up.
    for (final (n, total, dir, pat) in [(10, 1106, 0, 1660), (11, 1000, 500, 152), (12, 1000, 850, 150)]) {
      s.appDb.db.execute(
          "INSERT INTO ins_cases (number, day, patient, status, total, dir_share, patient_share, created_by) "
          "VALUES (?, '2026-01-01', 'x', 'تم الرفع', ?, ?, ?, 'imp');",
          [n, total, dir, pat]);
    }
    final (_, chk) = await call('Admin', 'GET', '/api/insurance/check');
    expect([for (final e in chk['cases']) e['case']['number']], [10, 11]);
    expect(chk['cases'][0]['fix'], {
      'dirPct': 85, 'dirShare': 940.1, 'patientShare': 166, 'why': {'patientPct': 15}
    });
    expect(chk['cases'][1]['fix'], isNull);
    expect([chk['fixable'], chk['undoable']], [1, 0]);
    expect((await call('Admin', 'POST', '/api/insurance/check/apply', {'all': true})).$2, {'fixed': 1});
    final (_, c10) = await call('Admin', 'GET', '/api/insurance/cases/10');
    expect([c10['dirShare'], c10['patientShare'], c10['needsReview'], c10['fixed']], [940.1, 166, false, true]);
    expect((await call('Admin', 'GET', '/api/insurance/check')).$2['undoable'], 1);
    expect((await call('Admin', 'POST', '/api/insurance/check/undo')).$2, {'undone': 1});
    final (_, back) = await call('Admin', 'GET', '/api/insurance/cases/10');
    expect([back['dirPct'], back['dirShare'], back['patientShare'], back['fixed']], [null, 0, 1660, false]);
    // One at a time.
    expect((await call('Admin', 'POST', '/api/insurance/check/apply', {'numbers': [11]})).$2, {'fixed': 0});
    expect((await call('Admin', 'POST', '/api/insurance/check/apply', {'numbers': [10]})).$2, {'fixed': 1});
  });

  test('daman-data.json import: cases, price list, settings; never users; the series goes on', () async {
    await s.addPatient('PX', extra: {'pName': 'زينب علي', 'phone': '0770 111 2222'});
    final (_, own) = await call('Insurance', 'POST', '/api/insurance/cases', kase());
    expect(own['number'], 1);
    final data = {
      'patients': [
        {'id': 1, 'name': 'clash', 'total': 10, 'date': '2025-01-01'},
        {
          'id': 775, 'name': 'زينب علي', 'phone': '07701112222', 'total': 1106, 'dirPct': 85, 'dirShare': 940.1, //
          'patientShare': 166, 'labFee': '', 'status': 'تم الموافقة', 'date': '2025-03-04', 'user': 'old',
          'createdAt': '2025-03-04T08:00:00.000Z', 'waAt': '2025-03-04T09:00:00.000Z',
        },
        {'id': 776, 'name': 'سجى', 'total': 1000, 'dirShare': 0, 'patientShare': 15000, 'date': '2025-03-05', 'status': '??'},
        {'id': 0, 'name': 'bad'},
      ],
      'trash': [
        {'rec': {'id': 900, 'name': 'gone'}}
      ],
      'catalog': [
        {'name': 'قيصرية', 'total': 1106, 'labFee': 200}
      ],
      'settings': {'hospital': 'مستشفى تجريبي', 'dirPct': 80, 'paperW': 148, 'waMode': 'app'},
      'users': [
        {'name': 'imported', 'role': 'Admin', 'salt': 'x', 'hash': 'y'}
      ],
      'audit': [
        {'user': 'imported', 'status': 'x', 'at': '2025-01-01'}
      ],
    };
    final usersBefore = s.count('SELECT COUNT(*) FROM users;');
    final (_, dry) = await call('Admin', 'POST', '/api/insurance/import', {'data': data, 'dryRun': true});
    expect(dry['toImport'], 2);
    expect([dry['existing'], dry['invalid'], dry['linked'], dry['catalog'], dry['nextNumber'], dry['needsReview']],
        [1, 1, 1, 1, 901, 1]);
    expect(s.count('SELECT COUNT(*) FROM ins_cases;'), 1);
    final (_, done) = await call('Admin', 'POST', '/api/insurance/import', {'data': data, 'dryRun': false, 'withSettings': true});
    expect([done['imported'], done['nextNumber'], done['settingsImported']], [2, 901, true]);
    expect(s.count('SELECT COUNT(*) FROM users;'), usersBefore);
    expect(s.count("SELECT COUNT(*) FROM users WHERE username = 'imported';"), 0);
    final (_, c) = await call('Admin', 'GET', '/api/insurance/cases/775');
    expect([c['pid'], c['status'], c['labFee'], c['createdBy'], c['source'], c['waAt']],
        ['PX', 'تم الموافقة', null, 'old', 'daman', '2025-03-04 09:00:00']);
    expect((await call('Admin', 'GET', '/api/insurance/cases/776')).$2['status'], 'تم الرفع');
    expect((await call('Admin', 'GET', '/api/insurance/cases/1')).$2['name'], 'سجى');
    final (_, st) = await call('Admin', 'GET', '/api/insurance/settings');
    expect([st['hospital'], st['dirPct'], st['paperW'], st['paperH']], ['مستشفى تجريبي', 80, 148, 100]);
    expect((await call('Insurance', 'POST', '/api/insurance/cases', kase())).$2['number'], 901);
    // Again: nothing new.
    final (_, again) = await call('Admin', 'POST', '/api/insurance/import', {'data': data, 'dryRun': false});
    expect([again['imported'], again['existing']], [0, 3]);
    expect((await call('Admin', 'POST', '/api/insurance/import', {'data': {'x': 1}})).$2['code'], 'ins_import_invalid');
    expect(importDaman(s.appDb.db, {'patients': []}, dryRun: true, withSettings: false, by: 'a')['cases'], 0);
  });

  test('each role reads its own home numbers (1.13.0 look); the default look is Insurance blue', () async {
    await call('Insurance', 'POST', '/api/insurance/cases', kase());
    for (final role in ['Admin', ...roles]) {
      final (code, b) = await call(role, 'GET', '/api/home-stats');
      expect(code, 200, reason: role);
      expect(b['role'], role);
    }
    expect((await call('Insurance', 'GET', '/api/home-stats')).$2['metrics'], {'casesToday': 1, 'casesThisMonth': 1});
    expect((await call('Writer', 'GET', '/api/home-stats')).$2['metrics'].keys, ['lettersToday', 'drafts', 'licensesDue']);
    expect((await s.call('GET', '/api/home-stats')).statusCode, 401);
    expect((await call('Reception', 'GET', '/api/settings/branding')).$2['brandColor'], 'clinic');
  });

  test('an older database gets the Insurance role (users table rebuilt, accounts kept)', () async {
    final dir = await Directory.systemTemp.createTemp('ins_roles');
    final path = '${dir.path}/t.db';
    try {
      var db = AppDatabase.open(path: path);
      // Make the users table look like 1.12's (no Insurance in the CHECK).
      db.db.execute('PRAGMA foreign_keys = OFF;');
      final old = db.db.select("SELECT sql FROM sqlite_master WHERE name = 'users';").single['sql'] as String;
      db.db.execute('ALTER TABLE users RENAME TO users_old;');
      db.db.execute(old.replaceAll(", 'Insurance'", ''));
      db.db.execute('INSERT INTO users SELECT * FROM users_old;');
      db.db.execute('DROP TABLE users_old;');
      expect(db.db.select("SELECT sql FROM sqlite_master WHERE name = 'users';").single['sql'], isNot(contains('Insurance')));
      final ids = db.db.select('SELECT id, username, password_hash FROM users ORDER BY id;').map((r) => '$r').toList();
      db.close();
      db = AppDatabase.open(path: path);
      expect(db.db.select("SELECT sql FROM sqlite_master WHERE name = 'users';").single['sql'], contains("'Insurance'"));
      expect(db.db.select('SELECT id, username, password_hash FROM users ORDER BY id;').map((r) => '$r').toList(), ids);
      db.db.execute("INSERT INTO users (username, password_hash, role) VALUES ('ins', 'h', 'Insurance');");
      db.close();
    } finally {
      await dir.delete(recursive: true);
    }
  });
}

String today() {
  final d = DateTime.now();
  return '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
}
