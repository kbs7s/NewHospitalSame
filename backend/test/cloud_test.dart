import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/cloud/cloud_service.dart';
import 'package:hospital_backend/cloud/google_auth.dart';
import 'package:hospital_backend/utils/notify.dart';

import 'security_test.dart' show Srv;

/// 1.31.0: the Firebase add-on against a fake Google (token, Storage, FCM)
/// on localhost. The fake checks the RS256 signature of each sign-in.

AsymmetricKeyPair<RSAPublicKey, RSAPrivateKey> _keys() {
  final rnd = FortunaRandom()..seed(KeyParameter(Uint8List.fromList(List.generate(32, (_) => Random.secure().nextInt(256)))));
  final gen = RSAKeyGenerator()..init(ParametersWithRandom(RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64), rnd));
  final p = gen.generateKeyPair();
  return AsymmetricKeyPair(p.publicKey, p.privateKey);
}

String _pkcs8(RSAPrivateKey k) {
  final rsa = ASN1Sequence(elements: [
    ASN1Integer(BigInt.zero), ASN1Integer(k.modulus), ASN1Integer(k.publicExponent), ASN1Integer(k.privateExponent),
    ASN1Integer(k.p), ASN1Integer(k.q), ASN1Integer(k.privateExponent! % (k.p! - BigInt.one)),
    ASN1Integer(k.privateExponent! % (k.q! - BigInt.one)), ASN1Integer(k.q!.modInverse(k.p!)),
  ])..encode();
  final outer = ASN1Sequence(elements: [
    ASN1Integer(BigInt.zero),
    ASN1Sequence(elements: [ASN1ObjectIdentifier.fromIdentifierString('1.2.840.113549.1.1.1'), ASN1Null()]),
    ASN1OctetString(octets: rsa.encodedBytes),
  ])..encode();
  final b64 = base64.encode(outer.encodedBytes!);
  final lines = [for (var i = 0; i < b64.length; i += 64) b64.substring(i, min(i + 64, b64.length))];
  return '-----BEGIN PRIVATE KEY-----\n${lines.join('\n')}\n-----END PRIVATE KEY-----\n';
}

class FakeGoogle {
  late HttpServer server;
  final RSAPublicKey pub;
  final objects = <String, List<int>>{};
  final messages = <Map>[];
  final scopes = <String>[];
  int failUploads = 0;
  int badSignatures = 0;
  FakeGoogle(this.pub);

  String get base => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind('127.0.0.1', 0);
    var sessions = 0;
    final pending = <String, String>{};
    server.listen((req) async {
      final res = req.response;
      Future<void> send(int code, Object body, [Map<String, String> h = const {}]) async {
        res.statusCode = code;
        h.forEach(res.headers.set);
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(body));
        await res.close();
      }

      final p = req.uri.path;
      if (p == '/token') {
        final form = Uri.splitQueryString(await utf8.decodeStream(req));
        final parts = form['assertion']!.split('.');
        final v = RSASigner(SHA256Digest(), '0609608648016503040201')..init(false, PublicKeyParameter<RSAPublicKey>(pub));
        final ok = v.verifySignature(Uint8List.fromList(utf8.encode('${parts[0]}.${parts[1]}')),
            RSASignature(base64Url.decode(base64Url.normalize(parts[2]))));
        if (!ok) {
          badSignatures++;
          return send(401, {'error': 'invalid_grant'});
        }
        final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map;
        scopes.add(claims['scope'] as String);
        return send(200, {'access_token': 'tok-${claims['scope'].hashCode}', 'expires_in': 3600});
      }
      if ((req.headers.value('authorization') ?? '').isEmpty && !p.startsWith('/session/')) return send(401, {});
      if (p.startsWith('/upload/storage/v1/b/')) {
        final name = req.uri.queryParameters['name']!;
        expect(req.uri.queryParameters['ifGenerationMatch'], '0', reason: 'never overwrite');
        if (objects.containsKey(name)) {
          await req.drain<void>();
          return send(412, {'error': 'exists'});
        }
        if (failUploads > 0) {
          failUploads--;
          await req.drain<void>();
          return send(503, {'error': 'backend error'});
        }
        if (req.uri.queryParameters['uploadType'] == 'media') {
          objects[name] = await req.expand((b) => b).toList();
          return send(200, {'name': name});
        }
        await req.drain<void>();
        final id = 'S${sessions++}';
        pending[id] = name;
        return send(200, {}, {'location': '$base/session/$id'});
      }
      if (p.startsWith('/session/')) {
        final name = pending.remove(p.split('/').last)!;
        final bytes = await req.expand((b) => b).toList();
        objects[name] = bytes;
        return send(200, {'name': name, 'md5Hash': base64.encode(c.md5.convert(bytes).bytes)});
      }
      if (p.endsWith('/messages:send')) {
        final m = jsonDecode(await utf8.decodeStream(req)) as Map;
        messages.add(m);
        if ((m['message']['token'] as String).startsWith('dead')) return send(404, {'error': {'status': 'NOT_FOUND', 'details': [{'errorCode': 'UNREGISTERED'}]}});
        return send(200, {'name': 'projects/x/messages/1'});
      }
      return send(404, {});
    });
  }
}

void main() {
  late Srv s;
  late FakeGoogle g;
  late String keyFile;
  final keys = _keys();

  setUp(() async {
    s = await Srv.start();
    g = FakeGoogle(keys.publicKey);
    await g.start();
    final cloud = cloudOf[s.appDb]!;
    cloud.storageBase = g.base;
    cloud.fcmBase = g.base;
    keyFile = jsonEncode({
      'type': 'service_account', 'project_id': 'hosp-test', 'private_key_id': 'abc',
      'private_key': _pkcs8(keys.privateKey), 'client_email': 'backup@hosp-test.iam.gserviceaccount.com',
      'token_uri': '${g.base}/token',
    });
  });
  tearDown(() async {
    cloudOf[s.appDb]!.dispose();
    await g.server.close(force: true);
    await s.close();
  });

  Future<void> configure({bool push = false}) async {
    await s.stepUp(s.admin, 'admin-pass-1');
    final (c1, b1, _) = await s.j('POST', '/api/cloud/credentials', token: s.admin, body: {'text': keyFile});
    expect(c1, 200, reason: '$b1');
    final (c2, b2, _) = await s.j('PUT', '/api/cloud/settings', token: s.admin, body: {
      'bucket': 'hosp-test.firebasestorage.app', 'prefix': 'hospital-a', 'offsiteEnabled': true, 'pushEnabled': push,
      'web': {'apiKey': 'AIzaTest', 'projectId': 'hosp-test', 'messagingSenderId': '123', 'appId': '1:123:web:9', 'vapidKey': 'BVapidKey'},
    });
    expect(c2, 200, reason: '$b2');
  }

  test('the service-account key is checked, kept sealed, and never shown', () async {
    expect(() => ServiceAccount.parse('{"type":"user"}'), throwsFormatException);
    expect(() => ServiceAccount.parse('not json'), throwsFormatException);
    final nurse = await s.user('nn', 'Nurse');
    expect((await s.j('GET', '/api/cloud/status', token: nurse)).$1, 403);
    final fresh = await s.login('admin', 'admin-pass-1');
    expect((await s.j('POST', '/api/cloud/credentials', token: fresh, body: {'text': keyFile})).$2['code'], 'step_up_required');
    await configure();
    final sealed = File('${s.appDb.dataDir}/keys/google-service-account.enc').readAsStringSync();
    expect(sealed.contains('PRIVATE KEY'), isFalse);
    final (_, st, _) = await s.j('GET', '/api/cloud/status', token: s.admin);
    expect(st['credentials'], {'clientEmail': 'backup@hosp-test.iam.gserviceaccount.com', 'projectId': 'hosp-test'});
    expect(jsonEncode(st).contains('PRIVATE'), isFalse);
    // Not in the database or its backups either.
    expect(s.count("SELECT COUNT(*) FROM app_settings WHERE value LIKE '%PRIVATE KEY%';"), 0);
  });

  test('off-site: the encrypted backup is copied byte for byte, checked, never overwritten', () async {
    await configure();
    final path = await s.appDb.createBackup();
    final (c1, r1, _) = await s.j('POST', '/api/cloud/offsite/upload-now', token: s.admin);
    expect([c1, r1['ok']], [200, true], reason: '$r1');
    final name = File(path).uri.pathSegments.last;
    expect(g.objects['hospital-a/$name'], File(path).readAsBytesSync());
    expect(g.objects.containsKey('hospital-a/$name.json'), isTrue);
    expect(latin1.decode(g.objects['hospital-a/$name']!).contains('SQLite format 3'), isFalse, reason: 'Google gets only ciphertext');
    expect(g.badSignatures, 0);
    expect(g.scopes.first, CloudService.storageScope);
    expect((await s.j('POST', '/api/cloud/offsite/upload-now', token: s.admin)).$2['note'], 'Nothing new to copy');
    // A lost answer: the server tries again and Google says "exists" → fine.
    s.appDb.db.execute('DELETE FROM cloud_uploads;');
    expect((await s.j('POST', '/api/cloud/offsite/upload-now', token: s.admin)).$2['ok'], isTrue);
    expect(s.count("SELECT COUNT(*) FROM security_audit WHERE action = 'OFFSITE_UPLOAD' AND outcome = 'ok';"), 2);
    final items = {for (final i in (await s.j('GET', '/api/security/status', token: s.admin)).$2['items'] as List) i['id']: i['status']};
    expect(items['offsite_backup'], 'protected');
  });

  test('off-site: plain backups are never sent; a failure is reported and retried', () async {
    await configure();
    final cloud = cloudOf[s.appDb]!;
    s.appDb.encryptBackups = () => false;
    final plain = await s.appDb.createBackup(label: 'plain');
    expect(plain.endsWith('.db'), isTrue);
    await expectLater(cloud.uploadBackup(plain), throwsA(isA<CloudException>().having((e) => e.code, 'code', 'cloud_plain_backup')));
    expect((await cloud.syncNow())['note'], 'Nothing new to copy');
    s.appDb.encryptBackups = () => true;
    await s.appDb.createBackup();
    g.failUploads = 1;
    final r = await cloud.syncNow();
    expect(r['ok'], isFalse);
    expect(s.count("SELECT COUNT(*) FROM notifications WHERE type = 'backup_failed';"), greaterThan(0));
    var items = {for (final i in (await s.j('GET', '/api/security/status', token: s.admin)).$2['items'] as List) i['id']: i['status']};
    expect(items['offsite_backup'], 'vulnerable');
    expect((await cloud.syncNow())['ok'], isTrue, reason: 'the next run succeeds');
    items = {for (final i in (await s.j('GET', '/api/security/status', token: s.admin)).$2['items'] as List) i['id']: i['status']};
    expect(items['offsite_backup'], 'protected');
  });

  test('push: a notification reaches the registered device with no patient details; dead tokens are dropped', () async {
    await configure(push: true);
    final doc = await s.user('drz', 'Doctor');
    final (c0, cfg, _) = await s.j('GET', '/api/push/config', token: doc);
    expect([c0, cfg['enabled'], cfg['vapidKey']], [200, true, 'BVapidKey']);
    expect((await s.j('POST', '/api/push/register', token: doc, body: {'token': 'short'})).$1, 400);
    final good = 'fcm-token-${'x' * 40}';
    expect((await s.j('POST', '/api/push/register', token: doc, body: {'token': good, 'platform': 'web', 'lang': 'ar'})).$1, 200);
    expect((await s.j('POST', '/api/push/register', token: doc, body: {'token': 'dead-${'y' * 40}', 'platform': 'web', 'lang': 'en'})).$1, 200);
    expect((await s.j('POST', '/api/push/register', token: doc, body: {'token': 'other-${'z' * 40}', 'platform': 'android'})).$1, 400);

    await s.patient('P77');
    s.appDb.db.execute("UPDATE patients SET p_name = 'Zainab Secret' WHERE pid = 'P77';");
    notifyUsers(s.appDb.db, 'lab_result', ['drz'], pid: 'P77', params: {'test': 'HIV'});
    for (var i = 0; i < 100 && g.messages.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    expect(g.messages, hasLength(2));
    final all = jsonEncode(g.messages);
    expect(all.contains('Zainab') || all.contains('P77') || all.contains('HIV'), isFalse, reason: 'no patient data leaves the hospital');
    final ar = g.messages.firstWhere((m) => m['message']['token'] == good)['message'];
    expect(ar['notification'], {'title': 'نتيجة مختبر جديدة', 'body': 'افتح PatientFlow للاطلاع.'});
    expect(ar['data'], {'type': 'lab_result'});
    for (var i = 0; i < 50 && s.count('SELECT COUNT(*) FROM push_devices;') > 1; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(s.count('SELECT COUNT(*) FROM push_devices;'), 1, reason: 'the dead token was removed');
    expect(g.scopes, contains(CloudService.fcmScope));

    // Turned off: nothing is sent.
    await s.stepUp(s.admin, 'admin-pass-1');
    await s.j('PUT', '/api/cloud/settings', token: s.admin, body: {'pushEnabled': false});
    notifyUsers(s.appDb.db, 'lab_result', ['drz'], ref: 'second');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(g.messages, hasLength(2));
    expect((await s.j('GET', '/api/push/config', token: doc)).$2, {'enabled': false});
  });

  test('web push hosts are allowed in the CSP only while push is set up', () async {
    final cloud = cloudOf[s.appDb]!;
    expect(cloud.cspHosts, isEmpty);
    await configure(push: true);
    expect(cloud.cspHosts, contains('https://fcmregistrations.googleapis.com'));
    expect(cloud.updateSettings({'web': {'apiKey': '<script>'}}), isNotNull);
    expect(cloud.updateSettings({'bucket': 'Bad Bucket!'}), isNotNull);
    expect(cloud.updateSettings({'prefix': '../up'}), isNotNull);
  });
}
