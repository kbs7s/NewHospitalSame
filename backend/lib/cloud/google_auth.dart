import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';
import 'package:pointycastle/asn1.dart';

/// 1.31.0: signing in to Google (Firebase) as a service account, with no
/// Google library: a JWT signed with the account's RSA key (RS256) is
/// swapped for a one-hour access token (RFC 7523 / Google OAuth 2.0).
///
/// The service-account file is a secret. It lives only on the server PC,
/// sealed with the server keyring (see CloudService), never in the
/// database, the backups or the browser.
class ServiceAccount {
  final String clientEmail;
  final String projectId;
  final String tokenUri;
  final String privateKeyId;
  final RSAPrivateKey _key;

  ServiceAccount._(this.clientEmail, this.projectId, this.tokenUri, this.privateKeyId, this._key);

  /// Reads a Google service-account JSON key file's text.
  /// Throws [FormatException] if it isn't one.
  static ServiceAccount parse(String text) {
    final Object? v;
    try {
      v = jsonDecode(text);
    } catch (_) {
      throw const FormatException('Not a JSON file');
    }
    if (v is! Map || v['type'] != 'service_account') {
      throw const FormatException('Not a Google service-account key (type must be "service_account")');
    }
    final email = v['client_email'], project = v['project_id'], pem = v['private_key'];
    if (email is! String || project is! String || pem is! String) {
      throw const FormatException('The key file is missing client_email, project_id or private_key');
    }
    final tokenUri = (v['token_uri'] as String?) ?? 'https://oauth2.googleapis.com/token';
    final u = Uri.tryParse(tokenUri);
    if (u == null || !(u.scheme == 'https' || u.host == 'localhost' || u.host == '127.0.0.1')) {
      throw const FormatException('token_uri must be https');
    }
    return ServiceAccount._(email, project, tokenUri, (v['private_key_id'] as String?) ?? '', _parsePkcs8(pem));
  }

  /// The PKCS#8 "BEGIN PRIVATE KEY" block Google puts in the file.
  static RSAPrivateKey _parsePkcs8(String pem) {
    final b64 = pem
        .replaceAll('-----BEGIN PRIVATE KEY-----', '')
        .replaceAll('-----END PRIVATE KEY-----', '')
        .replaceAll(RegExp(r'\s'), '');
    try {
      final outer = ASN1Parser(base64.decode(b64)).nextObject() as ASN1Sequence;
      final inner = ASN1Parser((outer.elements![2] as ASN1OctetString).valueBytes!).nextObject() as ASN1Sequence;
      BigInt n(int i) => (inner.elements![i] as ASN1Integer).integer!;
      return RSAPrivateKey(n(1), n(3), n(4), n(5));
    } catch (e) {
      throw FormatException('The private key could not be read: $e');
    }
  }

  static String _b64url(List<int> b) => base64Url.encode(b).replaceAll('=', '');

  /// The signed assertion for [scopes] (valid one hour).
  String assertion(List<String> scopes, {DateTime? now}) {
    final t = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000;
    final header = _b64url(utf8.encode(jsonEncode({'alg': 'RS256', 'typ': 'JWT', if (privateKeyId.isNotEmpty) 'kid': privateKeyId})));
    final claims = _b64url(utf8.encode(jsonEncode({
      'iss': clientEmail,
      'scope': scopes.join(' '),
      'aud': tokenUri,
      'iat': t,
      'exp': t + 3600,
    })));
    final signer = RSASigner(SHA256Digest(), '0609608648016503040201')
      ..init(true, PrivateKeyParameter<RSAPrivateKey>(_key));
    final sig = signer.generateSignature(Uint8List.fromList(utf8.encode('$header.$claims')));
    return '$header.$claims.${_b64url(sig.bytes)}';
  }
}

/// Access tokens per scope set, renewed 5 minutes before they expire.
class GoogleAuth {
  final ServiceAccount account;
  final HttpClient http;
  final _cache = <String, (String, DateTime)>{};
  GoogleAuth(this.account, this.http);

  Future<String> token(List<String> scopes) async {
    final key = scopes.join(' ');
    final hit = _cache[key];
    if (hit != null && hit.$2.isAfter(DateTime.now().add(const Duration(minutes: 5)))) return hit.$1;
    final req = await http.postUrl(Uri.parse(account.tokenUri));
    req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
    req.write(Uri(queryParameters: {
      'grant_type': 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      'assertion': account.assertion(scopes),
    }).query);
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    if (res.statusCode != 200) throw CloudException('google_auth_failed', 'Google refused the service account (${res.statusCode}): ${_short(text)}');
    final j = jsonDecode(text) as Map;
    final tok = j['access_token'] as String;
    _cache[key] = (tok, DateTime.now().add(Duration(seconds: (j['expires_in'] as num?)?.toInt() ?? 3600)));
    return tok;
  }
}

String _short(String s) => s.length > 300 ? '${s.substring(0, 300)}…' : s;

class CloudException implements Exception {
  final String code;
  final String message;
  CloudException(this.code, this.message);
  @override
  String toString() => message;
}
