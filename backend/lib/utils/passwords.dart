import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// Password hashing.
///
/// New format (stored in users.password_hash):
///   `pbkdf2_sha256$<iterations>$<salt base64>$<hash base64>`
/// — PBKDF2-HMAC-SHA256 with a random 16-byte salt per user. The
/// algorithm and iteration count are stored with the hash, so the
/// iteration count can be raised later without breaking old hashes.
///
/// Legacy format: 64 hex chars = `sha256('shifaa_salt_v1:<password>')`.
/// Older versions of this server and the Access migration script
/// (migration/migrate_from_access.py) produce it. It is still accepted,
/// and is replaced with the new format the next time that user signs
/// in successfully (see [needsRehash]).
class Passwords {
  static const algorithm = 'pbkdf2_sha256';

  /// Iterations used for newly created hashes (~0.3 s per sign-in on a
  /// typical PC; the server is single-threaded, so much higher would
  /// stall other devices during a burst of sign-ins). Tests lower this
  /// to stay fast; existing hashes always use their own stored count.
  static int iterations = 100000;

  static const _saltBytes = 16;
  static const _keyBytes = 32;
  static const _legacySalt = 'shifaa_salt_v1';
  static final _random = Random.secure();

  static String hash(String plain) => _hash(plain, iterations);

  static String _hash(String plain, int iterations) {
    final salt = Uint8List.fromList(List.generate(_saltBytes, (_) => _random.nextInt(256)));
    final key = pbkdf2(utf8.encode(plain), salt, iterations, _keyBytes);
    return '$algorithm\$$iterations\$${base64.encode(salt)}\$${base64.encode(key)}';
  }

  /// [hash] on a background isolate: PBKDF2 takes a noticeable moment,
  /// and the server answers every device from one thread, so doing it
  /// here keeps other requests flowing while a password is hashed.
  static Future<String> hashAsync(String plain) {
    final n = iterations; // the isolate has its own copy of statics
    return Isolate.run(() => _hash(plain, n));
  }

  /// [verify] on a background isolate (see [hashAsync]).
  static Future<bool> verifyAsync(String plain, String stored) => Isolate.run(() => verify(plain, stored));

  /// The old fixed-salt SHA-256 scheme. Only kept to verify existing
  /// hashes — never use it to store a new password.
  static String legacyHash(String plain) =>
      sha256.convert(utf8.encode('$_legacySalt:$plain')).toString();

  static bool verify(String plain, String stored) {
    final parts = stored.split(r'$');
    if (parts.length == 4 && parts[0] == algorithm) {
      final iter = int.tryParse(parts[1]);
      if (iter == null || iter < 1) return false;
      try {
        final salt = base64.decode(parts[2]);
        final expected = base64.decode(parts[3]);
        final actual = pbkdf2(utf8.encode(plain), salt, iter, expected.length);
        return _constantTimeEquals(actual, expected);
      } on FormatException {
        return false;
      }
    }
    if (_isLegacy(stored)) {
      return _constantTimeEquals(
          utf8.encode(legacyHash(plain)), utf8.encode(stored.toLowerCase()));
    }
    return false;
  }

  /// True if [stored] should be replaced with a fresh [hash] after a
  /// successful sign-in (legacy format, or fewer iterations than now).
  static bool needsRehash(String stored) {
    final parts = stored.split(r'$');
    if (parts.length != 4 || parts[0] != algorithm) return true;
    final iter = int.tryParse(parts[1]) ?? 0;
    return iter < iterations;
  }

  static bool _isLegacy(String s) => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(s);

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// PBKDF2 (RFC 8018) with HMAC-SHA256. Public for the test vectors.
  static Uint8List pbkdf2(List<int> password, List<int> salt, int iterations, int length) {
    final hmac = Hmac(sha256, password);
    final out = Uint8List(length);
    var offset = 0;
    for (var block = 1; offset < length; block++) {
      final first = Uint8List(salt.length + 4)
        ..setAll(0, salt)
        ..buffer.asByteData().setUint32(salt.length, block);
      var u = hmac.convert(first).bytes;
      final t = Uint8List.fromList(u);
      for (var i = 1; i < iterations; i++) {
        u = hmac.convert(u).bytes;
        for (var j = 0; j < t.length; j++) {
          t[j] ^= u[j];
        }
      }
      final n = min(t.length, length - offset);
      out.setRange(offset, offset + n, t);
      offset += n;
    }
    return out;
  }
}
