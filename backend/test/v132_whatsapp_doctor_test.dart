import 'package:test/test.dart';

import 'package:hospital_backend/routes/doctor_routes.dart';

import 'helpers.dart';

/// 1.32.0: each doctor can have a WhatsApp number, so the new-patient
/// message goes straight to the patient's doctor.
void main() {
  late TestServer s;
  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  test('numbers are stored as WhatsApp wants them; Iraqi 07… gets 964', () {
    expect(cleanWhatsapp('0770 123 4567'), '9647701234567');
    expect(cleanWhatsapp('+964 770-123-4567'), '9647701234567');
    expect(cleanWhatsapp('00971501234567'), '971501234567');
    expect(cleanWhatsapp(''), isNull);
    expect(() => cleanWhatsapp('abc'), throwsFormatException);
    expect(() => cleanWhatsapp('123'), throwsFormatException);
  });

  test('Admin sets, changes and clears a doctor\'s number; everyone signed in can read it; bad input is refused', () async {
    final add = await s.json(await s.call('POST', '/api/doctors', token: s.admin, body: {'name': 'Dr Ali', 'type': 'surgeon', 'whatsapp': '07701234567'})) as Map;
    expect(add['whatsapp'], '9647701234567');
    final bad = await s.call('POST', '/api/doctors', token: s.admin, body: {'name': 'Dr X', 'whatsapp': 'not a number'});
    expect(bad.statusCode, 400);
    expect((await s.json(bad))['code'], 'whatsapp_invalid');
    final reception = await s.makeUser('desk', 'Reception');
    final list = await s.json(await s.call('GET', '/api/doctors', token: reception)) as List;
    expect(list.single['whatsapp'], '9647701234567');
    expect((await s.call('PUT', '/api/doctors/${add['id']}', token: reception, body: {'whatsapp': '0780'})).statusCode, 403);
    final upd = await s.json(await s.call('PUT', '/api/doctors/${add['id']}', token: s.admin, body: {'whatsapp': '+964 780 000 1111'})) as Map;
    expect(upd['whatsapp'], '9647800001111');
    expect((await s.call('PUT', '/api/doctors/${add['id']}', token: s.admin, body: {'whatsapp': '12'})).statusCode, 400);
    final cleared = await s.json(await s.call('PUT', '/api/doctors/${add['id']}', token: s.admin, body: {'whatsapp': ''})) as Map;
    expect(cleared['whatsapp'], isNull);
    expect(cleared['name'], 'Dr Ali', reason: 'other fields untouched');
  });
}
