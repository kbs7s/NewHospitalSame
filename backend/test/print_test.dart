import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// The print settings (the browser prints on the PC in front of it).
void main() {
  late TestServer s;
  late String rec;

  setUp(() async {
    s = await TestServer.start();
    rec = await s.makeUser('rec', 'Reception');
  });
  tearDown(() => s.close());

  Future<Map<String, dynamic>> ok(Response r, [int status = 200]) async {
    final body = await r.readAsString();
    expect(r.statusCode, status, reason: body);
    return (jsonDecode(body) as Map).cast<String, dynamic>();
  }

  test('settings: all on by default; only Admin changes them', () async {
    expect(await ok(await s.call('GET', '/api/print/settings', token: rec)),
        {'printOnRegister': true, 'whatsappOnRegister': true});
    expect((await s.call('PUT', '/api/print/settings', token: rec, body: {'printOnRegister': false})).statusCode, 403);
    final changed = await ok(await s.call('PUT', '/api/print/settings',
        token: s.admin, body: {'printOnRegister': false, 'whatsappOnRegister': false}));
    expect(changed, {'printOnRegister': false, 'whatsappOnRegister': false});
    expect((await s.call('PUT', '/api/print/settings', token: s.admin, body: {'printOnRegister': 'yes'})).statusCode, 400);
  });

  test('the old print-station routes are gone', () async {
    for (final (m, p) in [
      ('POST', '/api/print/jobs'),
      ('GET', '/api/print/jobs'),
      ('GET', '/api/print/station'),
      ('POST', '/api/print/station/next'),
    ]) {
      expect((await s.call(m, p, token: s.admin)).statusCode, 404, reason: '$m $p');
    }
  });
}
