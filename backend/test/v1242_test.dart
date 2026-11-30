import 'package:test/test.dart';

import 'helpers.dart';

/// 1.24.2: found in the pre-handover test with 200 demo patients.
void main() {
  late TestServer s;
  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  test('a WhatsApp recipient without a name or number is a 400, not a database error', () async {
    for (final body in [
      {'phoneNumber': '0770'},
      {'label': 'Director'},
      {'label': ' ', 'phoneNumber': '0770'},
    ]) {
      final r = await s.call('POST', '/api/whatsapp/recipients', token: s.admin, body: body);
      expect([r.statusCode, (await s.json(r))['code']], [400, 'invalid_input'], reason: '$body');
    }
    expect(s.count('SELECT COUNT(*) FROM error_log;'), 0);
    final ok = await s.call('POST', '/api/whatsapp/recipients',
        token: s.admin, body: {'label': ' Director ', 'phoneNumber': '07701234567'});
    expect(ok.statusCode, 201);
    expect((await s.json(ok))['label'], 'Director');
  });
}
