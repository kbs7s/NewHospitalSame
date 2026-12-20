import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'idem.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/security/crypto_box.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';

/// Backups and restore, end to end on a throwaway database file in a
/// temp folder (never hospital.db).
void main() {
  late Directory dir;
  late AppDatabase appDb;
  late SessionStore sessions;
  late Handler handler;
  late String admin;

  Future<Response> call(String method, String path, {String? token, Object? body}) async =>
      handler(Request(method, Uri.parse('http://localhost$path'),
          headers: {
            'content-type': 'application/json',
            ...idem(method),
            if (token != null) 'authorization': 'Bearer $token',
          },
          body: body == null ? null : jsonEncode(body)));
  Future<dynamic> json(Response r) async => jsonDecode(await r.readAsString());

  Future<String> login(String user, String pass) async {
    final r = await call('POST', '/api/login', body: {'username': user, 'password': pass});
    expect(r.statusCode, 200);
    final token = (await json(r))['token'] as String;
    // 1.30.0: step-up right away (these tests reset passwords, delete
    // users and refund); security_test.dart checks the gate itself.
    final up = await call('POST', '/api/security/step-up', token: token, body: {'password': pass});
    expect(up.statusCode, 200, reason: 'step-up $user');
    return token;
  }

  Future<void> addPatient(String pid) async => expect(
      (await call('POST', '/api/patients', token: admin, body: {'pid': pid, 'pName': 'Patient $pid'}))
          .statusCode,
      201);

  Future<List<String>> pids() async =>
      [for (final p in await json(await call('GET', '/api/patients', token: admin)) as List) p['pid'] as String]
        ..sort();

  setUpAll(() => Passwords.iterations = 1000);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hospital_restore_');
    appDb = AppDatabase.open(path: '${dir.path}/live.db', backupDir: '${dir.path}/backups');
    appDb.putSetting('sec_passwordMinLength', '1');
    sessions = SessionStore(appDb.db);
    handler = buildHandler(appDb, sessions, logging: false);
    appDb.db.execute(
        "UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'admin';",
        [Passwords.hash('admin-pw')]);
    admin = await login('admin', 'admin-pw');
  });

  tearDown(() async {
    appDb.close();
    await dir.delete(recursive: true);
  });

  test('restore brings back the old data, keeps a safety copy and signs everyone out', () async {
    await addPatient('P1');
    final backup = await json(await call('POST', '/api/backup/create', token: admin));
    final name = File(backup['path'] as String).uri.pathSegments.last;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await addPatient('P2');
    expect(await pids(), ['P1', 'P2']);

    final r = await call('POST', '/api/backup/restore', token: admin, body: {'name': name, 'confirm': true});
    expect(r.statusCode, 200, reason: await r.readAsString());
    final res = await json(await call('POST', '/api/login', body: {'username': 'admin', 'password': 'admin-pw'}));
    // Everyone was signed out…
    expect((await call('GET', '/api/me', token: admin)).statusCode, 401);
    admin = res['token'] as String;
    // …and the data is as it was at backup time.
    expect(await pids(), ['P1']);

    // The safety copy taken just before holds the data that was replaced.
    final status = await json(await call('GET', '/api/backup/status', token: admin));
    expect(status['lastRestoreFrom'], name);
    final list = await json(await call('GET', '/api/backup/list', token: admin)) as List;
    // 1.30.0: encrypted and checked, like every backup.
    final safety = list.firstWhere((b) => (b['name'] as String).endsWith('_before-restore.db.enc'));
    expect(safety['encrypted'], isTrue);
    expect(safety['verified'], isTrue);
    final plain = '${dir.path}/safety-plain.db';
    await CryptoBox.decryptFile('${dir.path}/backups/${safety['name']}', plain, appDb.backupKeyring!.current);
    final copy = sqlite3.open(plain, mode: OpenMode.readOnly);
    expect(copy.select('SELECT pid FROM patients ORDER BY pid;').map((r) => r['pid']), ['P1', 'P2']);
    copy.close();
  });

  test('restore checks the file and needs confirmation and Admin', () async {
    await Directory('${dir.path}/backups').create(recursive: true);
    File('${dir.path}/backups/hospital_backup_junk.db').writeAsStringSync('this is not a database');
    final noAdmin = sqlite3.open('${dir.path}/backups/hospital_backup_noadmin.db');
    noAdmin.execute('CREATE TABLE users (id INTEGER, username TEXT, role TEXT);');
    noAdmin.execute('CREATE TABLE patients (pid TEXT);');
    noAdmin.close();

    Future<String?> codeFor(Map body, {String? token}) async =>
        (await json(await call('POST', '/api/backup/restore', token: token ?? admin, body: body)))['code']
            as String?;
    expect(await codeFor({'name': 'hospital_backup_junk.db'}), 'restore_not_confirmed');
    expect(await codeFor({'name': 'hospital_backup_junk.db', 'confirm': true}), 'backup_invalid');
    expect(await codeFor({'name': 'hospital_backup_noadmin.db', 'confirm': true}), 'backup_invalid');
    expect(await codeFor({'name': 'nope.db', 'confirm': true}), 'backup_not_found');
    // Only files inside the backup folder, by exact name.
    expect(await codeFor({'name': '../live.db', 'confirm': true}), 'backup_not_found');

    await call('POST', '/api/users',
        token: admin, body: {'username': 'n1', 'password': 'pw', 'role': 'Nurse'});
    final nurse = await login('n1', 'pw');
    expect(await codeFor({'name': 'x', 'confirm': true}, token: nurse), 'forbidden');
    // Nothing was touched.
    expect((await call('GET', '/api/me', token: admin)).statusCode, 200);
  });

  test('restoring a backup from an older version upgrades it', () async {
    // A database from before billing/tasks/sessions existed.
    await Directory('${dir.path}/backups').create(recursive: true);
    final old = sqlite3.open('${dir.path}/backups/hospital_backup_old.db');
    old.execute('''CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE,
        password_hash TEXT NOT NULL, role TEXT NOT NULL CHECK (role IN ('Admin','Reception','Nurse','Doctor','Member')),
        created_at TEXT NOT NULL DEFAULT (datetime('now')));''');
    old.execute("INSERT INTO users (username, password_hash, role) VALUES ('boss', ?, 'Admin');",
        [Passwords.legacyHash('boss-pw')]);
    // The original patients table (before the columns db.dart adds by
    // migration: consent texts, in_surgery, created_at, alerts, …).
    old.execute('''CREATE TABLE patients (pid TEXT PRIMARY KEY, p_name TEXT, health_number TEXT,
        dt TEXT, p_sex TEXT, p_age TEXT, phone TEXT, mom_name TEXT, location TEXT, doctor_name TEXT,
        dr_anest TEXT, surg_type TEXT, entered_by_user TEXT, state TEXT, time_in TEXT,
        time_in_surgery TEXT, time_out_surgery TEXT, time_out TEXT, p_work TEXT, summary1 TEXT,
        summary2 TEXT, nurse_name TEXT, room_number TEXT, floor TEXT, notes TEXT,
        hidden INTEGER NOT NULL DEFAULT 0, type TEXT, stage TEXT NOT NULL DEFAULT 'active',
        updated_at TEXT NOT NULL DEFAULT (datetime('now')));''');
    old.execute("INSERT INTO patients (pid, p_name) VALUES ('OLD1', 'Legacy');");
    old.close();

    final r = await call('POST', '/api/backup/restore',
        token: admin, body: {'name': 'hospital_backup_old.db', 'confirm': true});
    expect(r.statusCode, 200, reason: await r.readAsString());
    final boss = await login('boss', 'boss-pw');
    final res = await json(await call('GET', '/api/patients', token: boss));
    expect(res, isA<List>(), reason: '$res');
    final list = res as List;
    expect(list.single['pid'], 'OLD1');
    expect((await call('GET', '/api/billing/invoices', token: boss)).statusCode, 200);
    expect((await call('GET', '/api/tasks', token: boss)).statusCode, 200);
  });

  test('backup folder can be changed from the app and is checked', () async {
    Future<Response> setDir(Object? d) =>
        call('PUT', '/api/backup/settings', token: admin, body: {'dir': d});
    expect((await json(await setDir('relative/folder')))['code'], 'backup_dir_invalid');

    final usb = '${dir.path}${Platform.pathSeparator}usb${Platform.pathSeparator}HospitalBackups';
    final s = await json(await setDir(usb));
    expect([s['dir'], s['customDir']], [usb, true]);
    final made = await json(await call('POST', '/api/backup/create', token: admin));
    expect((made['path'] as String).startsWith(usb), isTrue);

    // A file where the folder should be can't be written to.
    final blocker = File('${dir.path}/not_a_folder')..writeAsStringSync('x');
    expect((await json(await setDir(blocker.path)))['code'], 'backup_dir_not_writable');

    final reset = await json(await setDir(null));
    expect([reset['customDir'], reset['dir']], [false, '${dir.path}/backups']);
  });

  test('status warns when there is no recent backup or the last one failed', () async {
    var s = await json(await call('GET', '/api/backup/status', token: admin));
    expect([s['stale'], s['failed']], [true, false]); // no backup yet

    await call('POST', '/api/backup/create', token: admin);
    s = await json(await call('GET', '/api/backup/status', token: admin));
    expect([s['stale'], s['failed'], s['lastError']], [false, false, null]);

    // Three days later with no new backup.
    appDb.putSetting('last_backup_at',
        DateTime.now().toUtc().subtract(const Duration(days: 3)).toIso8601String());
    s = await json(await call('GET', '/api/backup/status', token: admin));
    expect(s['stale'], isTrue);

    // The backup drive disappears: the attempt fails and is reported.
    final gone = File('${dir.path}/unplugged')..writeAsStringSync('x');
    appDb.putSetting('backup_dir', gone.path);
    final r = await call('POST', '/api/backup/create', token: admin);
    expect(r.statusCode, 500);
    expect((await json(r))['code'], 'backup_failed');
    s = await json(await call('GET', '/api/backup/status', token: admin));
    expect(s['failed'], isTrue);
    expect(s['lastError'], isNotEmpty);
  });
}
