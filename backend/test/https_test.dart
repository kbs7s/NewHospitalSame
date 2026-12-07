import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:hospital_backend/utils/local_ca.dart';

/// 1.33.0: the hospital CA and automatic server certificates.
void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('pf_tls_'));
  tearDown(() => dir.delete(recursive: true));

  String seal(String s) => 'sealed:${base64.encode(utf8.encode(s))}';
  String open(String s) => utf8.decode(base64.decode(s.substring(7)));

  Future<(int, String)> fetch(int port, String caPem, {String host = '127.0.0.1'}) async {
    final ctx = SecurityContext(withTrustedRoots: false)..setTrustedCertificatesBytes(utf8.encode(caPem));
    final client = HttpClient(context: ctx);
    try {
      final req = await client.getUrl(Uri.parse('https://$host:$port/'));
      final res = await req.close();
      return (res.statusCode, await utf8.decodeStream(res));
    } finally {
      client.close(force: true);
    }
  }

  test('a device that trusts the hospital CA connects with no warning; keys are sealed on disk', () async {
    final ca = await LocalCa.ensure(dir.path, seal: seal, open: open, names: ['hospital-pc'], ips: ['127.0.0.1']);
    expect(File('${dir.path}/ca.key.sealed').readAsStringSync(), startsWith('sealed:'));
    expect(File('${dir.path}/server.key.sealed').readAsStringSync().contains('PRIVATE KEY'), isFalse);
    expect(ca.notAfter.difference(DateTime.now().toUtc()).inDays, inInclusiveRange(395, 397));
    final server = await HttpServer.bindSecure('127.0.0.1', 0, ca.context());
    server.listen((r) => r.response
      ..write('ok')
      ..close());
    try {
      expect(await fetch(server.port, ca.caPem), (200, 'ok'));
      // A device without the CA is refused (no silent trust).
      final other = await LocalCa.ensure('${dir.path}/other', seal: seal, open: open, names: ['x'], ips: ['127.0.0.1']);
      await expectLater(fetch(server.port, other.caPem), throwsA(isA<HandshakeException>()));
    } finally {
      await server.close(force: true);
    }
  });

  test('the same CA is kept; the server certificate is renewed when the address changes', () async {
    final a = await LocalCa.ensure(dir.path, seal: seal, open: open, names: ['hospital-pc'], ips: ['192.168.1.10']);
    final b = await LocalCa.ensure(dir.path, seal: seal, open: open, names: ['hospital-pc'], ips: ['192.168.1.10']);
    expect(b.certPem, a.certPem, reason: 'nothing changed: same certificate');
    final c = await LocalCa.ensure(dir.path, seal: seal, open: open, names: ['hospital-pc'], ips: ['192.168.1.10', '10.0.0.5']);
    expect(c.caPem, a.caPem, reason: 'devices keep trusting the same CA');
    expect(c.certPem, isNot(a.certPem));
    expect(c.ips, containsAll(['192.168.1.10', '10.0.0.5', '127.0.0.1']));
  });

  test('the CA cannot vouch for public sites (name constraints)', () async {
    final ca = await LocalCa.ensure(dir.path, seal: seal, open: open, names: ['hospital-pc'], ips: ['127.0.0.1']);
    final caKey = open(File('${dir.path}/ca.key.sealed').readAsStringSync());
    // Someone with the CA key makes a certificate for a public name.
    final (evilCert, evilKey, _) = LocalCa.issueServer(ca.caPem, caKey, ['www.google.com'], ['127.0.0.1']);
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(evilCert + ca.caPem))
      ..usePrivateKeyBytes(utf8.encode(evilKey));
    final server = await HttpServer.bindSecure('127.0.0.1', 0, ctx);
    server.listen((r) => r.response.close());
    try {
      await expectLater(fetch(server.port, ca.caPem), throwsA(isA<HandshakeException>()));
    } finally {
      await server.close(force: true);
    }
  });
}
