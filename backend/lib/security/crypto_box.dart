import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart' hide Digest;

/// 1.30.0: authenticated encryption for backups and stored secrets.
///
/// **Construction:** AES-256-CTR + HMAC-SHA256, encrypt-then-MAC, with
/// separate keys derived from one 256-bit master key per keyring entry
/// (`enc = HMAC(master, "pf-enc-v1")`, `mac = HMAC(master, "pf-mac-v1")`).
/// It gives the same guarantees as AES-256-GCM (confidentiality and
/// detection of any change), and it is used instead of GCM because the
/// pure-Dart GCM was 14× slower: about 85 s for a 71 MB database
/// against 6 s. A random 128-bit IV is used per file or secret.
///
/// **Backup file layout:** `PFENC1` (6 bytes), key id length (1 byte),
/// key id (UTF-8), IV (16 bytes), ciphertext, tag (32 bytes). The tag is
/// HMAC over everything before it, so the header (incl. the key id)
/// is protected too.
///
/// **Keys** live in `<data folder>/keys/keyring.json`, never in the
/// backup folder, so a copied USB drive or share is unreadable without
/// the server PC. Old keys stay in the keyring after a rotation so
/// older backups can still be restored.
class CryptoBox {
  static const magic = 'PFENC1';
  static const _tagLen = 32;
  static const _ivLen = 16;
  static const _chunk = 1 << 20;

  static Uint8List randomBytes(int n) {
    final r = Random.secure();
    return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
  }

  static Uint8List _derive(List<int> master, String label) =>
      Uint8List.fromList(Hmac(sha256, master).convert(utf8.encode(label)).bytes);

  static CTRStreamCipher _ctr(List<int> master, Uint8List iv, bool forEncryption) =>
      CTRStreamCipher(AESEngine())
        ..init(forEncryption, ParametersWithIV(KeyParameter(_derive(master, 'pf-enc-v1')), iv));

  static Uint8List _header(String keyId, Uint8List iv) {
    final id = utf8.encode(keyId);
    if (id.length > 255) throw ArgumentError('key id too long');
    return Uint8List.fromList([...ascii.encode(magic), id.length, ...id, ...iv]);
  }

  /// Encrypts a small value (a TOTP secret) to base64 text.
  static String sealText(String plain, String keyId, List<int> master) {
    final iv = randomBytes(_ivLen);
    final head = _header(keyId, iv);
    final ct = _ctr(master, iv, true).process(Uint8List.fromList(utf8.encode(plain)));
    final tag = Hmac(sha256, _derive(master, 'pf-mac-v1')).convert([...head, ...ct]).bytes;
    return base64.encode([...head, ...ct, ...tag]);
  }

  /// Opens [sealed] made by [sealText]; [keyFor] finds the key by id.
  /// Throws [CryptoException] if the key is unknown or anything changed.
  static String openText(String sealed, List<int>? Function(String keyId) keyFor) {
    final all = base64.decode(sealed);
    final (keyId, iv, start) = _readHeader(all);
    final master = keyFor(keyId) ?? (throw CryptoException('key_missing', 'Key $keyId is not in the keyring'));
    if (all.length < start + _tagLen) throw CryptoException('corrupt', 'Too short');
    final body = all.sublist(0, all.length - _tagLen);
    final tag = all.sublist(all.length - _tagLen);
    final want = Hmac(sha256, _derive(master, 'pf-mac-v1')).convert(body).bytes;
    if (!_equal(tag, want)) throw CryptoException('tampered', 'The value was changed or the key is wrong');
    return utf8.decode(_ctr(master, iv, false).process(Uint8List.fromList(all.sublist(start, all.length - _tagLen))));
  }

  static (String, Uint8List, int) _readHeader(List<int> b) {
    if (b.length < 7 || ascii.decode(b.sublist(0, 6), allowInvalid: true) != magic) {
      throw CryptoException('not_encrypted', 'Not an encrypted PatientFlow file');
    }
    final n = b[6];
    if (b.length < 7 + n + _ivLen) throw CryptoException('corrupt', 'Header cut short');
    final keyId = utf8.decode(b.sublist(7, 7 + n));
    final iv = Uint8List.fromList(b.sublist(7 + n, 7 + n + _ivLen));
    return (keyId, iv, 7 + n + _ivLen);
  }

  /// Whether [path] starts with the encrypted-file header.
  static bool isEncryptedFile(String path) {
    final f = File(path).openSync();
    try {
      final head = f.readSync(6);
      return head.length == 6 && ascii.decode(head, allowInvalid: true) == magic;
    } finally {
      f.closeSync();
    }
  }

  /// The key id an encrypted file was made with.
  static String keyIdOf(String path) {
    final f = File(path).openSync();
    try {
      return _readHeader(f.readSync(7 + 255 + _ivLen)).$1;
    } finally {
      f.closeSync();
    }
  }

  /// Encrypts [src] to [dst] in 1 MB pieces (no whole file in memory),
  /// on a background isolate so other devices are answered meanwhile.
  static Future<void> encryptFile(String src, String dst, String keyId, List<int> master) =>
      Isolate.run(() => _encryptFileSync(src, dst, keyId, master));

  /// Checks the tag of [src] first, then decrypts to [dst]. Nothing is
  /// written if the file was changed or the key is wrong.
  static Future<void> decryptFile(String src, String dst, List<int> master) =>
      Isolate.run(() => _decryptFileSync(src, dst, master));

  /// Only checks the tag (a verify pass, no output file).
  static Future<bool> verifyFile(String src, List<int> master) => Isolate.run(() {
        try {
          _checkTag(src, master);
          return true;
        } on CryptoException {
          return false;
        }
      });

  static void _encryptFileSync(String src, String dst, String keyId, List<int> master) {
    final iv = randomBytes(_ivLen);
    final head = _header(keyId, iv);
    final ctr = _ctr(master, iv, true);
    final mac = _MacSink(Hmac(sha256, _derive(master, 'pf-mac-v1')));
    final input = File(src).openSync();
    final output = File(dst).openSync(mode: FileMode.writeOnly);
    try {
      output.writeFromSync(head);
      mac.add(head);
      final buf = Uint8List(_chunk);
      final out = Uint8List(_chunk);
      for (;;) {
        final n = input.readIntoSync(buf);
        if (n == 0) break;
        ctr.processBytes(buf, 0, n, out, 0);
        final piece = Uint8List.sublistView(out, 0, n);
        output.writeFromSync(piece);
        mac.add(piece);
      }
      output.writeFromSync(mac.close());
      output.flushSync();
    } finally {
      input.closeSync();
      output.closeSync();
    }
  }

  static (String, Uint8List, int, int) _checkTag(String src, List<int> master) {
    final f = File(src).openSync();
    try {
      final len = f.lengthSync();
      final (keyId, iv, start) = _readHeader(f.readSync(min(len, 7 + 255 + _ivLen)));
      if (len < start + _tagLen) throw CryptoException('corrupt', 'File cut short');
      final end = len - _tagLen;
      final mac = _MacSink(Hmac(sha256, _derive(master, 'pf-mac-v1')));
      f.setPositionSync(0);
      final buf = Uint8List(_chunk);
      var left = end;
      while (left > 0) {
        final n = f.readIntoSync(buf, 0, min(_chunk, left));
        if (n == 0) throw CryptoException('corrupt', 'File cut short');
        mac.add(Uint8List.sublistView(buf, 0, n));
        left -= n;
      }
      final tag = f.readSync(_tagLen);
      if (!_equal(tag, mac.close())) {
        throw CryptoException('tampered', 'The backup was changed, is damaged, or the key is wrong');
      }
      return (keyId, iv, start, end);
    } finally {
      f.closeSync();
    }
  }

  static void _decryptFileSync(String src, String dst, List<int> master) {
    final (_, iv, start, end) = _checkTag(src, master);
    final ctr = _ctr(master, iv, false);
    final input = File(src).openSync();
    final output = File(dst).openSync(mode: FileMode.writeOnly);
    try {
      input.setPositionSync(start);
      final buf = Uint8List(_chunk);
      final out = Uint8List(_chunk);
      var left = end - start;
      while (left > 0) {
        final n = input.readIntoSync(buf, 0, min(_chunk, left));
        ctr.processBytes(buf, 0, n, out, 0);
        output.writeFromSync(Uint8List.sublistView(out, 0, n));
        left -= n;
      }
      output.flushSync();
    } finally {
      input.closeSync();
      output.closeSync();
    }
  }

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a[i] ^ b[i];
    }
    return d == 0;
  }

  /// SHA-256 of a file, hex, read in pieces.
  ///
  /// 1.35.1: on a background isolate. Read piece by piece on the main
  /// isolate, each piece waited behind the devices' requests, and under
  /// heavy use a backup's two checksums took up to a minute.
  static Future<String> sha256File(String path) => Isolate.run(() => _sha256FileSync(path));

  static String _sha256FileSync(String path) {
    final out = _DigestHolder();
    final sink = sha256.startChunkedConversion(out);
    final f = File(path).openSync();
    try {
      final buf = Uint8List(1 << 20);
      while (true) {
        final n = f.readIntoSync(buf);
        if (n <= 0) break;
        sink.add(Uint8List.sublistView(buf, 0, n));
      }
    } finally {
      f.closeSync();
    }
    sink.close();
    return out.value!.toString();
  }
}

class _MacSink {
  final _out = _DigestHolder();
  late final ByteConversionSink _in;
  _MacSink(Hmac h) {
    _in = h.startChunkedConversion(_out);
  }
  void add(List<int> b) => _in.add(b);
  List<int> close() {
    _in.close();
    return _out.value!.bytes;
  }
}

class _DigestHolder implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest d) => value = d;
  @override
  void close() {}
}

class CryptoException implements Exception {
  final String code;
  final String message;
  CryptoException(this.code, this.message);
  @override
  String toString() => message;
}

/// The versioned keys: `{"current": "k2", "keys": {"k1": {...}, "k2": {...}}}`.
/// Each key: `{"key": base64 (32 bytes), "createdAt": ISO, "exportedAt": ISO?}`.
class Keyring {
  final String path;
  final Map<String, dynamic> _data;
  Keyring._(this.path, this._data);

  /// Opens (or creates, with a first key) the keyring at [path].
  static Keyring open(String path) {
    final f = File(path);
    if (f.existsSync()) {
      return Keyring._(path, jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
    }
    final k = Keyring._(path, {'current': null, 'keys': <String, dynamic>{}});
    k.rotate();
    return k;
  }

  String get currentId => _data['current'] as String;
  Map<String, dynamic> get _keys => _data['keys'] as Map<String, dynamic>;
  List<int> get current => keyFor(currentId)!;
  List<int>? keyFor(String id) {
    final k = _keys[id];
    return k == null ? null : base64.decode(k['key'] as String);
  }

  List<Map<String, dynamic>> describe() => [
        for (final e in _keys.entries)
          {'id': e.key, 'createdAt': e.value['createdAt'], 'exportedAt': e.value['exportedAt'], 'current': e.key == currentId}
      ];

  /// Whether the current key has been exported (written down / saved
  /// somewhere else). Without a copy, losing the server PC loses the
  /// backups too.
  bool get currentExported => _keys[currentId]?['exportedAt'] != null;

  /// A new current key; old keys are kept for older backups.
  String rotate() {
    // k<n>-<random>: unique across servers, so keys imported from
    // another PC never clash with this one's.
    final rnd = CryptoBox.randomBytes(3).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final id = 'k${_keys.length + 1}-$rnd';
    _keys[id] = {'key': base64.encode(CryptoBox.randomBytes(32)), 'createdAt': DateTime.now().toUtc().toIso8601String()};
    _data['current'] = id;
    _save();
    return id;
  }

  /// The whole keyring as text for the Admin to keep in a safe place;
  /// marks every key as exported.
  String export() {
    final now = DateTime.now().toUtc().toIso8601String();
    for (final k in _keys.values) {
      (k as Map)['exportedAt'] ??= now;
    }
    _save();
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'patientflow-keyring-1',
      'current': currentId,
      'keys': {for (final e in _keys.entries) e.key: {'key': e.value['key'], 'createdAt': e.value['createdAt']}},
    });
  }

  /// Adds keys from an exported keyring (disaster recovery on a new PC).
  /// Returns the ids added. The current key does not change.
  List<String> import(String text) {
    final m = jsonDecode(text) as Map;
    if (m['format'] != 'patientflow-keyring-1') throw const FormatException('Not a PatientFlow keyring');
    final added = <String>[];
    for (final e in (m['keys'] as Map).entries) {
      final raw = base64.decode((e.value as Map)['key'] as String);
      if (raw.length != 32) throw const FormatException('A key is not 256 bits');
      final mine = _keys[e.key];
      if (mine != null) {
        if (mine['key'] != base64.encode(raw)) throw FormatException('Key ${e.key} differs from the one on this server');
        continue;
      }
      _keys[e.key as String] = {'key': base64.encode(raw), 'createdAt': (e.value as Map)['createdAt'], 'exportedAt': DateTime.now().toUtc().toIso8601String()};
      added.add(e.key as String);
    }
    _save();
    return added;
  }

  void _save() {
    final f = File(path);
    f.parent.createSync(recursive: true);
    final tmp = File('$path.tmp');
    tmp.writeAsStringSync(jsonEncode(_data), flush: true);
    tmp.renameSync(path);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', path]);
      } catch (_) {/* best effort */}
    }
  }
}
