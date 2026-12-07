import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:sqlite3/sqlite3.dart';
import 'utils/passwords.dart';
import 'utils/server_log.dart';
import 'utils/lab_catalog.dart';
import 'security/crypto_box.dart';

/// Opens (and if needed, creates) the local SQLite database file that
/// replaces the hospital's old Access databases (patients / surgery / floor).
///
/// This single file lives on the hospital PC that runs the backend
/// server. All PC and phone apps on the hospital's WiFi/LAN talk to
/// that one server, so everyone always sees the same live data —
/// which the old per-machine .accdb files could not do.
class AppDatabase {
  final Database db;
  final String path;

  /// Backup folder from the command line (`--backup-dir`), else
  /// `backups/` next to the database. Admin can override it from the
  /// app (stored in app_settings as `backup_dir`) — see [backupDirPath].
  final String defaultBackupDir;

  /// How many backup files to keep; older ones are deleted after each
  /// new backup. 0 = keep everything.
  final int keepBackups;

  /// Hours between automatic backups (set by bin/server.dart; 0 = off).
  /// Only reported in [backupStatus].
  int autoBackupHours = 24;

  /// A backup older than this (or a failed last attempt) shows a
  /// warning in Admin tools → Backups.
  static const backupStaleAfter = Duration(days: 2);

  /// Folder for files the database refers to: `files/` (letter scans)
  /// and `pdfs/` (saved printouts) live here. Next to the database file;
  /// an in-memory test database gets a fresh temporary folder instead.
  final String dataDir;

  /// The sub-folders of [dataDir] that hold such files. Backups keep a
  /// copy of each, and a restore puts back any that are missing — see
  /// [_mirrorFiles].
  static const fileFolders = ['files', 'pdfs'];

  AppDatabase._(this.db, this.path, this.defaultBackupDir, this.keepBackups, this.dataDir);

  /// `<dataDir>/<parts...>` with the platform's separator.
  String dataPath(List<String> parts) => [dataDir, ...parts].join(Platform.pathSeparator);

  /// Where backups are written: the folder Admin chose in the app (a
  /// USB drive or network share, so a copy survives if this PC's disk
  /// dies), else [defaultBackupDir].
  String get backupDirPath => setting('backup_dir') ?? defaultBackupDir;

  String? setting(String key) {
    final rows = db.select('SELECT value FROM app_settings WHERE key = ?;', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  void putSetting(String key, String? value) {
    if (value == null) {
      db.execute('DELETE FROM app_settings WHERE key = ?;', [key]);
    } else {
      db.execute(
          'INSERT INTO app_settings (key, value) VALUES (?, ?) '
          'ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
          [key, value]);
    }
  }

  static AppDatabase open({
    String path = 'hospital.db',
    String? backupDir,
    int keepBackups = 30,
    String? dataDir,
  }) {
    final db = sqlite3.open(path);
    db.execute('PRAGMA foreign_keys = ON;');
    // WAL lets phones/PCs read while another device is writing, and
    // busy_timeout makes a write wait briefly instead of failing with
    // "database is locked" when two devices save at the same moment.
    db.execute('PRAGMA journal_mode = WAL;');
    db.execute('PRAGMA busy_timeout = 5000;');
    final appDb = AppDatabase._(
      db,
      path,
      backupDir ?? '${File(path).absolute.parent.path}${Platform.pathSeparator}backups',
      keepBackups,
      dataDir ??
          (path == ':memory:'
              ? Directory.systemTemp.createTempSync('hospital_data_').path
              : File(path).absolute.parent.path),
    );
    appDb._createSchema();
    appDb._seedDefaultAdmin();
    return appDb;
  }

  /// 1.30.0: the keys for encrypted backups and whether new backups
  /// are encrypted (both set by the security layer).
  Keyring? backupKeyring;
  bool Function() encryptBackups = () => false;

  /// Run after a restore brings back an older schema (the security
  /// layer adds its columns and tables again).
  void Function()? afterRestore;

  /// Writes a consistent snapshot of the live database to
  /// `<backupDir>/hospital_backup_<timestamp>.db` (`.db.enc` when
  /// encrypted) and prunes old backups beyond [keepBackups].
  ///
  /// Uses SQLite's `VACUUM INTO`, which produces a complete,
  /// self-contained copy even while WAL mode is on and other devices
  /// are writing — a plain file copy could miss recent writes still
  /// sitting in the -wal file.
  ///
  /// 1.30.0: every new backup is checked before it counts: SQLite's
  /// integrity check on the copy, then (when encrypted) the encrypted
  /// file is read back and its tag checked. A `<name>.json` beside it
  /// keeps its SHA-256 checksums, so a backup changed or damaged later is
  /// caught before a restore. Encryption runs on a background isolate,
  /// so other devices are answered meanwhile.
  ///
  /// Success and failure are both recorded, so Admin sees a warning if
  /// e.g. the USB drive was unplugged and backups started failing.
  Future<String> createBackup({String? label}) async {
    String? part;
    try {
      final backupDir = Directory(backupDirPath);
      if (!backupDir.existsSync()) backupDir.createSync(recursive: true);

      final timestamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      final base = '${backupDir.path}${Platform.pathSeparator}'
          'hospital_backup_$timestamp${label == null ? '' : '_$label'}.db';
      final keyring = backupKeyring;
      final encrypt = keyring != null && encryptBackups();
      part = encrypt ? '$base.part' : base;
      db.execute('VACUUM INTO ?;', [part]);
      final copy = part;
      final integrity = await Isolate.run(() => _integrityOf(copy));
      if (integrity != 'ok') {
        throw BackupException('backup_invalid', 'The new backup failed its integrity check: $integrity');
      }
      final plainSha = await CryptoBox.sha256File(part);
      var path = base;
      if (encrypt) {
        path = '$base.enc';
        await CryptoBox.encryptFile(part, path, keyring.currentId, keyring.current);
        File(part).deleteSync();
        part = path;
        if (!await CryptoBox.verifyFile(path, keyring.current)) {
          throw BackupException('backup_invalid', 'The encrypted backup could not be read back');
        }
      }
      part = null;
      final file = File(path);
      File('$path.json').writeAsStringSync(jsonEncode({
        'file': file.uri.pathSegments.last,
        'sha256': await CryptoBox.sha256File(path),
        'plainSha256': plainSha,
        'encrypted': encrypt,
        if (encrypt) 'keyId': keyring.currentId,
        'sizeBytes': file.lengthSync(),
        'integrity': 'ok',
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      }));
      _mirrorFiles(from: dataDir, to: backupDir.path);
      _pruneBackups();
      putSetting('last_backup_at', DateTime.now().toUtc().toIso8601String());
      putSetting('last_backup_path', path);
      return path;
    } catch (e) {
      if (part != null) {
        try {
          File(part).deleteSync();
        } catch (_) {}
      }
      putSetting('last_backup_error_at', DateTime.now().toUtc().toIso8601String());
      putSetting('last_backup_error', '$e');
      rethrow;
    }
  }

  static String _integrityOf(String file) {
    final d = sqlite3.open(file, mode: OpenMode.readOnly);
    try {
      return '${d.select('PRAGMA integrity_check;').first.values.first}';
    } finally {
      d.dispose();
    }
  }

  Map<String, dynamic>? _sidecar(File f) {
    final j = File('${f.path}.json');
    if (!j.existsSync()) return null;
    try {
      return jsonDecode(j.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// The backup [f] as a plain SQLite file: itself, or a decrypted copy
  /// in the data folder (deleted by [done]). Checks its checksum first.
  Future<(String, void Function())> _openBackup(File f) async {
    final side = _sidecar(f);
    if (side != null && side['sha256'] != null && side['sha256'] != await CryptoBox.sha256File(f.path)) {
      throw BackupException('backup_tampered', 'This backup was changed or damaged after it was made (checksum differs)');
    }
    if (!CryptoBox.isEncryptedFile(f.path)) return (f.path, () {});
    final keyring = backupKeyring;
    final keyId = CryptoBox.keyIdOf(f.path);
    final key = keyring?.keyFor(keyId);
    if (key == null) {
      throw BackupException('backup_key_missing',
          'The key "$keyId" for this encrypted backup is not on this server. Import the exported keyring (Security Center).');
    }
    final tmp = '$dataDir${Platform.pathSeparator}restore-${DateTime.now().microsecondsSinceEpoch}.tmp';
    void done() {
      try {
        File(tmp).deleteSync();
      } catch (_) {}
    }
    try {
      await CryptoBox.decryptFile(f.path, tmp, key);
    } on CryptoException catch (e) {
      done();
      throw BackupException('backup_tampered', e.message);
    }
    return (tmp, done);
  }

  /// Copies every file under [fileFolders] of [from] that [to] doesn't
  /// have yet. These files are never changed once written (a new scan
  /// or PDF gets a new name), so one shared copy in the backup folder
  /// serves every database backup — no need to copy them all each day.
  /// Restoring runs it the other way, putting back missing files.
  static void _mirrorFiles({required String from, required String to}) {
    for (final name in fileFolders) {
      final src = Directory('$from${Platform.pathSeparator}$name');
      if (!src.existsSync()) continue;
      for (final f in src.listSync(recursive: true).whereType<File>()) {
        final rel = f.path.substring(src.path.length);
        final dst = File('$to${Platform.pathSeparator}$name$rel');
        if (dst.existsSync()) continue;
        dst.parent.createSync(recursive: true);
        f.copySync(dst.path);
      }
    }
  }

  /// Backup health for Admin tools → Backups.
  Map<String, dynamic> backupStatus() {
    final lastOk = DateTime.tryParse(setting('last_backup_at') ?? '') ?? lastBackupTime()?.toUtc();
    final lastErrAt = DateTime.tryParse(setting('last_backup_error_at') ?? '');
    final failed = lastErrAt != null && (lastOk == null || lastErrAt.isAfter(lastOk));
    final stale = lastOk == null || DateTime.now().toUtc().difference(lastOk) > backupStaleAfter;
    return {
      'dir': backupDirPath,
      'defaultDir': defaultBackupDir,
      'customDir': setting('backup_dir') != null,
      'autoHours': autoBackupHours,
      'keep': keepBackups,
      'lastSuccessAt': lastOk?.toIso8601String(),
      'lastErrorAt': lastErrAt?.toIso8601String(),
      'lastError': failed ? setting('last_backup_error') : null,
      'failed': failed,
      'stale': stale,
      'lastRestoreAt': setting('last_restore_at'),
      'lastRestoreFrom': setting('last_restore_from'),
    };
  }

  /// Points backups at [dir] (null = back to the default). The folder
  /// is created if needed and must be writable, so a typo or a
  /// read-only share is caught now rather than at 3 a.m.
  /// Throws [BackupException] with an error code.
  void setBackupDir(String? dir) {
    final d = dir?.trim();
    if (d == null || d.isEmpty) {
      putSetting('backup_dir', null);
      return;
    }
    if (!File(d).isAbsolute) throw BackupException('backup_dir_invalid', 'Use a full folder path, e.g. E:\\HospitalBackups');
    try {
      final folder = Directory(d)..createSync(recursive: true);
      final probe = File('${folder.path}${Platform.pathSeparator}.write_test_${DateTime.now().microsecondsSinceEpoch}');
      probe.writeAsStringSync('ok');
      probe.deleteSync();
    } catch (e) {
      throw BackupException('backup_dir_not_writable', 'Cannot write to $d: $e');
    }
    putSetting('backup_dir', d);
  }

  /// Checks that [file] is a usable hospital database: SQLite opens it,
  /// its integrity check passes, it has users and patients, and at
  /// least one Admin account (so nobody is locked out after a restore).
  static void validateBackupFile(String file) {
    Database? src;
    try {
      src = sqlite3.open(file, mode: OpenMode.readOnly);
      final ok = src.select('PRAGMA integrity_check;').first.values.first;
      if (ok != 'ok') throw BackupException('backup_invalid', 'Integrity check failed: $ok');
      final tables = src
          .select("SELECT name FROM sqlite_master WHERE type = 'table';")
          .map((r) => r['name'] as String)
          .toSet();
      if (!tables.containsAll(['users', 'patients'])) {
        throw BackupException('backup_invalid', 'Not a hospital database');
      }
      final admins = src.select("SELECT COUNT(*) AS c FROM users WHERE role = 'Admin';").first['c'] as int;
      if (admins == 0) throw BackupException('backup_invalid', 'The backup has no Admin account');
    } on BackupException {
      rethrow;
    } catch (e) {
      throw BackupException('backup_invalid', 'Not a valid database file: $e');
    } finally {
      src?.dispose();
    }
  }

  /// Replaces all data with the backup file [name] from the backup
  /// folder. Steps: check the file, take a safety backup of the current
  /// data (`…_before-restore.db`), copy the backup into the open
  /// database with SQLite's online backup API (no file swapping while
  /// the server runs), then bring the schema up to date in case the
  /// backup came from an older version. The backup folder setting is
  /// kept. Returns the safety backup's path.
  ///
  /// Callers must sign everyone out afterwards (sessions were restored
  /// along with the data).
  Future<String> restoreBackup(String name) async {
    final matches = _backupFiles().where((f) => f.uri.pathSegments.last == name).toList();
    if (matches.isEmpty) throw BackupException('backup_not_found', 'Backup $name not found');
    final file = matches.first;
    final (plain, done) = await _openBackup(file);
    try {
      validateBackupFile(plain);

      final keepDir = setting('backup_dir');
      final safety = await createBackup(label: 'before-restore');
      final src = sqlite3.open(plain, mode: OpenMode.readOnly);
      try {
        await src.backup(db, nPage: -1).drain<void>();
      } finally {
        src.dispose();
      }
      db.execute('PRAGMA foreign_keys = ON;');
      _createSchema();
      afterRestore?.call();
      // Scans and saved PDFs the restored data refers to.
      _mirrorFiles(from: file.parent.path, to: dataDir);
      putSetting('backup_dir', keepDir);
      putSetting('last_restore_at', DateTime.now().toUtc().toIso8601String());
      putSetting('last_restore_from', name);
      putSetting('last_backup_at', DateTime.now().toUtc().toIso8601String());
      putSetting('last_backup_path', safety);
      ServerLog.info('[restore] restored $name (safety copy: $safety)');
      return safety;
    } finally {
      done();
    }
  }

  /// 1.30.0: a restore test that changes nothing: the newest backup (or
  /// [name]) is checked, decrypted to a temporary file, opened and
  /// counted, then removed. The time it takes is the measured part of
  /// the recovery time (RTO). Recorded for the Security Center.
  Future<Map<String, Object?>> restoreTest({String? name}) async {
    final files = _backupFiles();
    final file = name == null
        ? files.firstOrNull
        : files.where((f) => f.uri.pathSegments.last == name).firstOrNull;
    if (file == null) throw BackupException('backup_not_found', 'No backup to test');
    final sw = Stopwatch()..start();
    final result = <String, Object?>{'name': file.uri.pathSegments.last, 'at': DateTime.now().toUtc().toIso8601String()};
    try {
      final (plain, done) = await _openBackup(file);
      try {
        validateBackupFile(plain);
        final d = sqlite3.open(plain, mode: OpenMode.readOnly);
        try {
          int n(String t) => d.select('SELECT COUNT(*) AS n FROM $t;').first['n'] as int;
          result['patients'] = n('patients');
          result['users'] = n('users');
        } finally {
          d.dispose();
        }
      } finally {
        done();
      }
      result['ok'] = true;
    } on BackupException catch (e) {
      result['ok'] = false;
      result['error'] = e.message;
      result['code'] = e.code;
    }
    result['ms'] = sw.elapsedMilliseconds;
    putSetting('last_restore_test', jsonEncode(result));
    return result;
  }

  List<File> _backupFiles() {
    final backupDir = Directory(backupDirPath);
    if (!backupDir.existsSync()) return [];
    return backupDir
        .listSync()
        .whereType<File>()
        .where((f) =>
            f.uri.pathSegments.last.startsWith('hospital_backup_') && (f.path.endsWith('.db') || f.path.endsWith('.db.enc')))
        .toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
  }

  void _pruneBackups() {
    if (keepBackups <= 0) return;
    final files = _backupFiles();
    for (final old in files.skip(keepBackups)) {
      try {
        old.deleteSync();
        final side = File('${old.path}.json');
        if (side.existsSync()) side.deleteSync();
      } catch (_) {
        // A locked/removed file shouldn't break the backup itself.
      }
    }
  }

  /// Modified time of the newest backup, or null if none exist.
  DateTime? lastBackupTime() {
    final files = _backupFiles();
    return files.isEmpty ? null : files.first.statSync().modified;
  }

  /// Lists existing backup files, newest first, with size and
  /// modified time — so Admin can see backup history without needing
  /// file-system access on the server PC.
  List<Map<String, dynamic>> listBackups() {
    return _backupFiles()
        .map((f) {
          final side = _sidecar(f);
          return {
            'name': f.uri.pathSegments.last,
            'sizeBytes': f.statSync().size,
            'modifiedAt': f.statSync().modified.toIso8601String(),
            // 1.30.0
            'encrypted': f.path.endsWith('.enc'),
            'verified': side?['integrity'] == 'ok',
            if (side?['keyId'] != null) 'keyId': side!['keyId'],
          };
        })
        .toList();
  }

  void _createSchema() {
    // USERS — replaces USERS / USERS2 tables.
    db.execute(_usersTableSql('users'));
    try {
      // Set for the default admin and after an Admin password reset:
      // the server refuses everything except changing the password
      // until the user picks their own.
      db.execute(
          'ALTER TABLE users ADD COLUMN must_change_password INTEGER NOT NULL DEFAULT 0;');
    } catch (_) {
      // Column already exists.
    }
    _migrateUserRoles();

    // LOGIN LOCKOUT — failed sign-in attempts per username (whether or
    // not the account exists, so lockout doesn't reveal which names
    // are real). See routes/auth_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS login_attempts (
        username TEXT PRIMARY KEY,
        failed_count INTEGER NOT NULL DEFAULT 0,
        last_failed_at TEXT,
        locked_until TEXT
      );
    ''');

    // PATIENTS — replaces QDATA (queue) / PDATA (in surgery) / TDATA
    // (on the floor / finished) as one table with a `stage` column,
    // instead of three duplicate tables the old system copied rows between.
    db.execute('''
      CREATE TABLE IF NOT EXISTS patients (
        pid TEXT PRIMARY KEY,
        p_name TEXT,
        health_number TEXT,
        dt TEXT,
        p_sex TEXT,
        p_age TEXT,
        phone TEXT,
        mom_name TEXT,
        location TEXT,
        doctor_name TEXT,
        dr_anest TEXT,
        surg_type TEXT,
        entered_by_user TEXT,
        state TEXT,
        time_in TEXT,
        time_in_surgery TEXT,
        time_out_surgery TEXT,
        time_out TEXT,
        p_work TEXT,
        summary1 TEXT,
        summary2 TEXT,
        nurse_name TEXT,
        room_number TEXT,
        floor TEXT,
        notes TEXT,
        hidden INTEGER NOT NULL DEFAULT 0,
        type TEXT,
        stage TEXT NOT NULL DEFAULT 'active',
        in_surgery INTEGER NOT NULL DEFAULT 1,
        floor_entry_time TEXT,
        discharged INTEGER NOT NULL DEFAULT 0,
        consent_surgery_text TEXT,
        consent_family_text TEXT,
        condition_description TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');

    // Safe migration for databases created before these columns
    // existed: add them if missing, ignore the error if a database
    // already has them.
    final migrations = <String, String>{
      'consent_surgery_text': 'TEXT',
      'consent_family_text': 'TEXT',
      'in_surgery': 'INTEGER NOT NULL DEFAULT 1',
      'floor_entry_time': 'TEXT',
      'condition_description': 'TEXT',
      // SQLite refuses ADD COLUMN with a non-constant default like
      // datetime('now') on a table that already has rows, so add it
      // as plain TEXT and backfill it just below.
      'created_at': 'TEXT',
      'alerts': 'TEXT',
      'discharged': 'INTEGER NOT NULL DEFAULT 0',
      // In the original schema, but very old files can lack it; the
      // overview counts today's discharges from it.
      'time_out': 'TEXT',
      // Also original; the Floor board's surgery filter reads it (1.10.0).
      'time_out_surgery': 'TEXT',
      // 1.11.0: the patient's ABO/Rh group, set by the blood bank.
      'blood_group': 'TEXT',
      // Same datetime('now') limitation; backfilled from created_at below.
      'updated_at': 'TEXT',
      // Bumped (by the triggers in _createSyncTriggers) on every change
      // that alters how the patient shows in a list, so apps can fetch
      // only what changed since their last refresh. See
      // GET /api/patients/sync.
      'change_seq': 'INTEGER NOT NULL DEFAULT 0',
    };
    for (final entry in migrations.entries) {
      try {
        db.execute('ALTER TABLE patients ADD COLUMN ${entry.key} ${entry.value};');
      } catch (_) {
        // Column already exists — fine, ignore.
      }
    }

    // Backfill created_at for rows from before the column existed:
    // use their original (local) check-in time converted to UTC like
    // every other server timestamp, else "now".
    // (Converted in Dart: SQLite's 'utc'/'localtime' modifiers aren't
    // available in the sqlite3 package's Windows build.)
    final missing =
        db.select('SELECT pid, time_in FROM patients WHERE created_at IS NULL;');
    for (final row in missing) {
      final timeIn = DateTime.tryParse((row['time_in'] as String?) ?? '');
      db.execute('UPDATE patients SET created_at = ? WHERE pid = ?;',
          [sqliteUtc(timeIn ?? DateTime.now()), row['pid']]);
    }
    // updated_at is what the edit conflict check compares, so it must
    // never be empty.
    db.execute('UPDATE patients SET updated_at = created_at WHERE updated_at IS NULL;');

    // Data fix: older versions left discharged patients flagged as
    // "in surgery", so they could linger on the Surgery board.
    db.execute('UPDATE patients SET in_surgery = 0 WHERE discharged = 1 AND in_surgery = 1;');

    // PATIENT MOVEMENTS — a timestamped history log ("Registered" →
    // "Room assigned" → "Surgery finished" → ...) per patient, so
    // there's a real audit trail instead of only the current snapshot.
    db.execute('''
      CREATE TABLE IF NOT EXISTS patient_movements (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        action TEXT NOT NULL,
        details TEXT,
        username TEXT,
        timestamp TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');

    // ROOMS — defines each room's bed capacity so occupancy (assigned
    // patients vs. total beds) can be shown per room/floor. Patients
    // still store room_number/floor as plain text (matching the old
    // system and keeping the assign-a-room flow simple); this table
    // is what turns that into an occupancy count.
    db.execute('''
      CREATE TABLE IF NOT EXISTS rooms (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        room_number TEXT NOT NULL,
        floor TEXT NOT NULL,
        bed_count INTEGER NOT NULL DEFAULT 1,
        active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');

    // DOCTORS — a managed list instead of free-typed names, so the
    // patient form can offer autocomplete and avoid typos/duplicates.
    db.execute('''
      CREATE TABLE IF NOT EXISTS doctors (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        type TEXT NOT NULL CHECK (type IN ('surgeon', 'anesthesia', 'both')),
        active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');

    // WHATSAPP RECIPIENTS — numbers that get the "new patient"
    // notification. Never hard-coded; managed by Admin.
    db.execute('''
      CREATE TABLE IF NOT EXISTS whatsapp_recipients (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        label TEXT NOT NULL,
        phone_number TEXT NOT NULL,
        active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');

    // WHATSAPP LOG — a best-effort record of notifications the app
    // asked the device to open in WhatsApp (we can't know if the
    // staff member actually pressed Send inside WhatsApp itself,
    // since that happens outside our app).
    db.execute('''
      CREATE TABLE IF NOT EXISTS whatsapp_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT,
        recipient_number TEXT NOT NULL,
        message TEXT NOT NULL,
        sent_by TEXT,
        timestamp TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');

    // APP SETTINGS — simple key/value store for hospital branding
    // (name, logo, brand colour). See routes/settings_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT
      );
    ''');

    // LOGIN AUDIT — replaces LoginAudit.
    db.execute('''
      CREATE TABLE IF NOT EXISTS login_audit (
        audit_id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL,
        timestamp TEXT NOT NULL DEFAULT (datetime('now')),
        status TEXT NOT NULL
      );
    ''');

    // NURSE TASKS — per-patient notes, medication and vitals reminders.
    // Written by nurses, doctors (incl. surgery) and Admin; done by
    // nurses. Times are UTC 'YYYY-MM-DD HH:MM:SS' like datetime('now').
    // A repeating task (repeat_hours) creates its next occurrence when
    // it is marked done. See routes/task_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS nurse_tasks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        type TEXT NOT NULL CHECK (type IN ('note', 'medication', 'vitals')),
        text TEXT NOT NULL,
        due_at TEXT,
        repeat_hours INTEGER,
        status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done', 'cancelled', 'closed')),
        created_by TEXT NOT NULL,
        created_by_role TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        done_by TEXT,
        done_at TEXT,
        closed_reason TEXT
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_nurse_tasks_open ON nurse_tasks (status, pid);');
    // What happened when a medication task was ticked off (given, given
    // late, refused, not given) and an optional note. Null for other
    // task types and for medication done before outcomes existed.
    for (final col in [
      "outcome TEXT CHECK (outcome IN (${medicationOutcomes.map((o) => "'$o'").join(', ')}))",
      'outcome_note TEXT',
    ]) {
      try {
        db.execute('ALTER TABLE nurse_tasks ADD COLUMN $col;');
      } catch (_) {
        // Column already exists.
      }
    }

    // BILLING — price list, invoices, line items and payments. Money is
    // stored as whole numbers in the currency's smallest unit (IQD has
    // no decimals, so 25000 = 25,000 IQD) to avoid rounding errors.
    // See routes/billing_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS billing_services (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        price INTEGER NOT NULL CHECK (price >= 0),
        active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS invoices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        number TEXT NOT NULL UNIQUE,
        pid TEXT NOT NULL,
        subtotal INTEGER NOT NULL DEFAULT 0,
        discount INTEGER NOT NULL DEFAULT 0,
        total INTEGER NOT NULL DEFAULT 0,
        paid INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'unpaid'
          CHECK (status IN ('unpaid', 'partial', 'paid', 'cancelled')),
        notes TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now')),
        cancelled_by TEXT,
        cancel_reason TEXT
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS invoice_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL REFERENCES invoices(id),
        service_id INTEGER,
        description TEXT NOT NULL,
        qty INTEGER NOT NULL CHECK (qty > 0),
        unit_price INTEGER NOT NULL CHECK (unit_price >= 0),
        line_total INTEGER NOT NULL
      );
    ''');
    db.execute(_paymentsTableSql('payments'));
    _migratePayments();

    // INSURANCE — companies, and on each invoice the company, policy
    // number and the share the insurer pays (the rest is the patient's).
    db.execute('''
      CREATE TABLE IF NOT EXISTS insurance_companies (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        active INTEGER NOT NULL DEFAULT 1
      );
    ''');
    for (final col in [
      'insurance_company_id INTEGER',
      'policy_number TEXT',
      'insurance_share INTEGER NOT NULL DEFAULT 0',
    ]) {
      try {
        db.execute('ALTER TABLE invoices ADD COLUMN $col;');
      } catch (_) {
        // Column already exists.
      }
    }
    // OPERATING-ROOM SCHEDULE — theatres and planned surgeries. Times
    // are UTC 'YYYY-MM-DD HH:MM:SS'. See routes/or_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS operating_rooms (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        active INTEGER NOT NULL DEFAULT 1
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS or_bookings (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        or_room_id INTEGER NOT NULL REFERENCES operating_rooms(id),
        pid TEXT NOT NULL,
        surgeon TEXT NOT NULL,
        anaesthetist TEXT,
        surgery_type TEXT,
        start_at TEXT NOT NULL,
        end_at TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'scheduled'
          CHECK (status IN ('scheduled', 'in_progress', 'done', 'cancelled')),
        notes TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_or_bookings_time ON or_bookings (start_at, end_at);');

    // OUTPATIENT APPOINTMENTS — clinic bookings per doctor. The patient
    // may be registered (pid) or just a name + phone for a first visit.
    // See routes/appointment_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS appointments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        doctor_id INTEGER NOT NULL,
        doctor_name TEXT NOT NULL,
        pid TEXT,
        patient_name TEXT NOT NULL,
        phone TEXT,
        start_at TEXT NOT NULL,
        end_at TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'booked'
          CHECK (status IN ('booked', 'checked_in', 'completed', 'no_show', 'cancelled')),
        reason TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        checked_in_at TEXT,
        updated_by TEXT,
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_appointments_time ON appointments (doctor_id, start_at);');

    // LAB — test catalog (with unit and normal range) and per-patient
    // orders/results. The range is copied onto each order so a later
    // catalog change doesn't rewrite old results. See routes/lab_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_tests (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        unit TEXT,
        ref_low REAL,
        ref_high REAL,
        ref_text TEXT,
        active INTEGER NOT NULL DEFAULT 1
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_orders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        test_id INTEGER,
        test_name TEXT NOT NULL,
        unit TEXT,
        ref_low REAL,
        ref_high REAL,
        ref_text TEXT,
        priority TEXT NOT NULL DEFAULT 'routine' CHECK (priority IN ('routine', 'urgent')),
        status TEXT NOT NULL DEFAULT 'ordered' CHECK (status IN ('ordered', 'resulted', 'cancelled')),
        notes TEXT,
        ordered_by TEXT NOT NULL,
        ordered_at TEXT NOT NULL DEFAULT (datetime('now')),
        result_value TEXT,
        result_num REAL,
        flag TEXT,
        result_notes TEXT,
        resulted_by TEXT,
        resulted_at TEXT,
        amended INTEGER NOT NULL DEFAULT 0
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_lab_orders ON lab_orders (status, pid);');
    // 1.18.0, the lab program: a test's code (for the worked-out ones),
    // its panel (group), the women's and children's ranges beside the men's
    // (ref_low/ref_high), a pick-one result's choices, and an order's copy
    // of them; the profile ('Male' | 'Female' | 'Child') a result was read
    // against. ref_low/ref_high on an order become the range used.
    final testCols = {for (final c in db.select('PRAGMA table_info(lab_tests);')) c['name'] as String};
    for (final col in const [
      'code TEXT', 'group_name TEXT', 'ref_low_f REAL', 'ref_high_f REAL', 'ref_low_c REAL', 'ref_high_c REAL',
      'options TEXT', 'calculated INTEGER NOT NULL DEFAULT 0', 'sort INTEGER NOT NULL DEFAULT 0',
    ]) {
      if (!testCols.contains(col.split(' ').first)) db.execute('ALTER TABLE lab_tests ADD COLUMN $col;');
    }
    // 1.22: the lab has three departments only — Hematology, Hormones and
    // Chemistry. Once, when the column comes: the catalog's tests take
    // theirs, the 1.18 serology tests are put away (inactive, so old
    // reports still print them), ferritin and vitamin D move to the iron
    // panel, and the lab's own tests start in Chemistry (it can change them).
    if (!testCols.contains('dept')) {
      db.execute('ALTER TABLE lab_tests ADD COLUMN dept TEXT;');
      for (final t in db.select('SELECT id, code FROM lab_tests;')) {
        final code = (t['code'] as String?)?.toLowerCase();
        if (labRetiredCodes.contains(code)) {
          db.execute('UPDATE lab_tests SET active = 0 WHERE id = ?;', [t['id']]);
          continue;
        }
        if (code == 'ferritin' || code == 'vitd') {
          db.execute('UPDATE lab_tests SET group_name = ? WHERE id = ?;', [labCatalogGroup(code), t['id']]);
        }
        db.execute('UPDATE lab_tests SET dept = ? WHERE id = ?;', [labCatalogDept(code) ?? 'Chemistry', t['id']]);
      }
    }
    final orderCols = {for (final c in db.select('PRAGMA table_info(lab_orders);')) c['name'] as String};
    for (final col in const [
      'code TEXT', 'group_name TEXT', 'ref_low_m REAL', 'ref_high_m REAL', 'ref_low_f REAL', 'ref_high_f REAL',
      'ref_low_c REAL', 'ref_high_c REAL', 'profile TEXT',
    ]) {
      if (!orderCols.contains(col.split(' ').first)) db.execute('ALTER TABLE lab_orders ADD COLUMN $col;');
    }

    // Every billing change (created, edited, payment, cancelled, price
    // change) with who and when.
    db.execute('''
      CREATE TABLE IF NOT EXISTS billing_audit (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER,
        action TEXT NOT NULL,
        details TEXT,
        username TEXT NOT NULL,
        timestamp TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');

    // PATIENT DOCUMENTS — discharge summaries, medical reports, sick-leave
    // certificates and referral letters handed to patients. The text is
    // stored as JSON (content); PDFs are generated from it on demand, so
    // no files are kept and the normal database backup covers them. A
    // number is given only when a draft is issued, and never reused.
    // See routes/document_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS patient_documents (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        number TEXT UNIQUE,
        pid TEXT NOT NULL,
        type TEXT NOT NULL
          CHECK (type IN ('discharge_summary', 'medical_report', 'sick_leave', 'referral')),
        language TEXT NOT NULL DEFAULT 'ar' CHECK (language IN ('ar', 'en')),
        status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'issued', 'cancelled')),
        content TEXT NOT NULL DEFAULT '{}',
        patient_snapshot TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now')),
        issued_by TEXT,
        issued_at TEXT,
        cancelled_by TEXT,
        cancelled_at TEXT,
        cancel_reason TEXT
      );
    ''');
    // Every step of a document's life (no foreign key on purpose: the
    // trail of a deleted draft is kept).
    db.execute('''
      CREATE TABLE IF NOT EXISTS patient_document_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        doc_id INTEGER NOT NULL,
        action TEXT NOT NULL
          CHECK (action IN ('created', 'edited', 'issued', 'printed', 'cancelled', 'deleted')),
        username TEXT NOT NULL,
        timestamp TEXT NOT NULL DEFAULT (datetime('now')),
        note TEXT
      );
    ''');

    // LETTERS — the hospital's official correspondence, kept by the
    // Writer role: incoming letters (registered with an IN- number when
    // received, with their scans) and outgoing letters. An outgoing letter
    // can answer an incoming one (reply_to_id) and either can concern a
    // patient (pid). See routes/letter_routes.dart and _lettersTableSql.
    db.execute(_lettersTableSql('letters'));
    _migrateLetters();
    // Scans attached to a letter. The file itself is in
    // <data>/files/letters/<letter id>/<stored_name>; only its details
    // are here.
    db.execute('''
      CREATE TABLE IF NOT EXISTS letter_attachments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        letter_id INTEGER NOT NULL REFERENCES letters(id),
        file_name TEXT NOT NULL,
        stored_name TEXT NOT NULL,
        mime TEXT NOT NULL,
        size INTEGER NOT NULL,
        sha256 TEXT NOT NULL,
        uploaded_by TEXT NOT NULL,
        uploaded_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    // PRINTING — PDFs the apps send to be printed by the print station
    // (the Windows app on the main PC) and/or kept on the server PC
    // (<data>/pdfs/YYYY/MM/). See routes/print_routes.dart.
    db.execute('''
      CREATE TABLE IF NOT EXISTS pdf_archive (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        pid TEXT,
        ref TEXT,
        file_path TEXT NOT NULL,
        size INTEGER NOT NULL,
        sha256 TEXT NOT NULL,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS print_jobs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        pid TEXT,
        ref TEXT,
        file_path TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'printing', 'printed', 'failed')),
        error TEXT,
        attempts INTEGER NOT NULL DEFAULT 0,
        station TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        claimed_at TEXT,
        finished_at TEXT
      );
    ''');
    // What an outgoing letter said before each edit (edits after saving
    // are allowed, like the old Access program, but never lose the text).
    db.execute('''
      CREATE TABLE IF NOT EXISTS letter_versions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        letter_id INTEGER NOT NULL,
        edited_by TEXT NOT NULL,
        edited_at TEXT NOT NULL DEFAULT (datetime('now')),
        old_values TEXT NOT NULL
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_letter_versions ON letter_versions (letter_id);');
    db.execute('''
      CREATE TABLE IF NOT EXISTS letter_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        letter_id INTEGER NOT NULL,
        action TEXT NOT NULL,
        username TEXT NOT NULL,
        timestamp TEXT NOT NULL DEFAULT (datetime('now')),
        note TEXT
      );
    ''');

    _createEditLog();
    _createRadiologyAndBloodTables();
    _createAccountsTables();
    _createInsuranceTables();
    _createMoneyTables();
    _createCathTable();
    _createTheatreTables();
    _createPharmacyTables();
    _createChargeRequests();
    _createWardRounds();
    _createLicenses();
    _createLabReports();
    _createChangeRequests();
    _createIndexes();
  }

  /// 1.17.0: the operating room's supplies list, as on the paper form
  /// (استمارة خاصة بالعمليات). Seeded once into an empty list; the
  /// operating room staff and Admin change it afterwards.
  static const theatreDefaultSupplies = [
    'سيت فرش', 'تاول مفرد', 'تاول خماسي', 'كاون', 'مغذي', 'جهاز اعطاء', 'كيس ادرار', 'كانيولا', 'كوز', 'باك',
    'صوندة سكر', 'فولي', 'ستومك تيوب', 'سكشن كاثتر', 'كفوف', 'سرنجات', 'شلف', 'قراصة طفل', 'خيط نايلون',
    'خيط سلك', 'خيط فكرل', 'خيوط خاصة', 'واير كتري', 'سكرين', 'جهاز الناظور', 'جهاز اللكشور', 'جهاز اندوباك',
    'جهاز مونسليتر', 'جهاز هارمونك', 'كلبس ناظور', 'هيمو كلبس', 'صبغة', 'مواد كسور', 'مفصل شركة', 'بلاتين شركة',
    'بلاتين شفاء', 'براغي شفاء', 'براغي شركة', 'واشرات شفاء', 'كي واير', 'ستيل واير',
  ];

  /// 1.17.0: the operating room (صالة العمليات). A record is one
  /// patient's stay in the operating room, from "Enter surgery" to "End
  /// surgery": the operation, the team and the supplies used.
  ///   theatre_records.status  'open' (in the operating room) or 'closed'
  ///   op_day, op_time         the local day and time on the form
  void _createTheatreTables() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS theatre_supplies (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        sort INTEGER NOT NULL DEFAULT 0,
        active INTEGER NOT NULL DEFAULT 1
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS theatre_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        operation TEXT,
        op_day TEXT,
        op_time TEXT,
        surgeon TEXT,
        theatre TEXT,
        anaesthetist TEXT,
        assistant TEXT,
        workers TEXT,
        or_nurse TEXT,
        sig_anaesthetist_assistant TEXT,
        sig_organizer TEXT,
        sig_surgeon_assistant TEXT,
        status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
        started_by TEXT NOT NULL,
        started_at TEXT NOT NULL DEFAULT (datetime('now')),
        ended_by TEXT,
        ended_at TEXT,
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS theatre_record_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        record_id INTEGER NOT NULL REFERENCES theatre_records(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        count INTEGER NOT NULL DEFAULT 1 CHECK (count >= 1),
        note TEXT,
        added_by TEXT,
        added_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    // A patient is in the operating room once at a time.
    db.execute("CREATE UNIQUE INDEX IF NOT EXISTS idx_theatre_open ON theatre_records (pid) WHERE status = 'open';");
    // 1.18.0: the supply program's board has patients waiting to start
    // (still 'open', so the index above keeps one at a time).
    if (!db.select('PRAGMA table_info(theatre_records);').any((c) => c['name'] == 'waiting')) {
      db.execute('ALTER TABLE theatre_records ADD COLUMN waiting INTEGER NOT NULL DEFAULT 0;');
    }
    if (db.select('SELECT 1 FROM theatre_supplies LIMIT 1;').isEmpty) {
      for (final (i, name) in theatreDefaultSupplies.indexed) {
        db.execute('INSERT INTO theatre_supplies (name, sort) VALUES (?, ?);', [name, i + 1]);
      }
    }
  }

  /// 1.17.0: money changes waiting for Admin (utils/approvals.dart). A
  /// request is the change as it was asked (method, path, body), what it
  /// changes ([before], the target as it was) and would give ([after]).
  ///   change_requests.status  'pending' | 'approved' | 'refused' |
  ///                           'stale' (the target changed since) |
  ///                           'failed' (refused by the checks when made)
  /// 1.18.0: the pharmacy (الصيدلية), as in the hospital's prescriptions
  /// and invoices program. Money is in whole IQD like the invoices.
  ///   pharmacy_rx.status  'cash' | 'rx' (a prescription only, no prices) |
  ///                       'account' (on an inpatient's stay invoice)
  /// No stock: the program keeps none.
  void _createPharmacyTables() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS pharmacy_drugs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        strength TEXT,
        form TEXT,
        dosage TEXT,
        unit_price INTEGER NOT NULL DEFAULT 0,
        active INTEGER NOT NULL DEFAULT 1,
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS pharmacy_rx (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        number INTEGER NOT NULL UNIQUE,
        day TEXT NOT NULL,
        pid TEXT,
        patient TEXT NOT NULL,
        age TEXT,
        sex TEXT,
        phone TEXT,
        doctor TEXT,
        clinic TEXT,
        pharmacist TEXT,
        allergy TEXT,
        status TEXT NOT NULL DEFAULT 'cash' CHECK (status IN ('cash', 'rx', 'account')),
        subtotal INTEGER NOT NULL DEFAULT 0,
        discount INTEGER NOT NULL DEFAULT 0,
        tax_pct REAL NOT NULL DEFAULT 0,
        tax INTEGER NOT NULL DEFAULT 0,
        total INTEGER NOT NULL DEFAULT 0,
        notes TEXT,
        cancelled INTEGER NOT NULL DEFAULT 0,
        cancel_reason TEXT,
        cancelled_by TEXT,
        cancelled_at TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_by TEXT,
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS pharmacy_rx_lines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        rx_id INTEGER NOT NULL REFERENCES pharmacy_rx(id) ON DELETE CASCADE,
        drug_id INTEGER,
        name TEXT NOT NULL,
        strength TEXT,
        count INTEGER NOT NULL DEFAULT 1,
        dosage TEXT,
        unit_price INTEGER NOT NULL DEFAULT 0,
        total INTEGER NOT NULL DEFAULT 0,
        note TEXT
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_pharmacy_rx_day ON pharmacy_rx (day);');
    db.execute('CREATE INDEX IF NOT EXISTS idx_pharmacy_rx_pid ON pharmacy_rx (pid);');
    db.execute('CREATE INDEX IF NOT EXISTS idx_pharmacy_lines ON pharmacy_rx_lines (rx_id);');
  }

  /// 1.20.0: payment requests ("طلب حساب") — a department asks Billing to
  /// collect a test or a service it did for a patient (routes/charge_routes.dart).
  void _createChargeRequests() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS charge_requests (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        department TEXT NOT NULL,
        items TEXT NOT NULL DEFAULT '[]',
        amount INTEGER NOT NULL DEFAULT 0,
        note TEXT,
        status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'settled', 'cancelled')),
        invoice_id INTEGER,
        cancel_reason TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        settled_by TEXT,
        settled_at TEXT
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_charge_requests_pid ON charge_requests (pid, status);');
    db.execute('CREATE INDEX IF NOT EXISTS idx_charge_requests_status ON charge_requests (status);');
  }

  /// 1.21.0: the lab program's reports (routes/lab_routes.dart).
  void _createLabReports() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_reports (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        sample_id TEXT,
        pid TEXT,
        patient_name TEXT NOT NULL,
        age TEXT,
        age_unit TEXT NOT NULL DEFAULT 'Years',
        gender TEXT NOT NULL DEFAULT 'Male',
        doctor TEXT,
        phone TEXT,
        day TEXT NOT NULL,
        panels TEXT NOT NULL DEFAULT '[]',
        results TEXT NOT NULL DEFAULT '{}',
        notes TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_by TEXT,
        updated_at TEXT,
        deleted_at TEXT
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_lab_reports_day ON lab_reports (day);');
    db.execute('CREATE INDEX IF NOT EXISTS idx_lab_reports_pid ON lab_reports (pid);');
    _createLis();
  }

  /// 1.28.0: the lab as the BioMed LIS program (routes/lis_routes.dart).
  /// A lab report is now a sample with its chain of custody: the lab's own
  /// patient index, the specimen and priority, the status (Ordered →
  /// Collected → Received → Accepted / Rejected → Processing → Completed →
  /// Stored), the tests ordered and each result's stage (draft → review →
  /// verified → released). Reports from before 1.28 have no status: they
  /// read as completed, every result released.
  void _createLis() {
    final cols = {for (final c in db.select('PRAGMA table_info(lab_reports);')) c['name'] as String};
    for (final col in const [
      'lab_patient_id INTEGER', 'barcode TEXT', 'specimen TEXT', 'priority TEXT', 'location TEXT', 'status TEXT',
      'tests TEXT', 'stages TEXT', 'collected_at TEXT', 'received_at TEXT', 'released_at TEXT', 'reject_reason TEXT',
      'interpretation TEXT', 'fee INTEGER', 'paid INTEGER NOT NULL DEFAULT 0', 'order_ids TEXT', 'invoice_id INTEGER',
    ]) {
      if (!cols.contains(col.split(' ').first)) db.execute('ALTER TABLE lab_reports ADD COLUMN $col;');
    }
    db.execute('CREATE INDEX IF NOT EXISTS idx_lab_reports_status ON lab_reports (status);');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_patients (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        code TEXT NOT NULL UNIQUE,
        pid TEXT,
        mrn TEXT,
        name_en TEXT NOT NULL,
        name_ar TEXT,
        gender TEXT NOT NULL DEFAULT 'Male',
        dob TEXT,
        phone TEXT,
        category TEXT,
        doctor TEXT,
        clinic TEXT,
        address TEXT,
        state TEXT,
        notes TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_by TEXT,
        updated_at TEXT
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_critical (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        report_id INTEGER NOT NULL,
        test_id INTEGER,
        test_name TEXT NOT NULL,
        value TEXT NOT NULL,
        flag TEXT,
        limits TEXT,
        detected_by TEXT NOT NULL,
        detected_at TEXT NOT NULL DEFAULT (datetime('now')),
        acknowledged INTEGER NOT NULL DEFAULT 0,
        contacted TEXT,
        method TEXT,
        read_back INTEGER NOT NULL DEFAULT 0,
        documented_by TEXT,
        acknowledged_at TEXT
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_cultures (
        report_id INTEGER PRIMARY KEY,
        stage TEXT,
        organism TEXT,
        colony_count TEXT,
        standard TEXT,
        morphology TEXT,
        antibiotics TEXT NOT NULL DEFAULT '[]',
        updated_by TEXT NOT NULL,
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_qc_lots (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        lot TEXT,
        expiry TEXT,
        mean REAL NOT NULL,
        sd REAL NOT NULL,
        unit TEXT,
        analyzer TEXT,
        active INTEGER NOT NULL DEFAULT 1,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_qc_runs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        lot_id INTEGER NOT NULL,
        value REAL NOT NULL,
        z REAL NOT NULL,
        rule TEXT NOT NULL,
        analyzer TEXT,
        note TEXT,
        tech TEXT NOT NULL,
        at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_lab_qc_runs_lot ON lab_qc_runs (lot_id);');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_analyzers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        dept TEXT,
        protocol TEXT,
        status TEXT NOT NULL DEFAULT 'Online',
        notes TEXT,
        active INTEGER NOT NULL DEFAULT 1
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_unmatched (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        raw_sample TEXT,
        test_code TEXT NOT NULL,
        value TEXT NOT NULL,
        unit TEXT,
        analyzer TEXT,
        received_by TEXT NOT NULL,
        received_at TEXT NOT NULL DEFAULT (datetime('now')),
        resolved_report_id INTEGER,
        resolved_by TEXT,
        resolved_at TEXT,
        discarded INTEGER NOT NULL DEFAULT 0
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_inventory (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        code TEXT,
        name TEXT NOT NULL,
        lot TEXT,
        expiry TEXT,
        qty INTEGER NOT NULL DEFAULT 0,
        min_qty INTEGER NOT NULL DEFAULT 0,
        unit TEXT,
        active INTEGER NOT NULL DEFAULT 1
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS lab_audit (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at TEXT NOT NULL DEFAULT (datetime('now')),
        username TEXT NOT NULL,
        role TEXT,
        action TEXT NOT NULL,
        details TEXT,
        report_id INTEGER
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_lab_audit_at ON lab_audit (at);');
    // 1.29.2: found by the load test with a year of data — the patient list
    // counted each patient's samples by scanning them all (4 s for 1,500
    // patients and 30,000 samples, holding up every other device).
    db.execute('CREATE INDEX IF NOT EXISTS idx_lab_reports_lab_patient ON lab_reports (lab_patient_id);');
    db.execute('CREATE INDEX IF NOT EXISTS idx_lab_critical_report ON lab_critical (report_id);');
  }

  /// 1.21.0: the resident doctor's rounds (routes/round_routes.dart).
  void _createWardRounds() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS ward_rounds (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        day TEXT NOT NULL,
        note TEXT,
        examined_by TEXT NOT NULL,
        examined_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_ward_rounds_pid ON ward_rounds (pid, id);');
  }

  /// 1.25.0: the hospital's licenses and work permits (routes/license_routes.dart).
  void _createLicenses() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS hospital_licenses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        kind TEXT,
        ref TEXT,
        issued_day TEXT,
        issuer TEXT,
        start_day TEXT NOT NULL,
        end_day TEXT NOT NULL,
        remind_days INTEGER NOT NULL DEFAULT 7,
        notes TEXT,
        renewal_of INTEGER,
        renewed_by INTEGER,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_hospital_licenses_end ON hospital_licenses (end_day);');
  }

  void _createChangeRequests() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS change_requests (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        target TEXT,
        method TEXT NOT NULL,
        path TEXT NOT NULL,
        body TEXT,
        before TEXT,
        after TEXT,
        requested_by TEXT NOT NULL,
        requested_role TEXT NOT NULL,
        requested_at TEXT NOT NULL DEFAULT (datetime('now')),
        status TEXT NOT NULL DEFAULT 'pending'
          CHECK (status IN ('pending', 'approved', 'refused', 'stale', 'failed')),
        decided_by TEXT,
        decided_at TEXT,
        note TEXT,
        result TEXT
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_change_requests_status ON change_requests (status, requested_at);');
    db.execute(
        "CREATE INDEX IF NOT EXISTS idx_change_requests_target ON change_requests (target) WHERE status = 'pending';");
  }

  /// 1.16.0: a cath patient's admission details (مريض قسطرة), one row
  /// per patient registered as Catheterization.
  void _createCathTable() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS patient_cath (
        pid TEXT PRIMARY KEY,
        procedure TEXT,
        cardiologist TEXT,
        referrer TEXT,
        weight TEXT,
        creatinine TEXT,
        contrast_allergy INTEGER NOT NULL DEFAULT 0,
        notes TEXT,
        updated_by TEXT,
        updated_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
  }

  /// Indexes for the lookups every screen does (board filters, a
  /// patient's history/invoices/labs, invoice details, audit by date).
  /// Without them each of those scans the whole table, which gets slow
  /// once a hospital has a few years of data. Run after all column
  /// migrations, so the indexed columns exist on older databases too.
  static const indexes = {
    'idx_patients_board': 'patients (hidden, discharged, in_surgery)',
    'idx_patients_updated': 'patients (updated_at)',
    'idx_patients_change': 'patients (change_seq)',
    'idx_movements_pid': 'patient_movements (pid)',
    'idx_invoices_pid': 'invoices (pid, created_at)',
    'idx_payments_invoice': 'payments (invoice_id)',
    'idx_invoice_items_invoice': 'invoice_items (invoice_id)',
    'idx_billing_audit_invoice': 'billing_audit (invoice_id)',
    'idx_login_audit_time': 'login_audit (timestamp)',
    'idx_lab_orders_pid': 'lab_orders (pid)',
    'idx_documents_pid': 'patient_documents (pid)',
    'idx_documents_type_issued': 'patient_documents (type, issued_at)',
    'idx_documents_status': 'patient_documents (status)',
    'idx_document_history_doc': 'patient_document_history (doc_id)',
    'idx_letters_list': 'letters (direction, status, created_at)',
    'idx_letters_pid': 'letters (pid)',
    'idx_letters_reply': 'letters (reply_to_id)',
    'idx_letters_number': 'letters (direction, number)',
    'idx_letters_type': 'letters (letter_type, created_at)',
    'idx_letter_attachments': 'letter_attachments (letter_id)',
    'idx_letter_history': 'letter_history (letter_id)',
    'idx_print_jobs_status': 'print_jobs (status, id)',
    'idx_pdf_archive_pid': 'pdf_archive (pid)',
    'idx_theatre_records_list': 'theatre_records (status, started_at)',
    'idx_theatre_records_pid': 'theatre_records (pid)',
    'idx_theatre_items_record': 'theatre_record_items (record_id)',
  };

  void _createIndexes() {
    for (final entry in indexes.entries) {
      db.execute('CREATE INDEX IF NOT EXISTS ${entry.key} ON ${entry.value};');
    }
    // An Access letter is imported once only.
    db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_letters_source ON letters (source, source_id) '
        'WHERE source IS NOT NULL;');
    _createSyncTriggers();
  }

  /// SQL that gives patient [pidExpr] the next change number.
  static String _bump(String pidExpr) =>
      'UPDATE patients SET change_seq = (SELECT COALESCE(MAX(change_seq), 0) + 1 FROM patients) '
      'WHERE pid = $pidExpr;';

  /// Keeps `patients.change_seq` moving whenever something that shows
  /// in a patient list changes: the patient row itself (any edit, room,
  /// surgery, discharge, hiding), their invoices (the unpaid mark and
  /// amount) and their issued documents and letters (the has-documents
  /// mark). Done with triggers so no code path can forget it.
  ///
  /// A counter rather than a time: it never goes backwards if the PC's
  /// clock is corrected. SQLite's recursive triggers are off, and the
  /// WHEN guard stops the patients trigger re-firing on its own bump.
  static const syncTriggers = {
    'trg_patients_sync_ins': 'AFTER INSERT ON patients',
    'trg_patients_sync_upd': 'AFTER UPDATE ON patients WHEN NEW.change_seq = OLD.change_seq',
    'trg_invoices_sync_ins': 'AFTER INSERT ON invoices',
    'trg_invoices_sync_upd': 'AFTER UPDATE ON invoices',
    'trg_documents_sync_ins': 'AFTER INSERT ON patient_documents',
    'trg_documents_sync_upd': 'AFTER UPDATE OF status, pid ON patient_documents',
    'trg_documents_sync_del': 'AFTER DELETE ON patient_documents',
    'trg_letters_sync_ins': 'AFTER INSERT ON letters',
    'trg_letters_sync_upd': 'AFTER UPDATE OF status, pid ON letters',
    'trg_letters_sync_del': 'AFTER DELETE ON letters',
    // 1.16.0: a cath patient's details and the insurance case linked.
    'trg_cath_sync_ins': 'AFTER INSERT ON patient_cath',
    'trg_cath_sync_upd': 'AFTER UPDATE OF procedure, cardiologist, referrer, weight, creatinine, contrast_allergy, notes ON patient_cath',
    'trg_inscase_sync_upd': 'AFTER UPDATE OF pid ON ins_cases',
  };

  void _createSyncTriggers() {
    for (final MapEntry(key: name, value: event) in syncTriggers.entries) {
      final body = event.contains('DELETE')
          ? _bump('OLD.pid')
          : event.contains('UPDATE OF')
              ? '${_bump('OLD.pid')} ${_bump('NEW.pid')}'
              : _bump('NEW.pid');
      db.execute('CREATE TRIGGER IF NOT EXISTS $name $event BEGIN $body END;');
    }
  }

  /// Every role an account can have. Keep in sync with
  /// routes/user_routes.dart (validRoles) and the app's role labels.
  static const roles = [
    'Admin', 'Reception', 'Nurse', 'Doctor', 'Billing', 'Lab', 'Writer', 'Member', 'RoomManager', 'Radiology',
    'Accountant', 'Insurance',
    // 1.16.0: the resident doctor (every inpatient's care) and the
    // patients screen (a TV showing who is in hospital).
    'ResidentDoctor', 'Display',
    // 1.17.0: the operating room (supplies used per patient).
    'Theatre',
    // 1.18.0: the pharmacy (prescriptions and invoices).
    'Pharmacist',
  ];

  static String _usersTableSql(String name) => '''
      CREATE TABLE IF NOT EXISTS $name (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL UNIQUE,
        password_hash TEXT NOT NULL,
        role TEXT NOT NULL CHECK (role IN (${roles.map((r) => "'$r'").join(', ')})),
        must_change_password INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        disabled INTEGER NOT NULL DEFAULT 0
      );
    ''';

  /// SQLite can't change a CHECK constraint in place, so databases
  /// created before a role existed get their users table rebuilt with
  /// the current role list (ids, hashes and flags are copied as-is;
  /// sessions point at user ids, so nobody is signed out).
  void _migrateUserRoles() {
    final sql = db
        .select("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'users';")
        .first['sql'] as String;
    if (roles.every((r) => sql.contains("'$r'"))) {
      _addUsersDisabled();
      return;
    }
    // 1.12.0: accounts can be disabled; older tables have no such column.
    final cols = [
      'id', 'username', 'password_hash', 'role', 'must_change_password', 'created_at',
      if (db.select('PRAGMA table_info(users);').any((c) => c['name'] == 'disabled')) 'disabled',
    ].join(', ');
    db.execute('BEGIN;');
    try {
      db.execute('DROP TABLE IF EXISTS users_new;');
      db.execute(_usersTableSql('users_new'));
      db.execute('INSERT INTO users_new ($cols) SELECT $cols FROM users;');
      db.execute('DROP TABLE users;');
      db.execute('ALTER TABLE users_new RENAME TO users;');
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
  }

  void _addUsersDisabled() {
    if (db.select('PRAGMA table_info(users);').any((c) => c['name'] == 'disabled')) return;
    db.execute('ALTER TABLE users ADD COLUMN disabled INTEGER NOT NULL DEFAULT 0;');
  }

  /// 1.13.0: a letter type added since the table was made (بيان ولادة):
  /// the CHECK constraint is rebuilt the same way, every column kept.
  void _addLetterTypes(String sql) {
    if (letterTypes.every((t) => sql.contains("'$t'"))) return;
    final old = {for (final c in db.select('PRAGMA table_info(letters);')) c['name'] as String};
    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN;');
    try {
      db.execute('DROP TABLE IF EXISTS letters_new;');
      db.execute(_lettersTableSql('letters_new'));
      final keep = [
        for (final c in db.select('PRAGMA table_info(letters_new);'))
          if (old.contains(c['name'])) c['name'] as String
      ];
      db.execute('INSERT INTO letters_new (${keep.join(', ')}) SELECT ${keep.join(', ')} FROM letters;');
      db.execute('DROP TABLE letters;');
      db.execute('ALTER TABLE letters_new RENAME TO letters;');
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }

  /// Kinds of outgoing letter, as in the hospital's old Access writer
  /// program: a medical report, a confirmation that a report we issued
  /// is genuine (صحة صدور), a sick leave, or a free letter.
  static const letterTypes = ['free', 'medical_report', 'confirmation', 'sick_leave', 'birth'];

  /// The letters table. `number` is NOT unique: outgoing letters use one
  /// plain number series (like the old Access program, e.g. 2989) that
  /// the writer may change, and letters imported from Access keep their
  /// hand-typed numbers, duplicates included (the app warns about a
  /// duplicate instead). Incoming letters still get IN-YYYY-NNNN.
  ///   letter_type   one of [letterTypes]
  ///   fields        the type's form fields as JSON (patient, dates…)
  ///   patient_name  the patient's name as typed (also when not linked)
  ///   writer_name   who wrote it, as shown on lists (imported: the old
  ///                 program's user name)
  ///   source, source_id  where an imported letter came from
  ///                 ('access:PDATA', its ID); never imported twice
  static String _lettersTableSql(String name) => '''
      CREATE TABLE IF NOT EXISTS $name (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        number TEXT,
        direction TEXT NOT NULL CHECK (direction IN ('incoming', 'outgoing')),
        status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'issued', 'cancelled')),
        language TEXT NOT NULL DEFAULT 'ar' CHECK (language IN ('ar', 'en')),
        subject TEXT NOT NULL DEFAULT '',
        body TEXT,
        correspondent TEXT,
        their_reference TEXT,
        letter_date TEXT,
        received_at TEXT,
        pid TEXT,
        reply_to_id INTEGER REFERENCES letters(id),
        signatory_name TEXT,
        signatory_title TEXT,
        notes TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now')),
        issued_by TEXT,
        issued_at TEXT,
        cancelled_by TEXT,
        cancelled_at TEXT,
        cancel_reason TEXT,
        letter_type TEXT NOT NULL DEFAULT 'free' CHECK (letter_type IN (${letterTypes.map((t) => "'$t'").join(', ')})),
        fields TEXT,
        patient_name TEXT,
        writer_name TEXT,
        source TEXT,
        source_id INTEGER
      );
    ''';

  /// Letters tables from before 1.8.0 had a UNIQUE number and none of
  /// the new columns. SQLite can't drop a constraint, so the table is
  /// rebuilt (the documented way: new table, copy, drop, rename) with
  /// foreign-key checks paused, keeping every row and id.
  void _migrateLetters() {
    final sql = db
        .select("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'letters';")
        .first['sql'] as String;
    if (sql.contains('letter_type')) {
      _addLetterTypes(sql);
      return;
    }
    const old = [
      'id', 'number', 'direction', 'status', 'language', 'subject', 'body', 'correspondent', 'their_reference',
      'letter_date', 'received_at', 'pid', 'reply_to_id', 'signatory_name', 'signatory_title', 'notes',
      'created_by', 'created_at', 'updated_at', 'issued_by', 'issued_at', 'cancelled_by', 'cancelled_at',
      'cancel_reason',
    ];
    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN;');
    try {
      db.execute('DROP TABLE IF EXISTS letters_new;');
      db.execute(_lettersTableSql('letters_new'));
      db.execute('INSERT INTO letters_new (${old.join(', ')}) SELECT ${old.join(', ')} FROM letters;');
      // Old outgoing letters were free letters; keep the creator as writer.
      db.execute('UPDATE letters_new SET writer_name = created_by;');
      db.execute('DROP TABLE letters;');
      db.execute('ALTER TABLE letters_new RENAME TO letters;');
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }

  /// Outcomes a nurse can record when completing a medication task.
  static const medicationOutcomes = ['given', 'given_late', 'refused', 'not_given'];

  /// Payment methods; `transfer` is a bank transfer (usual for insurers).
  static const paymentMethods = ['cash', 'card', 'transfer'];

  /// How money comes in: the payment methods above, and `deposit` when a
  /// patient's deposit (تأمينات) is applied to an invoice.
  static const paymentSources = [...paymentMethods, 'deposit'];

  /// Currencies money can be taken in. Amounts are always also kept in
  /// IQD (the hospital's accounting currency).
  static const currencies = ['IQD', 'USD'];

  /// Payments on invoices.
  ///   amount      the IQD value; a reversal is the negative of the payment
  ///               it reverses, so SUM(amount) is always what is really paid
  ///   currency, amount_cur, rate   what was handed over: IQD (amount_cur =
  ///               amount) or USD (amount_cur in cents; rate = IQD per USD)
  ///   shift_id    the cashier shift it belongs to
  ///   reversal_of the payment a reversal undoes (Admin, with a reason)
  /// Rows are never deleted or changed.
  static String _paymentsTableSql(String name) => '''
      CREATE TABLE IF NOT EXISTS $name (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL REFERENCES invoices(id),
        amount INTEGER NOT NULL CHECK (amount != 0),
        method TEXT NOT NULL CHECK (method IN (${paymentSources.map((m) => "'$m'").join(', ')})),
        payer TEXT NOT NULL DEFAULT 'patient' CHECK (payer IN ('patient', 'insurance')),
        note TEXT,
        received_by TEXT NOT NULL,
        received_at TEXT NOT NULL DEFAULT (datetime('now')),
        currency TEXT NOT NULL DEFAULT 'IQD' CHECK (currency IN ('IQD', 'USD')),
        amount_cur INTEGER,
        rate INTEGER,
        shift_id INTEGER,
        reversal_of INTEGER,
        reason TEXT
      );
    ''';

  /// Brings an older payments table up to date by rebuilding it, like
  /// [_migrateUserRoles]: very old ones had cash/card only and no payer
  /// (kept as paid by the patient); before 1.9.0 there was no currency,
  /// shift or reversal (existing payments are IQD).
  void _migratePayments() {
    final sql = db
        .select("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'payments';")
        .first['sql'] as String;
    if (sql.contains('reversal_of')) return;
    final hasPayer = sql.contains('payer');
    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN;');
    try {
      db.execute('DROP TABLE IF EXISTS payments_new;');
      db.execute(_paymentsTableSql('payments_new'));
      db.execute('''
        INSERT INTO payments_new (id, invoice_id, amount, method, payer, note, received_by, received_at,
          currency, amount_cur)
        SELECT id, invoice_id, amount, method, ${hasPayer ? 'payer' : "'patient'"}, note, received_by, received_at,
          'IQD', amount FROM payments;
      ''');
      db.execute('DROP TABLE payments;');
      db.execute('ALTER TABLE payments_new RENAME TO payments;');
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }

  /// 1.9.0 money tables and columns: deposits and refunds, cashier
  /// shifts, discharge approvals, doctor payouts, automatic stay charges,
  /// discount approval, doctor shares and room rates. Money rows are
  /// never deleted.
  /// Radiology (X-ray, CT, ultrasound, MRI) ordered like lab tests, and
  /// the blood bank: bags received ready for use, checked daily,
  /// crossmatched for a patient, issued or discarded (1.11.0). Nothing
  /// here is ever deleted.
  /// 1.12.0: the Accounts module (revenue distribution), a port of the
  /// hospital's old Access doctor-cash program. One row per sheet:
  ///   kind    ops (final bill, distributed to the staff), cath, endo
  ///           (catheter / endoscopy fees), supp (fracture materials,
  ///           health insurance)
  ///   number  the sheet's serial, one series per kind (as in Access)
  ///   data    the sheet's fields and amounts as JSON
  ///   day, patient, pid  copied out of data for lists and searches
  /// acc_log keeps every edit (before/after) and every delete (reason).
  void _createAccountsTables() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS acc_sheets (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL CHECK (kind IN ('ops', 'cath', 'endo', 'supp')),
        number INTEGER NOT NULL,
        day TEXT,
        patient TEXT NOT NULL DEFAULT '',
        pid TEXT,
        data TEXT NOT NULL,
        source TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_by TEXT,
        updated_at TEXT,
        UNIQUE (kind, number)
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_acc_sheets_day ON acc_sheets (kind, day);');
    db.execute('''
      CREATE TABLE IF NOT EXISTS acc_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at TEXT NOT NULL DEFAULT (datetime('now')),
        username TEXT NOT NULL,
        action TEXT NOT NULL,
        kind TEXT,
        number INTEGER,
        before TEXT,
        after TEXT,
        reason TEXT
      );
    ''');
    // Who changed which role's access switches (Admin dashboard, 1.12.0).
    db.execute('''
      CREATE TABLE IF NOT EXISTS access_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at TEXT NOT NULL DEFAULT (datetime('now')),
        username TEXT NOT NULL,
        role TEXT NOT NULL,
        feature TEXT NOT NULL,
        enabled INTEGER NOT NULL
      );
    ''');
  }

  /// 1.13.0: health insurance (الضمان الصحي), a port of the hospital's
  /// "برنامج الضمان" (see utils/insurance.dart). One row per case:
  ///   number  the case number (قيد ضمان رقم), given by the server and
  ///           never given twice
  ///   pid     the patient, when picked from the records (else the name
  ///           is kept as typed)
  ///   before_fix  the shares before an amount check fix (for undo)
  ///   deleted_at  set = in the trash (Admin can restore it)
  /// ins_catalog is the operation price list; ins_log keeps every change.
  void _createInsuranceTables() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS ins_cases (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        number INTEGER NOT NULL UNIQUE,
        day TEXT NOT NULL,
        health_no TEXT NOT NULL DEFAULT '',
        pid TEXT,
        patient TEXT NOT NULL,
        insured TEXT NOT NULL DEFAULT '',
        phone TEXT NOT NULL DEFAULT '',
        doctor TEXT NOT NULL DEFAULT '',
        operation TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL,
        total REAL NOT NULL DEFAULT 0,
        dir_pct REAL,
        dir_share REAL NOT NULL DEFAULT 0,
        patient_share REAL NOT NULL DEFAULT 0,
        lab_fee REAL,
        notes TEXT NOT NULL DEFAULT '',
        before_fix TEXT,
        wa_at TEXT,
        printed_at TEXT,
        source TEXT,
        created_by TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_by TEXT,
        updated_at TEXT,
        deleted_at TEXT,
        deleted_by TEXT
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_ins_cases_day ON ins_cases (day);');
    db.execute('CREATE INDEX IF NOT EXISTS idx_ins_cases_pid ON ins_cases (pid);');
    db.execute('''
      CREATE TABLE IF NOT EXISTS ins_catalog (
        name TEXT PRIMARY KEY,
        total REAL NOT NULL DEFAULT 0,
        lab_fee REAL
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS ins_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at TEXT NOT NULL DEFAULT (datetime('now')),
        username TEXT NOT NULL,
        action TEXT NOT NULL,
        number INTEGER,
        before TEXT,
        after TEXT
      );
    ''');
  }

  void _createRadiologyAndBloodTables() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS radiology_exams (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        name_ar TEXT,
        modality TEXT NOT NULL DEFAULT 'xray' CHECK (modality IN ('xray', 'us', 'ct', 'mri', 'other')),
        body_part TEXT,
        active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    // A few common X-rays to start with (only into an empty list).
    if (db.select('SELECT COUNT(*) AS n FROM radiology_exams;').first['n'] == 0) {
      for (final (en, ar, part) in [
        ('Chest X-ray (PA)', 'أشعة صدر أمامية خلفية', 'Chest'),
        ('Chest X-ray (portable)', 'أشعة صدر محمولة', 'Chest'),
        ('Abdomen X-ray (erect)', 'أشعة بطن واقفاً', 'Abdomen'),
        ('KUB X-ray', 'أشعة الكلى والحالب والمثانة', 'Abdomen'),
        ('Pelvis X-ray', 'أشعة الحوض', 'Pelvis'),
        ('Cervical spine X-ray', 'أشعة الفقرات العنقية', 'Spine'),
        ('Lumbar spine X-ray', 'أشعة الفقرات القطنية', 'Spine'),
        ('Knee X-ray', 'أشعة الركبة', 'Knee'),
        ('Hand / wrist X-ray', 'أشعة اليد والرسغ', 'Hand'),
      ]) {
        db.execute("INSERT INTO radiology_exams (name, name_ar, modality, body_part) VALUES (?, ?, 'xray', ?);", [en, ar, part]);
      }
      db.execute("INSERT INTO radiology_exams (name, name_ar, modality, body_part) VALUES "
          "('Abdominal ultrasound', 'سونار البطن', 'us', 'Abdomen');");
    }
    db.execute('''
      CREATE TABLE IF NOT EXISTS radiology_orders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        exam_id INTEGER REFERENCES radiology_exams(id),
        exam_name TEXT NOT NULL,
        exam_name_ar TEXT,
        modality TEXT NOT NULL,
        priority TEXT NOT NULL DEFAULT 'routine' CHECK (priority IN ('routine', 'urgent')),
        notes TEXT,
        status TEXT NOT NULL DEFAULT 'ordered' CHECK (status IN ('ordered', 'done', 'reported', 'cancelled')),
        ordered_by TEXT NOT NULL,
        ordered_at TEXT NOT NULL DEFAULT (datetime('now')),
        done_by TEXT,
        done_at TEXT,
        findings TEXT,
        impression TEXT,
        abnormal INTEGER NOT NULL DEFAULT 0,
        reported_by TEXT,
        reported_at TEXT,
        version INTEGER NOT NULL DEFAULT 0,
        cancel_reason TEXT,
        cancelled_by TEXT,
        cancelled_at TEXT
      );
    ''');
    // Every version of a report, kept when it is corrected.
    db.execute('''
      CREATE TABLE IF NOT EXISTS radiology_report_versions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL REFERENCES radiology_orders(id),
        version INTEGER NOT NULL,
        findings TEXT NOT NULL,
        impression TEXT,
        abnormal INTEGER NOT NULL DEFAULT 0,
        reported_by TEXT NOT NULL,
        reported_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS radiology_images (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL REFERENCES radiology_orders(id),
        file_name TEXT NOT NULL,
        stored_name TEXT NOT NULL,
        mime TEXT NOT NULL,
        size INTEGER NOT NULL,
        uploaded_by TEXT NOT NULL,
        uploaded_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    // A bag: received ready for use, then crossmatched (reserved),
    // issued or discarded. flag_reason: failed the daily check.
    db.execute('''
      CREATE TABLE IF NOT EXISTS blood_units (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        unit_no TEXT NOT NULL UNIQUE COLLATE NOCASE,
        component TEXT NOT NULL CHECK (component IN ('RBC', 'WB', 'FFP', 'PLT', 'CRYO')),
        blood_group TEXT NOT NULL CHECK (blood_group IN ('O+', 'O-', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-')),
        collected_on TEXT,
        expiry TEXT NOT NULL,
        volume INTEGER,
        location TEXT,
        source TEXT,
        status TEXT NOT NULL DEFAULT 'available' CHECK (status IN ('available', 'reserved', 'issued', 'discarded')),
        flag_reason TEXT,
        received_by TEXT NOT NULL,
        received_at TEXT NOT NULL DEFAULT (datetime('now')),
        received_on TEXT,
        flagged_by TEXT,
        flagged_at TEXT,
        issued_pid TEXT,
        issued_name TEXT,
        issued_group TEXT,
        issued_ward TEXT,
        issued_to_nurse TEXT,
        issued_by TEXT,
        issued_at TEXT,
        discard_reason TEXT,
        discard_note TEXT,
        discarded_by TEXT,
        discarded_at TEXT
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS blood_checks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        day TEXT NOT NULL,
        fridge REAL,
        freezer REAL,
        bags INTEGER NOT NULL DEFAULT 0,
        problems TEXT,
        done_by TEXT NOT NULL,
        done_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS blood_crossmatches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        unit_id INTEGER NOT NULL REFERENCES blood_units(id),
        pid TEXT NOT NULL,
        patient_name TEXT,
        patient_group TEXT NOT NULL,
        method TEXT NOT NULL CHECK (method IN ('gel', 'ahg', 'saline')),
        note TEXT,
        request_id INTEGER,
        result TEXT NOT NULL CHECK (result IN ('compatible', 'incompatible')),
        status TEXT NOT NULL CHECK (status IN ('reserved', 'issued', 'cancelled', 'incompatible')),
        ward TEXT,
        done_by TEXT NOT NULL,
        done_at TEXT NOT NULL DEFAULT (datetime('now')),
        closed_by TEXT,
        closed_at TEXT
      );
    ''');
    // A doctor's or nurse's request for blood for a patient; done when
    // the bags are issued.
    db.execute('''
      CREATE TABLE IF NOT EXISTS blood_requests (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        component TEXT NOT NULL CHECK (component IN ('RBC', 'WB', 'FFP', 'PLT', 'CRYO')),
        bags INTEGER NOT NULL CHECK (bags BETWEEN 1 AND 20),
        urgency TEXT NOT NULL DEFAULT 'routine' CHECK (urgency IN ('routine', 'urgent', 'emergency')),
        note TEXT,
        status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done', 'cancelled')),
        requested_by TEXT NOT NULL,
        requested_at TEXT NOT NULL DEFAULT (datetime('now')),
        issued INTEGER NOT NULL DEFAULT 0,
        closed_by TEXT,
        closed_at TEXT,
        cancel_reason TEXT
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS blood_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at TEXT NOT NULL DEFAULT (datetime('now')),
        username TEXT NOT NULL,
        action TEXT NOT NULL,
        unit_no TEXT,
        pid TEXT,
        details TEXT
      );
    ''');
    for (final (name, on) in [
      ('idx_rad_orders_status', 'radiology_orders (status, pid)'),
      ('idx_rad_images_order', 'radiology_images (order_id)'),
      ('idx_blood_units_status', 'blood_units (status, component, blood_group)'),
      ('idx_blood_units_pid', 'blood_units (issued_pid)'),
      ('idx_blood_xm_status', 'blood_crossmatches (status, pid)'),
      ('idx_blood_requests', 'blood_requests (status, pid)'),
    ]) {
      db.execute('CREATE INDEX IF NOT EXISTS $name ON $on;');
    }
    // Prices can be charged automatically for an X-ray exam or for an
    // issued blood component.
    for (final col in ['radiology_exam_id INTEGER', 'blood_component TEXT']) {
      try {
        db.execute('ALTER TABLE billing_services ADD COLUMN $col;');
      } catch (_) {
        // Column already exists.
      }
    }
  }

  /// Changes Admin made in a part another role owns (1.10.0), e.g. a
  /// patient's details (Reception's) or a room assignment (the nurses').
  void _createEditLog() {
    // Notifications (1.10.0): one row per recipient. `ref` makes a
    // reminder once per user (unique with the type).
    db.execute('''
      CREATE TABLE IF NOT EXISTS notifications (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL,
        type TEXT NOT NULL,
        pid TEXT,
        ref TEXT,
        params TEXT,
        actor TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        read_at TEXT
      );
    ''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_notifications_user ON notifications (username, id);');
    db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_notifications_once ON notifications (username, type, ref);');
    db.execute('''
      CREATE TABLE IF NOT EXISTS edit_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at TEXT NOT NULL DEFAULT (datetime('now')),
        username TEXT NOT NULL,
        area TEXT NOT NULL,
        ref TEXT,
        details TEXT
      );
    ''');
  }

  void _createMoneyTables() {
    void addColumns(String table, List<String> cols) {
      for (final col in cols) {
        try {
          db.execute('ALTER TABLE $table ADD COLUMN $col;');
        } catch (_) {
          // Column already exists.
        }
      }
    }

    addColumns('rooms', ['daily_rate INTEGER']);
    // 1.32.0: the doctor's WhatsApp number (new-patient message).
    addColumns('doctors', ['username TEXT', 'whatsapp TEXT']);
    // A price can be charged automatically for a lab test or an
    // operation (matched by the OR booking's surgery type), and can carry
    // a default share for the doctor: a percent of the line or a fixed amount.
    addColumns('billing_services', [
      // 1.10.0: a category to group prices when picking items.
      'category TEXT',
      'lab_test_id INTEGER',
      'operation_name TEXT',
      "share_type TEXT CHECK (share_type IN ('percent', 'fixed'))",
      'share_value INTEGER',
    ]);
    // is_open: the stay invoice still collecting charges while the
    // patient is in hospital. discount_status: none | approved | pending
    // (over Billing's limit, waiting for Admin) | refused.
    addColumns('invoices', [
      // 1.10.0: an invoice for an outside patient (مراجع خارجي), not in
      // the patients table; who it is for is kept on the invoice.
      'is_outside INTEGER NOT NULL DEFAULT 0',
      'outside_name TEXT',
      'outside_phone TEXT',
      'outside_age TEXT',
      'outside_sex TEXT',
      'outside_note TEXT',
      'is_open INTEGER NOT NULL DEFAULT 0',
      'finalized_at TEXT',
      'discount_reason TEXT',
      "discount_status TEXT NOT NULL DEFAULT 'none'",
    ]);
    // auto_source: where an automatic charge came from (room stay, lab
    // order, OR booking); unique, so nothing is charged twice.
    // auto_edited: Billing changed it, so it is no longer recalculated.
    addColumns('invoice_items', [
      'auto_source TEXT',
      'auto_edited INTEGER NOT NULL DEFAULT 0',
      'doctor_name TEXT',
      "doctor_role TEXT CHECK (doctor_role IN ('surgeon', 'anaesthetist', 'consultant'))",
      'doctor_share INTEGER NOT NULL DEFAULT 0',
    ]);
    db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_invoice_items_auto ON invoice_items (auto_source) '
        'WHERE auto_source IS NOT NULL;');
    // Automatic charges Billing removed: never added again.
    db.execute('''
      CREATE TABLE IF NOT EXISTS billing_auto_skips (
        source TEXT PRIMARY KEY,
        removed_by TEXT NOT NULL,
        removed_at TEXT NOT NULL DEFAULT (datetime('now'))
      );
    ''');
    // Money a patient leaves on account (DEP-YYYY-NNNN), and money given
    // back from it (RFD-YYYY-NNNN). amount is the IQD value.
    for (final (table, extra) in [
      ('deposits', 'note TEXT, received_by TEXT NOT NULL, received_at TEXT NOT NULL DEFAULT (datetime(\'now\'))'),
      ('refunds', 'reason TEXT NOT NULL, refunded_by TEXT NOT NULL, refunded_at TEXT NOT NULL DEFAULT (datetime(\'now\'))'),
    ]) {
      db.execute('''
        CREATE TABLE IF NOT EXISTS $table (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          number TEXT NOT NULL UNIQUE,
          pid TEXT NOT NULL,
          amount INTEGER NOT NULL CHECK (amount > 0),
          currency TEXT NOT NULL DEFAULT 'IQD' CHECK (currency IN ('IQD', 'USD')),
          amount_cur INTEGER NOT NULL,
          rate INTEGER,
          method TEXT NOT NULL CHECK (method IN (${paymentMethods.map((m) => "'$m'").join(', ')})),
          shift_id INTEGER,
          $extra
        );
      ''');
    }
    // A cashier's shift (الصندوق): every payment, deposit and refund they
    // take belongs to their open shift; closing it stores the counted cash.
    db.execute('''
      CREATE TABLE IF NOT EXISTS cash_shifts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL,
        opened_at TEXT NOT NULL DEFAULT (datetime('now')),
        closed_at TEXT,
        expected_iqd INTEGER,
        expected_usd INTEGER,
        counted_iqd INTEGER,
        counted_usd INTEGER,
        note TEXT
      );
    ''');
    // Leave to discharge a patient who still owes money (Admin/Billing).
    db.execute('''
      CREATE TABLE IF NOT EXISTS discharge_approvals (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pid TEXT NOT NULL,
        owed INTEGER NOT NULL,
        reason TEXT NOT NULL,
        approved_by TEXT NOT NULL,
        approved_at TEXT NOT NULL DEFAULT (datetime('now')),
        used_at TEXT
      );
    ''');
    // Money paid out to doctors from their shares (DPO-YYYY-NNNN).
    db.execute('''
      CREATE TABLE IF NOT EXISTS doctor_payouts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        number TEXT NOT NULL UNIQUE,
        doctor_name TEXT NOT NULL,
        amount INTEGER NOT NULL CHECK (amount > 0),
        method TEXT NOT NULL CHECK (method IN (${paymentMethods.map((m) => "'$m'").join(', ')})),
        note TEXT,
        paid_by TEXT NOT NULL,
        paid_at TEXT NOT NULL DEFAULT (datetime('now')),
        shift_id INTEGER
      );
    ''');
    for (final (name, on) in [
      ('idx_deposits_pid', 'deposits (pid)'),
      ('idx_refunds_pid', 'refunds (pid)'),
      ('idx_payments_shift', 'payments (shift_id)'),
      ('idx_deposits_shift', 'deposits (shift_id)'),
      ('idx_refunds_shift', 'refunds (shift_id)'),
      ('idx_shifts_user', 'cash_shifts (username, closed_at)'),
      ('idx_discharge_approvals', 'discharge_approvals (pid, used_at)'),
      ('idx_payouts_doctor', 'doctor_payouts (doctor_name)'),
      ('idx_invoices_open', 'invoices (pid, is_open)'),
    ]) {
      db.execute('CREATE INDEX IF NOT EXISTS $name ON $on;');
    }
  }

  /// If there are no users yet (fresh install), create a default
  /// admin account so the hospital can log in for the first time.
  void _seedDefaultAdmin() {
    final result = db.select('SELECT COUNT(*) as c FROM users;');
    final count = result.first['c'] as int;
    if (count == 0) {
      final hash = Passwords.hash(defaultAdminPassword);
      db.execute(
        'INSERT INTO users (username, password_hash, role, must_change_password) VALUES (?, ?, ?, 1);',
        ['admin', hash, 'Admin'],
      );
      stdout.writeln(
          '[setup] No users found — created default admin account: username="admin" password="$defaultAdminPassword". You will be asked to change it at first sign-in.');
    }
  }

  /// Appends one row to the patient's movement history. Call this
  /// from route handlers whenever a patient's state meaningfully
  /// changes (registered, room assigned, surgery finished, removed).
  void logMovement(String pid, String action, {String? details, String? username}) {
    db.execute(
      'INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
      [pid, action, details, username],
    );
  }

  /// The well-known first-install password. Signing in with it always
  /// forces a password change, even on databases created before that
  /// rule existed.
  static const defaultAdminPassword = 'admin123';

  void close() {
    db.dispose();
    // An in-memory (test) database's temporary data folder goes with it.
    if (path == ':memory:' && Directory(dataDir).uri.pathSegments.any((s) => s.startsWith('hospital_data_'))) {
      try {
        Directory(dataDir).deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

/// A backup/restore problem with an API error code (see apiError).
class BackupException implements Exception {
  final String code;
  final String message;
  BackupException(this.code, this.message);
  @override
  String toString() => message;
}

int _savepointSeq = 0;

/// Runs [body] all-or-nothing: if it throws, every change it made to
/// [db] is undone, so a save that touches several tables (a payment and
/// the invoice totals and the audit line) can't stop half way.
///
/// Safe to nest: each call is a SQLite savepoint, which starts a
/// transaction when none is open and otherwise becomes part of the
/// outer one (a failing inner call that the caller catches undoes only
/// its own changes). [body] must be synchronous — the sqlite3 package
/// is, and awaiting inside would let another request's writes join the
/// transaction.
T inTransaction<T>(Database db, T Function() body) {
  final name = 'tx_${++_savepointSeq}';
  db.execute('SAVEPOINT $name;');
  try {
    final result = body();
    if (result is Future) {
      throw StateError('inTransaction: the body must not be async');
    }
    db.execute('RELEASE $name;');
    return result;
  } catch (_) {
    try {
      db.execute('ROLLBACK TO $name;');
      db.execute('RELEASE $name;');
    } catch (_) {
      // SQLite already rolled the whole transaction back itself (e.g.
      // disk full); there is nothing left to undo.
    }
    rethrow;
  }
}

/// SQL for "now" when stamping a patient's `updated_at`: like
/// datetime('now') but with milliseconds, so two saves in the same
/// second still count as different versions (see PUT /api/patients).
const patientStamp = "strftime('%Y-%m-%d %H:%M:%f', 'now')";

/// Formats a time the way SQLite's `datetime('now')` stores it — UTC,
/// `YYYY-MM-DD HH:MM:SS` — so it can be compared with stored values.
String sqliteUtc(DateTime t) {
  final u = t.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)} '
      '${two(u.hour)}:${two(u.minute)}:${two(u.second)}';
}
