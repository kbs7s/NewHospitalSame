import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/sessions.dart';
import 'package:hospital_backend/utils/tls.dart';

/// Optional HTTPS: serve with a PEM or PFX certificate and report the
/// fingerprint devices will pin. Certificates are made on the fly with
/// openssl (bundled with Git for Windows); skipped if it isn't there.
void main() {
  String? openssl;
  for (final c in ['openssl', r'C:\Program Files\Git\mingw64\bin\openssl.exe', r'C:\Program Files\Git\usr\bin\openssl.exe']) {
    try {
      if (Process.runSync(c, ['version']).exitCode == 0) {
        openssl = c;
        break;
      }
    } catch (_) {}
  }

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('hospital_tls_'));
  tearDown(() async => dir.delete(recursive: true));

  void run(List<String> args) {
    final r = Process.runSync(openssl!, args, workingDirectory: dir.path);
    if (r.exitCode != 0) fail('openssl ${args.first}: ${r.stderr}');
  }

  String opensslFingerprint() {
    final r = Process.runSync(openssl!, ['x509', '-in', 'cert.pem', '-noout', '-fingerprint', '-sha256'],
        workingDirectory: dir.path);
    return (r.stdout as String).split('=').last.trim().toUpperCase();
  }

  Future<void> checkServer(String cert, {String? key, String? password}) async {
    final appDb = AppDatabase.open(path: ':memory:');
    final server = await shelf_io.serve(
      buildHandler(appDb, SessionStore(appDb.db), logging: false),
      InternetAddress.loopbackIPv4,
      0,
      securityContext: buildSecurityContext(cert: cert, key: key, password: password),
    );
    try {
      // The fingerprint the server prints is the real certificate's.
      final fp = await ownFingerprint(server.port);
      expect(fp, opensslFingerprint());

      // A client that pins that fingerprint gets through…
      final pinned = HttpClient()..badCertificateCallback = (c, host, port) => fingerprintOf(c) == fp;
      final res = await (await pinned.getUrl(Uri.parse('https://localhost:${server.port}/api/settings/branding'))).close();
      expect(res.statusCode, 200);
      expect((jsonDecode(await res.transform(utf8.decoder).join()) as Map)['currency'], 'IQD');
      pinned.close(force: true);

      // …one that trusts nothing it doesn't know is refused.
      final strict = HttpClient();
      await expectLater(
          () async => (await strict.getUrl(Uri.parse('https://localhost:${server.port}/api/settings/branding'))).close(),
          throwsA(isA<HandshakeException>()));
      strict.close(force: true);
    } finally {
      await server.close(force: true);
      appDb.close();
    }
  }

  test('HTTPS with a PEM certificate and key', () async {
    run(['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'key.pem', '-out', 'cert.pem',
        '-days', '2', '-subj', '/CN=localhost']);
    await checkServer('${dir.path}/cert.pem', key: '${dir.path}/key.pem');
  }, skip: openssl == null ? 'openssl not found' : null);

  test('HTTPS with a password-protected .pfx (as the Windows helper makes)', () async {
    run(['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'key.pem', '-out', 'cert.pem',
        '-days', '2', '-subj', '/CN=localhost']);
    run(['pkcs12', '-export', '-out', 'server.pfx', '-inkey', 'key.pem', '-in', 'cert.pem', '-passout', 'pass:s3cret']);
    await checkServer('${dir.path}/server.pfx', password: 's3cret');
  }, skip: openssl == null ? 'openssl not found' : null);

  test('a PEM certificate needs its key', () {
    expect(() => buildSecurityContext(cert: 'x.pem'), throwsArgumentError);
  });
}
