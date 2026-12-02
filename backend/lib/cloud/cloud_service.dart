import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../db.dart';
import '../security/audit_chain.dart';
import '../security/security.dart';
import '../utils/notify.dart';
import '../utils/server_log.dart';
import 'google_auth.dart';

/// 1.31.0: Firebase as an add-on. The hospital server and its database
/// stay in the hospital and keep working with no internet; Firebase only
/// gets:
///
/// 1. **Off-site backup copies** — the already-encrypted backup files
///    (`.db.enc`) are uploaded to the Firebase Storage / Google Cloud
///    Storage bucket. Google cannot read them: the key stays on the
///    server PC and in the exported keyring. Uploads never overwrite
///    (`ifGenerationMatch=0`) and are checked against the local MD5. The
///    service account should only be allowed to *create* objects
///    ("Storage Object Creator"), so ransomware on the PC cannot delete
///    the cloud copies; old copies are removed by a bucket lifecycle rule.
///    Plain (unencrypted) backups are never uploaded.
/// 2. **Push notifications** (Firebase Cloud Messaging, HTTP v1) to the
///    devices people registered — a generic title per kind ("New lab
///    result") and "Open PatientFlow". **No patient name, number or any
///    medical detail is ever sent.**
///
/// Crash reports (Crashlytics) belong in the phone app; the browser
/// version and the server already report errors to Admin → Error log.
class CloudService {
  final AppDatabase appDb;
  final Security sec;
  final HttpClient http;

  /// Google endpoints (tests point them at a fake server).
  String storageBase;
  String fcmBase;

  CloudService(this.appDb, this.sec,
      {HttpClient? client, this.storageBase = 'https://storage.googleapis.com', this.fcmBase = 'https://fcm.googleapis.com'})
      : http = client ?? (HttpClient()..findProxy = HttpClient.findProxyFromEnvironment) {
    http.connectionTimeout = const Duration(seconds: 20);
    _ensureTables();
  }

  static const storageScope = 'https://www.googleapis.com/auth/devstorage.read_write';
  static const fcmScope = 'https://www.googleapis.com/auth/firebase.messaging';

  void _ensureTables() {
    final db = appDb.db;
    db.execute('''
      CREATE TABLE IF NOT EXISTS cloud_uploads (
        name TEXT PRIMARY KEY,
        uploaded_at TEXT NOT NULL DEFAULT (datetime('now')),
        object TEXT NOT NULL,
        md5 TEXT NOT NULL,
        size INTEGER NOT NULL
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS push_devices (
        id INTEGER PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        token TEXT NOT NULL UNIQUE,
        platform TEXT NOT NULL,
        lang TEXT NOT NULL DEFAULT 'ar',
        created_at TEXT NOT NULL DEFAULT (datetime('now')),
        last_sent_at TEXT,
        last_error TEXT
      );
    ''');
  }

  /// After a restore the database may be from before 1.31.
  void reinit() => _ensureTables();

  // ---- settings -----------------------------------------------------

  Map<String, Object?> get settings {
    Map<String, Object?> web = {};
    try {
      web = (jsonDecode(appDb.setting('cloud_web') ?? '{}') as Map).cast<String, Object?>();
    } catch (_) {}
    return {
      'bucket': appDb.setting('cloud_bucket') ?? '',
      'prefix': appDb.setting('cloud_prefix') ?? 'patientflow-backups',
      'offsiteEnabled': appDb.setting('cloud_offsite') == '1',
      'pushEnabled': appDb.setting('cloud_push') == '1',
      'web': web,
    };
  }

  static final _bucketRe = RegExp(r'^[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]$');
  static final _prefixRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_\-/]{0,100}$');
  static const _webKeys = {'apiKey', 'authDomain', 'projectId', 'messagingSenderId', 'appId', 'vapidKey', 'storageBucket'};

  /// Checks and saves; returns an error text or null.
  String? updateSettings(Map b) {
    if (b.containsKey('bucket')) {
      final v = '${b['bucket'] ?? ''}'.trim().replaceFirst(RegExp(r'^gs://'), '');
      if (v.isNotEmpty && !_bucketRe.hasMatch(v)) return 'Not a bucket name (e.g. my-hospital.firebasestorage.app)';
      appDb.putSetting('cloud_bucket', v.isEmpty ? null : v);
    }
    if (b.containsKey('prefix')) {
      final v = '${b['prefix'] ?? ''}'.trim().replaceAll(RegExp(r'^/+|/+$'), '');
      if (v.isNotEmpty && (!_prefixRe.hasMatch(v) || v.contains('..'))) return 'The folder name may use letters, digits, - _ and /';
      appDb.putSetting('cloud_prefix', v.isEmpty ? null : v);
    }
    if (b.containsKey('web')) {
      final w = b['web'];
      if (w is! Map) return 'web must be an object';
      final clean = <String, String>{};
      for (final e in w.entries) {
        if (!_webKeys.contains(e.key)) return 'Unknown web setting ${e.key}';
        final s = '${e.value ?? ''}'.trim();
        if (s.length > 300 || RegExp(r'''[<>"'\s]''').hasMatch(s)) return 'Bad value for ${e.key}';
        if (s.isNotEmpty) clean['${e.key}'] = s;
      }
      appDb.putSetting('cloud_web', jsonEncode(clean));
    }
    for (final (k, name) in [('offsiteEnabled', 'cloud_offsite'), ('pushEnabled', 'cloud_push')]) {
      if (b.containsKey(k)) {
        if (b[k] is! bool) return '$k must be true or false';
        appDb.putSetting(name, b[k] == true ? '1' : null);
      }
    }
    return null;
  }

  /// The Firebase web config for the browser — public identifiers only
  /// (Firebase's apiKey/appId are not secrets); empty if push is off.
  Map<String, Object?> get webConfig {
    final s = settings;
    final w = s['web'] as Map;
    final ok = s['pushEnabled'] == true && w['apiKey'] != null && w['projectId'] != null && w['messagingSenderId'] != null && w['appId'] != null && w['vapidKey'] != null;
    return ok ? {'enabled': true, ...w} : {'enabled': false};
  }

  /// Hosts the browser must reach for web push (added to the CSP).
  List<String> get cspHosts => webConfig['enabled'] == true
      ? const ['https://fcmregistrations.googleapis.com', 'https://firebaseinstallations.googleapis.com', 'https://fcm.googleapis.com']
      : const [];

  // ---- credentials (sealed with the server keyring) -------------------

  String get _credPath => appDb.dataPath(['keys', 'google-service-account.enc']);
  ServiceAccount? _account;
  GoogleAuth? _auth;

  ServiceAccount? get account {
    if (_account != null) return _account;
    final f = File(_credPath);
    if (!f.existsSync()) return null;
    try {
      _account = ServiceAccount.parse(sec.open(f.readAsStringSync()));
    } catch (e) {
      ServerLog.error('[cloud] the saved service-account key cannot be read', e);
    }
    return _account;
  }

  GoogleAuth? get _google {
    final a = account;
    if (a == null) return null;
    return _auth ??= GoogleAuth(a, http);
  }

  /// Saves the service-account key (Admin, step-up). Throws FormatException.
  ServiceAccount setCredentials(String text) {
    final a = ServiceAccount.parse(text);
    final f = File(_credPath);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(sec.seal(text), flush: true);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', f.path]);
      } catch (_) {}
    }
    _account = a;
    _auth = null;
    return a;
  }

  void removeCredentials() {
    final f = File(_credPath);
    if (f.existsSync()) f.deleteSync();
    _account = null;
    _auth = null;
  }

  // ---- 1. off-site backups -------------------------------------------

  bool _uploading = false;

  /// Uploads [path] (an encrypted backup) and its checksum file. Returns
  /// the object name. Throws [CloudException].
  Future<String> uploadBackup(String path) async {
    final s = settings;
    final bucket = s['bucket'] as String;
    final g = _google;
    if (bucket.isEmpty || g == null) throw CloudException('cloud_not_configured', 'Set the bucket and the service-account key first');
    if (!path.endsWith('.db.enc')) {
      throw CloudException('cloud_plain_backup', 'Only encrypted backups are copied off-site. Turn on backup encryption.');
    }
    final file = File(path);
    final name = file.uri.pathSegments.last;
    final object = '${s['prefix']}/$name';
    final token = await g.token([storageScope]);
    final md5Local = base64.encode((await md5.bind(file.openRead()).first).bytes);
    final size = file.lengthSync();

    // Resumable upload: start a session, then send the file in one stream.
    final start = await http.postUrl(Uri.parse('$storageBase/upload/storage/v1/b/${Uri.encodeComponent(bucket)}/o').replace(
        queryParameters: {'uploadType': 'resumable', 'name': object, 'ifGenerationMatch': '0'}));
    start.headers
      ..set('authorization', 'Bearer $token')
      ..set('x-upload-content-type', 'application/octet-stream')
      ..set('x-upload-content-length', '$size')
      ..contentType = ContentType.json;
    start.write(jsonEncode({
      'name': object,
      'metadata': {'patientflow': 'encrypted-backup', 'md5': md5Local},
    }));
    final sres = await start.close();
    final stext = await utf8.decodeStream(sres);
    if (sres.statusCode == 412) {
      // Already there (a retry after a lost answer): fine, nothing overwritten.
      _recordUpload(name, object, md5Local, size);
      return object;
    }
    final session = sres.headers.value('location');
    if (sres.statusCode != 200 || session == null) {
      throw CloudException('cloud_upload_failed', 'Google refused the upload (${sres.statusCode}): ${_short(stext)}');
    }
    final put = await http.putUrl(Uri.parse(session));
    put.headers
      ..set('content-type', 'application/octet-stream')
      ..contentLength = size;
    await put.addStream(file.openRead());
    final pres = await put.close();
    final ptext = await utf8.decodeStream(pres);
    if (pres.statusCode == 412) {
      _recordUpload(name, object, md5Local, size);
      return object;
    }
    if (pres.statusCode != 200 && pres.statusCode != 201) {
      throw CloudException('cloud_upload_failed', 'The upload did not finish (${pres.statusCode}): ${_short(ptext)}');
    }
    final remoteMd5 = (jsonDecode(ptext) as Map)['md5Hash'];
    if (remoteMd5 != md5Local) {
      throw CloudException('cloud_upload_corrupt', 'The copy in the cloud does not match the file (MD5 $remoteMd5 ≠ $md5Local)');
    }
    // The small checksum file too (best effort).
    final side = File('$path.json');
    if (side.existsSync()) {
      try {
        await _simpleUpload(bucket, '$object.json', side.readAsBytesSync(), token, 'application/json');
      } catch (e) {
        ServerLog.warn('[cloud] checksum file not uploaded: $e');
      }
    }
    _recordUpload(name, object, md5Local, size);
    return object;
  }

  Future<void> _simpleUpload(String bucket, String object, List<int> bytes, String token, String type) async {
    final req = await http.postUrl(Uri.parse('$storageBase/upload/storage/v1/b/${Uri.encodeComponent(bucket)}/o')
        .replace(queryParameters: {'uploadType': 'media', 'name': object, 'ifGenerationMatch': '0'}));
    req.headers
      ..set('authorization', 'Bearer $token')
      ..set('content-type', type)
      ..contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close();
    await res.drain<void>();
    if (res.statusCode != 200 && res.statusCode != 412) throw CloudException('cloud_upload_failed', 'HTTP ${res.statusCode}');
  }

  void _recordUpload(String name, String object, String md5, int size) => appDb.db.execute(
      'INSERT OR REPLACE INTO cloud_uploads (name, object, md5, size) VALUES (?, ?, ?, ?);', [name, object, md5, size]);

  /// The newest encrypted backup not yet in the cloud is uploaded (one at
  /// a time; called after each backup and every hour). Failures are
  /// logged, recorded for the Security Center, and Admin is told once a
  /// day; the next run tries again.
  Future<Map<String, Object?>> syncNow({String actor = 'system'}) async {
    if (_uploading) return {'ok': false, 'error': 'An upload is already running'};
    final s = settings;
    if (s['offsiteEnabled'] != true) return {'ok': false, 'error': 'Off-site copies are off'};
    final pending = appDb.listBackups().where((b) => b['encrypted'] == true).map((b) => b['name'] as String).where((n) =>
        appDb.db.select('SELECT 1 FROM cloud_uploads WHERE name = ?;', [n]).isEmpty).toList();
    if (pending.isEmpty) return {'ok': true, 'uploaded': null, 'note': 'Nothing new to copy'};
    final name = pending.first; // newest first
    _uploading = true;
    final sw = Stopwatch()..start();
    try {
      final object = await uploadBackup('${appDb.backupDirPath}${Platform.pathSeparator}$name');
      final r = {'ok': true, 'uploaded': name, 'object': object, 'ms': sw.elapsedMilliseconds, 'at': DateTime.now().toUtc().toIso8601String()};
      appDb.putSetting('cloud_last_upload', jsonEncode(r));
      SecurityAudit.record(appDb.db, 'OFFSITE_UPLOAD', actor: actor, target: object, detail: {'ms': sw.elapsedMilliseconds});
      ServerLog.info('[cloud] off-site copy saved: $object (${sw.elapsedMilliseconds} ms)');
      return r;
    } catch (e) {
      final r = {'ok': false, 'name': name, 'error': '$e', 'code': e is CloudException ? e.code : 'cloud_error', 'at': DateTime.now().toUtc().toIso8601String()};
      appDb.putSetting('cloud_last_upload_error', jsonEncode(r));
      SecurityAudit.record(appDb.db, 'OFFSITE_UPLOAD', actor: actor, target: name, outcome: 'failed', detail: {'error': '$e'});
      ServerLog.warn('[cloud] off-site copy failed: $e');
      final day = DateTime.now().toUtc().toIso8601String().substring(0, 10);
      notifyRoles(appDb.db, 'backup_failed', ref: 'offsite:$day', params: {'error': 'Off-site copy: $e'});
      return r;
    } finally {
      _uploading = false;
    }
  }

  Map<String, Object?> get offsiteStatus {
    Map? last, err;
    try {
      last = jsonDecode(appDb.setting('cloud_last_upload') ?? 'null') as Map?;
      err = jsonDecode(appDb.setting('cloud_last_upload_error') ?? 'null') as Map?;
    } catch (_) {}
    final lastAt = DateTime.tryParse('${last?['at'] ?? ''}');
    final errAt = DateTime.tryParse('${err?['at'] ?? ''}');
    final failing = errAt != null && (lastAt == null || errAt.isAfter(lastAt));
    return {
      'configured': (settings['bucket'] as String).isNotEmpty && account != null,
      'enabled': settings['offsiteEnabled'],
      'lastUpload': last,
      'lastError': failing ? err : null,
      'copies': appDb.db.select('SELECT COUNT(*) AS n FROM cloud_uploads;').first['n'],
      'pending': appDb.listBackups().where((b) => b['encrypted'] == true).where((b) =>
          appDb.db.select('SELECT 1 FROM cloud_uploads WHERE name = ?;', [b['name']]).isEmpty).length,
    };
  }

  // ---- 2. push notifications ----------------------------------------

  /// Generic titles per kind: never a name, number or medical detail.
  static const _titles = <String, (String, String)>{
    'lab_result': ('New lab result', 'نتيجة مختبر جديدة'),
    'lab_order': ('New lab order', 'طلب مختبر جديد'),
    'rad_order': ('New imaging order', 'طلب أشعة جديد'),
    'rad_result': ('New imaging report', 'تقرير أشعة جديد'),
    'patient_admitted': ('Patient arrived', 'وصول مريض'),
    'patient_assigned': ('A patient was assigned to you', 'تم تعيين مريض لك'),
    'room_assigned': ('Room assigned', 'تم تخصيص غرفة'),
    'transfer': ('Patient transfer', 'نقل مريض'),
    'medication_due': ('Medication due', 'موعد دواء'),
    'doctor_order': ('New doctor order', 'أمر طبيب جديد'),
    'blood_request': ('Blood request', 'طلب دم'),
    'blood_ready': ('Blood is ready', 'الدم جاهز'),
    'blood_low': ('Blood stock low', 'مخزون الدم منخفض'),
    'blood_temp': ('Blood fridge temperature', 'حرارة ثلاجة الدم'),
    'discharge_approved': ('Discharge approved', 'تمت الموافقة على الخروج'),
    'discharge_blocked': ('Discharge needs attention', 'الخروج يحتاج متابعة'),
    'charge_request': ('Payment request', 'طلب تسديد'),
    'change_pending': ('Approval waiting', 'موافقة بانتظارك'),
    'discount_pending': ('Discount waiting', 'خصم بانتظار الموافقة'),
    'account_locked': ('Account locked', 'حساب مقفل'),
    'security_alert': ('Security alert', 'تنبيه أمني'),
    'backup_failed': ('Backup problem', 'مشكلة في النسخ الاحتياطي'),
    'test': ('PatientFlow test message', 'رسالة اختبار من PatientFlow'),
  };

  static (String, String) titleFor(String type, String lang) {
    final t = _titles[type] ?? ('New notification', 'إشعار جديد');
    return lang == 'en'
        ? (t.$1, 'Open PatientFlow to see it.')
        : (t.$2, 'افتح PatientFlow للاطلاع.');
  }

  /// Called by notifyUsers for each new notification. Sends in the
  /// background; never slows the request that caused it.
  void onNotified(String type, List<String> usernames) {
    if (usernames.isEmpty || settings['pushEnabled'] != true || account == null) return;
    final rows = appDb.db.select(
        'SELECT d.id, d.token, d.lang FROM push_devices d JOIN users u ON u.id = d.user_id '
        'WHERE u.username IN (${List.filled(usernames.length, '?').join(', ')}) AND COALESCE(u.disabled, 0) = 0;',
        usernames);
    for (final r in rows) {
      unawaited(_send(r['id'] as int, r['token'] as String, type, r['lang'] as String).catchError((Object e) {
        ServerLog.warn('[push] $e');
        return false;
      }));
    }
  }

  /// One message to one device. Removes tokens Google says are dead.
  Future<bool> _send(int deviceId, String token, String type, String lang) async {
    final g = _google;
    final a = account;
    if (g == null || a == null) return false;
    final (title, body) = titleFor(type, lang);
    final access = await g.token([fcmScope]);
    final req = await http.postUrl(Uri.parse('$fcmBase/v1/projects/${Uri.encodeComponent(a.projectId)}/messages:send'));
    req.headers
      ..set('authorization', 'Bearer $access')
      ..contentType = ContentType.json;
    req.write(jsonEncode({
      'message': {
        'token': token,
        'notification': {'title': title, 'body': body},
        'data': {'type': type},
        'android': {'priority': 'high'},
        'webpush': {
          'headers': {'Urgency': 'high'},
          'notification': {'icon': '/assets/icons/Icon-192.png', 'tag': type},
        },
      },
    }));
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    if (res.statusCode == 200) {
      appDb.db.execute("UPDATE push_devices SET last_sent_at = datetime('now'), last_error = NULL WHERE id = ?;", [deviceId]);
      return true;
    }
    final dead = res.statusCode == 404 || text.contains('UNREGISTERED') || (res.statusCode == 400 && text.contains('registration token'));
    if (dead) {
      appDb.db.execute('DELETE FROM push_devices WHERE id = ?;', [deviceId]);
    } else {
      appDb.db.execute('UPDATE push_devices SET last_error = ? WHERE id = ?;', ['${res.statusCode}: ${_short(text, 200)}', deviceId]);
    }
    return false;
  }

  /// A test message to [userId]'s devices; returns how many got it.
  Future<int> sendTest(int userId) async {
    var n = 0;
    for (final r in appDb.db.select('SELECT id, token, lang FROM push_devices WHERE user_id = ?;', [userId])) {
      if (await _send(r['id'] as int, r['token'] as String, 'test', r['lang'] as String)) n++;
    }
    return n;
  }

  void registerDevice(int userId, String token, String platform, String lang) => appDb.db.execute(
      'INSERT INTO push_devices (user_id, token, platform, lang) VALUES (?, ?, ?, ?) '
      'ON CONFLICT(token) DO UPDATE SET user_id = excluded.user_id, platform = excluded.platform, lang = excluded.lang, last_error = NULL;',
      [userId, token, platform, lang]);

  bool unregisterDevice(int userId, String token) {
    appDb.db.execute('DELETE FROM push_devices WHERE user_id = ? AND token = ?;', [userId, token]);
    return appDb.db.updatedRows > 0;
  }

  Timer? _timer;
  void startTimers() {
    _timer ??= Timer.periodic(const Duration(hours: 1), (_) {
      if (settings['offsiteEnabled'] == true) unawaited(syncNow());
    });
  }

  void dispose() {
    _timer?.cancel();
    http.close(force: true);
  }
}

String _short(String s, [int n = 300]) => s.length > n ? '${s.substring(0, n)}…' : s;
