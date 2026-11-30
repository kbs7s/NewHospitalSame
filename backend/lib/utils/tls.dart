import 'dart:io';
import 'package:crypto/crypto.dart';

/// Optional HTTPS for the server.
///
/// Accepts either
///   --cert server.pfx --cert-password secret      (Windows-friendly; see
///                                                 tools/make-selfsigned-cert.ps1)
/// or
///   --cert fullchain.pem --key privkey.pem [--cert-password …]
///
/// Self-signed certificates are fine on a hospital LAN: the app shows
/// the certificate's fingerprint once and remembers it ("pinning"), so
/// it trusts exactly this server and nothing else.
SecurityContext buildSecurityContext({required String cert, String? key, String? password}) {
  final ctx = SecurityContext();
  final pkcs12 = cert.toLowerCase().endsWith('.pfx') || cert.toLowerCase().endsWith('.p12');
  if (pkcs12) {
    ctx.useCertificateChain(cert, password: password);
    ctx.usePrivateKey(cert, password: password);
  } else {
    if (key == null) throw ArgumentError('--key is required with a PEM certificate');
    ctx.useCertificateChain(cert);
    ctx.usePrivateKey(key, password: password);
  }
  return ctx;
}

/// "AB:CD:…" SHA-256 of the certificate's DER bytes — what the app
/// shows and pins.
String fingerprintOf(X509Certificate cert) => sha256
    .convert(cert.der)
    .bytes
    .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
    .join(':');

/// Connects to our own HTTPS port and reads the certificate the server
/// actually presents, so the fingerprint printed at startup is exactly
/// what devices will see (works for PEM and PFX alike).
Future<String?> ownFingerprint(int port) async {
  X509Certificate? seen;
  try {
    final s = await SecureSocket.connect(InternetAddress.loopbackIPv4, port, onBadCertificate: (c) {
      seen = c;
      return true;
    }, timeout: const Duration(seconds: 5));
    seen ??= s.peerCertificate;
    await s.close();
  } catch (_) {
    return null;
  }
  return seen == null ? null : fingerprintOf(seen!);
}
