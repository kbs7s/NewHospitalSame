import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:pointycastle/export.dart';

/// 1.33.0: automatic HTTPS for the hospital network.
///
/// On first start the server makes its own small certificate authority
/// (the "hospital CA") and a server certificate signed by it for this PC's
/// names and LAN addresses. Each device trusts the CA **once** (the page
/// `/secure` explains how, per device), and from then on the browser shows
/// a normal padlock, also after the server certificate is renewed.
///
/// Safety:
/// - The CA is **name-constrained** (critical extension): the only names it
///   can vouch for are this PC's own (and `localhost`, `*.local`). Even if
///   its key leaked, it could not be used to fake Google, a bank or any
///   public site by name.
/// - Both private keys are sealed with the server keyring on disk.
/// - Server certificates last 397 days (what browsers and iPhones accept)
///   and are renewed 30 days before the end, or at once when the PC gets a
///   new address. The CA lasts 10 years.
class LocalCa {
  final String caPem;
  final String certPem;
  final String keyPem;
  final List<String> names;
  final List<String> ips;
  final DateTime notAfter;
  LocalCa._(this.caPem, this.certPem, this.keyPem, this.names, this.ips, this.notAfter);

  /// SHA-256 of the CA certificate, as "AB:CD:…" (to check on a device).
  String get caFingerprint => fingerprint(caPem);

  static String fingerprint(String pem) =>
      hash.sha256.convert(_pemBody(pem)).bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(':');

  SecurityContext context() => SecurityContext()
    ..useCertificateChainBytes(utf8.encode(certPem + caPem))
    ..usePrivateKeyBytes(utf8.encode(keyPem));

  /// Loads the CA and server certificate from [dir], making or renewing
  /// what is missing. [seal]/[open] protect the private keys on disk.
  static Future<LocalCa> ensure(String dir,
      {required String Function(String) seal,
      required String Function(String) open,
      required List<String> names,
      required List<String> ips,
      String org = 'PatientFlow Hospital'}) async {
    final d = Directory(dir)..createSync(recursive: true);
    File f(String n) => File('${d.path}${Platform.pathSeparator}$n');

    String caPem, caKeyPem;
    if (f('ca.crt').existsSync() && f('ca.key.sealed').existsSync()) {
      caPem = f('ca.crt').readAsStringSync();
      caKeyPem = open(f('ca.key.sealed').readAsStringSync());
    } else {
      final (pem, key) = await Isolate.run(() => _makeCa(org, names.first));
      caPem = pem;
      caKeyPem = key;
      f('ca.key.sealed').writeAsStringSync(seal(caKeyPem), flush: true);
      f('ca.crt').writeAsStringSync(caPem, flush: true);
    }

    final want = {...ips};
    final wantNames = {...names};
    if (f('server.crt').existsSync() && f('server.key.sealed').existsSync() && f('server.json').existsSync()) {
      final meta = jsonDecode(f('server.json').readAsStringSync()) as Map;
      final have = {...(meta['ips'] as List).cast<String>()};
      final haveNames = {...(meta['names'] as List).cast<String>()};
      final end = DateTime.parse(meta['notAfter'] as String);
      final fresh = end.difference(DateTime.now().toUtc()) > const Duration(days: 30);
      if (fresh && have.containsAll(want) && haveNames.containsAll(wantNames) && meta['ca'] == fingerprint(caPem)) {
        return LocalCa._(caPem, f('server.crt').readAsStringSync(), open(f('server.key.sealed').readAsStringSync()),
            haveNames.toList(), have.toList(), end);
      }
    }
    final allIps = {...want, '127.0.0.1'}.toList();
    final allNames = {...wantNames, 'localhost'}.toList();
    final (certPem, keyPem, end) = await Isolate.run(() => issueServer(caPem, caKeyPem, allNames, allIps));
    f('server.key.sealed').writeAsStringSync(seal(keyPem), flush: true);
    f('server.crt').writeAsStringSync(certPem, flush: true);
    f('server.json').writeAsStringSync(jsonEncode({
      'ips': allIps, 'names': allNames, 'notAfter': end.toIso8601String(), 'ca': fingerprint(caPem),
    }));
    return LocalCa._(caPem, certPem, keyPem, allNames, allIps, end);
  }

  // ---- certificates --------------------------------------------------

  static (String, String) _makeCa(String org, String host) {
    final (pub, priv) = _rsa();
    final now = DateTime.now().toUtc();
    final name = _name('$org Local CA ($host)', org);
    final dnsOk = {host.toLowerCase(), 'localhost', 'local'};
    final tbs = _tbs(
      serial: _serial(),
      issuer: name,
      subject: name,
      from: now.subtract(const Duration(days: 1)),
      to: now.add(const Duration(days: 3650)),
      pub: pub,
      extensions: [
        _ext(_oidBasicConstraints, _seq([_bool(true), _int(BigInt.zero)]), critical: true),
        _ext(_oidKeyUsage, _bitString([0x06], unused: 1), critical: true), // keyCertSign, cRLSign
        _ext(_oidSubjectKeyId, _octet(_keyId(pub))),
        // Only this PC's own names: never a public site's name. (IP-range
        // constraints are left out: BoringSSL, used by Android and Dart,
        // refuses them; public sites are reached by name anyway.)
        _ext(_oidNameConstraints, _seq([
          _ctx(0, [for (final n in dnsOk) _seq([_tagged(0x82, ascii.encode(n))])]),
        ]), critical: true),
      ],
    );
    return (_pem('CERTIFICATE', _signed(tbs, priv)), _pem('RSA PRIVATE KEY', _rsaPrivateDer(priv)));
  }

  /// A server certificate for [names] and [ips], signed by the CA.
  static (String, String, DateTime) issueServer(String caPem, String caKeyPem, List<String> names, List<String> ips) {
    final (caKey, caE) = _parseRsaPrivate(caKeyPem);
    final caDer = _pemBody(caPem);
    final caSubject = _subjectOf(caDer);
    final caPub = RSAPublicKey(caKey.modulus!, caE);
    final (pub, priv) = _rsa();
    final now = DateTime.now().toUtc();
    final end = now.add(const Duration(days: 397));
    final tbs = _tbs(
      serial: _serial(),
      issuer: caSubject,
      subject: _name('PatientFlow Server (${names.first})', 'PatientFlow Hospital'),
      from: now.subtract(const Duration(hours: 1)),
      to: end,
      pub: pub,
      extensions: [
        _ext(_oidBasicConstraints, _seq([]), critical: true),
        _ext(_oidKeyUsage, _bitString([0xA0], unused: 5), critical: true), // digitalSignature, keyEncipherment
        _ext(_oidExtKeyUsage, _seq([_oid(_oidServerAuth)])),
        _ext(_oidSubjectKeyId, _octet(_keyId(pub))),
        _ext(_oidAuthorityKeyId, _seq([_tagged(0x80, _keyId(caPub))])),
        _ext(_oidSubjectAltName, _seq([
          for (final n in names) _tagged(0x82, ascii.encode(n)),
          for (final ip in ips) _tagged(0x87, InternetAddress(ip).rawAddress),
        ])),
      ],
    );
    return (_pem('CERTIFICATE', _signed(tbs, caKey)), _pem('RSA PRIVATE KEY', _rsaPrivateDer(priv)), end);
  }

  // ---- RSA -----------------------------------------------------------

  static (RSAPublicKey, RSAPrivateKey) _rsa() {
    final r = Random.secure();
    final rnd = FortunaRandom()..seed(KeyParameter(Uint8List.fromList(List.generate(32, (_) => r.nextInt(256)))));
    final gen = RSAKeyGenerator()..init(ParametersWithRandom(RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64), rnd));
    final p = gen.generateKeyPair();
    return (p.publicKey, p.privateKey);
  }

  static List<int> _signed(List<int> tbs, RSAPrivateKey key) {
    final signer = RSASigner(SHA256Digest(), '0609608648016503040201')..init(true, PrivateKeyParameter<RSAPrivateKey>(key));
    final sig = signer.generateSignature(Uint8List.fromList(tbs)).bytes;
    return _seq([tbs, _sigAlg(), _bitString(sig)]);
  }

  static List<int> _rsaPrivateDer(RSAPrivateKey k) => _seq([
        _int(BigInt.zero), _int(k.modulus!), _int(k.publicExponent ?? BigInt.from(65537)), _int(k.privateExponent!), _int(k.p!), _int(k.q!),
        _int(k.privateExponent! % (k.p! - BigInt.one)), _int(k.privateExponent! % (k.q! - BigInt.one)), _int(k.q!.modInverse(k.p!)),
      ]);

  static (RSAPrivateKey, BigInt) _parseRsaPrivate(String pem) {
    final els = _readSeq(_pemBody(pem));
    BigInt n(int i) => _readInt(els[i]);
    return (RSAPrivateKey(n(1), n(3), n(4), n(5)), n(2));
  }

  static List<int> _keyId(RSAPublicKey pub) =>
      hash.sha1.convert(_seq([_int(pub.modulus!), _int(pub.publicExponent!)])).bytes;

  static BigInt _serial() {
    final r = Random.secure();
    var v = BigInt.zero;
    for (var i = 0; i < 16; i++) {
      v = (v << 8) | BigInt.from(r.nextInt(256));
    }
    return v & ((BigInt.one << 127) - BigInt.one); // positive
  }

  // ---- DER (just what certificates need) -------------------------------

  static const _oidBasicConstraints = '2.5.29.19';
  static const _oidKeyUsage = '2.5.29.15';
  static const _oidExtKeyUsage = '2.5.29.37';
  static const _oidServerAuth = '1.3.6.1.5.5.7.3.1';
  static const _oidSubjectAltName = '2.5.29.17';
  static const _oidSubjectKeyId = '2.5.29.14';
  static const _oidAuthorityKeyId = '2.5.29.35';
  static const _oidNameConstraints = '2.5.29.30';

  static List<int> _tbs({
    required BigInt serial,
    required List<int> issuer,
    required List<int> subject,
    required DateTime from,
    required DateTime to,
    required RSAPublicKey pub,
    required List<List<int>> extensions,
  }) =>
      _seq([
        _ctx(0, [_int(BigInt.two)]), // v3
        _int(serial),
        _sigAlg(),
        issuer,
        _seq([_time(from), _time(to)]),
        subject,
        _seq([
          _seq([_oid('1.2.840.113549.1.1.1'), _null()]),
          _bitString(_seq([_int(pub.modulus!), _int(pub.publicExponent!)])),
        ]),
        _ctx(3, [_seq(extensions)]),
      ]);

  static List<int> _sigAlg() => _seq([_oid('1.2.840.113549.1.1.11'), _null()]);

  static List<int> _name(String cn, String org) => _seq([
        _set([_seq([_oid('2.5.4.10'), _tagged(0x0C, utf8.encode(org))])]),
        _set([_seq([_oid('2.5.4.3'), _tagged(0x0C, utf8.encode(cn))])]),
      ]);

  static List<int> _ext(String oid, List<int> value, {bool critical = false}) =>
      _seq([_oid(oid), if (critical) _bool(true), _octet(value)]);

  static List<int> _len(int n) {
    if (n < 0x80) return [n];
    final b = <int>[];
    while (n > 0) {
      b.insert(0, n & 0xff);
      n >>= 8;
    }
    return [0x80 | b.length, ...b];
  }

  static List<int> _tagged(int tag, List<int> body) => [tag, ..._len(body.length), ...body];
  static List<int> _seq(List<List<int>> items) => _tagged(0x30, [for (final i in items) ...i]);
  static List<int> _set(List<List<int>> items) => _tagged(0x31, [for (final i in items) ...i]);
  static List<int> _ctx(int n, List<List<int>> items) => _tagged(0xA0 | n, [for (final i in items) ...i]);
  static List<int> _octet(List<int> b) => _tagged(0x04, b);
  static List<int> _null() => [0x05, 0x00];
  static List<int> _bool(bool v) => [0x01, 0x01, v ? 0xff : 0x00];
  static List<int> _bitString(List<int> b, {int unused = 0}) => _tagged(0x03, [unused, ...b]);

  static List<int> _int(BigInt v) {
    var hex = v.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    final b = [for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
    if (b.isEmpty) b.add(0);
    if (b.first & 0x80 != 0) b.insert(0, 0);
    return _tagged(0x02, b);
  }

  static List<int> _oid(String dotted) {
    final p = dotted.split('.').map(int.parse).toList();
    final out = <int>[p[0] * 40 + p[1]];
    for (final v in p.skip(2)) {
      final chunk = <int>[v & 0x7f];
      var x = v >> 7;
      while (x > 0) {
        chunk.insert(0, 0x80 | (x & 0x7f));
        x >>= 7;
      }
      out.addAll(chunk);
    }
    return _tagged(0x06, out);
  }

  static List<int> _time(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    final u = t.toUtc();
    if (u.year >= 2050) {
      return _tagged(0x18, ascii.encode('${u.year}${two(u.month)}${two(u.day)}${two(u.hour)}${two(u.minute)}${two(u.second)}Z'));
    }
    return _tagged(0x17, ascii.encode('${two(u.year % 100)}${two(u.month)}${two(u.day)}${two(u.hour)}${two(u.minute)}${two(u.second)}Z'));
  }

  // Reading (only for our own files).
  static (int, int, int) _header(List<int> b, int at) {
    final tag = b[at];
    var len = b[at + 1];
    var off = at + 2;
    if (len & 0x80 != 0) {
      final n = len & 0x7f;
      len = 0;
      for (var i = 0; i < n; i++) {
        len = (len << 8) | b[off + i];
      }
      off += n;
    }
    return (tag, off, len);
  }

  static List<List<int>> _readSeq(List<int> b) {
    final (_, off, len) = _header(b, 0);
    final out = <List<int>>[];
    var i = off;
    while (i < off + len) {
      final (_, o, l) = _header(b, i);
      out.add(b.sublist(i, o + l));
      i = o + l;
    }
    return out;
  }

  static BigInt _readInt(List<int> tlv) {
    final (_, off, len) = _header(tlv, 0);
    var v = BigInt.zero;
    for (final x in tlv.sublist(off, off + len)) {
      v = (v << 8) | BigInt.from(x);
    }
    return v;
  }

  /// The subject Name of a certificate (to use as the issuer of the next).
  static List<int> _subjectOf(List<int> certDer) {
    final tbs = _readSeq(certDer).first;
    final f = _readSeq(tbs);
    // [0] version, serial, sigAlg, issuer, validity, subject
    return f[5];
  }

  static List<int> _pemBody(String pem) =>
      base64.decode(pem.split('\n').where((l) => !l.startsWith('-----') && l.trim().isNotEmpty).join());

  static String _pem(String label, List<int> der) {
    final b = base64.encode(der);
    final lines = [for (var i = 0; i < b.length; i += 64) b.substring(i, min(i + 64, b.length))];
    return '-----BEGIN $label-----\n${lines.join('\n')}\n-----END $label-----\n';
  }
}

/// What the running server tells pages about HTTPS (set by bin/server.dart).
class TlsInfo {
  final int httpsPort;
  final String caPem;
  final String caFingerprint;
  final DateTime notAfter;
  TlsInfo(this.httpsPort, this.caPem, this.caFingerprint, this.notAfter);
}

TlsInfo? tlsInfo;
