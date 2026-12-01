import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'crypto_box.dart';

/// 1.30.0: time-based one-time codes (RFC 6238 / RFC 4226): HMAC-SHA1,
/// 6 digits, 30-second steps — what Google Authenticator, Microsoft
/// Authenticator, FreeOTP and others use.
class Totp {
  static const digits = 6;
  static const period = 30;

  static const _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  static String base32Encode(List<int> bytes) {
    final out = StringBuffer();
    var buffer = 0, bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | b;
      bits += 8;
      while (bits >= 5) {
        out.write(_alphabet[(buffer >> (bits - 5)) & 31]);
        bits -= 5;
      }
    }
    if (bits > 0) out.write(_alphabet[(buffer << (5 - bits)) & 31]);
    return out.toString();
  }

  static Uint8List base32Decode(String s) {
    final clean = s.toUpperCase().replaceAll(RegExp(r'[\s=-]'), '');
    final out = <int>[];
    var buffer = 0, bits = 0;
    for (final ch in clean.split('')) {
      final v = _alphabet.indexOf(ch);
      if (v < 0) throw const FormatException('Not base32');
      buffer = (buffer << 5) | v;
      bits += 5;
      if (bits >= 8) {
        out.add((buffer >> (bits - 8)) & 0xff);
        bits -= 8;
      }
    }
    return Uint8List.fromList(out);
  }

  /// A new 160-bit secret, base32.
  static String newSecret() => base32Encode(CryptoBox.randomBytes(20));

  static int stepAt(DateTime t) => t.millisecondsSinceEpoch ~/ 1000 ~/ period;

  /// HOTP value for [counter] (RFC 4226 §5.3).
  static String hotp(List<int> key, int counter) {
    final msg = ByteData(8)..setUint64(0, counter);
    final h = Hmac(sha1, key).convert(msg.buffer.asUint8List()).bytes;
    final o = h.last & 0x0f;
    final bin = ((h[o] & 0x7f) << 24) | (h[o + 1] << 16) | (h[o + 2] << 8) | h[o + 3];
    return (bin % 1000000).toString().padLeft(digits, '0');
  }

  static String codeAt(String secret, DateTime t) => hotp(base32Decode(secret), stepAt(t));

  /// The step [code] matches within ±1 step (clock drift), or null.
  /// A step at or before [lastUsedStep] is refused, so one code can't be
  /// used twice (replay).
  static int? match(String secret, String code, {DateTime? now, int? lastUsedStep}) {
    final c = code.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(c)) return null;
    final key = base32Decode(secret);
    final step = stepAt(now ?? DateTime.now());
    for (final s in [step, step - 1, step + 1]) {
      if (lastUsedStep != null && s <= lastUsedStep) continue;
      if (_eq(hotp(key, s), c)) return s;
    }
    return null;
  }

  static bool _eq(String a, String b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return d == 0;
  }

  /// `otpauth://` link for the QR code.
  static String uri(String secret, String account, String issuer) =>
      'otpauth://totp/${Uri.encodeComponent(issuer)}:${Uri.encodeComponent(account)}'
      '?secret=$secret&issuer=${Uri.encodeComponent(issuer)}&algorithm=SHA1&digits=$digits&period=$period';

  /// Ten one-time recovery codes like `4KQ7-M2XD-9PTA`.
  static List<String> recoveryCodes([int n = 10]) => [
        for (var i = 0; i < n; i++)
          () {
            final s = base32Encode(CryptoBox.randomBytes(8)).substring(0, 12);
            return '${s.substring(0, 4)}-${s.substring(4, 8)}-${s.substring(8, 12)}';
          }()
      ];

  /// Recovery codes are stored only as SHA-256 (they are long random
  /// values, so a plain hash is enough; they can't be brute-forced).
  static String hashRecovery(String code) =>
      sha256.convert(utf8.encode(code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), ''))).toString();
}
