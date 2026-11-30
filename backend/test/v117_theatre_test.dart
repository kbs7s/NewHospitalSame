import 'package:test/test.dart';

import 'helpers.dart';

/// 1.17.0: the operating room (صالة العمليات) — enter surgery, record the
/// supplies used, end surgery.
void main() {
  late TestServer s;
  late String theatre;

  setUp(() async {
    s = await TestServer.start();
    theatre = await s.makeUser('or1', 'Theatre');
    await s.addPatient('P1', extra: {
      'pName': 'Zainab Ali',
      'doctorName': 'Dr K',
      'surgType': 'Appendectomy',
      'conditionDescription': 'Appendicitis',
      'roomNumber': '12',
    });
    await s.addPatient('P2', extra: {'pName': 'Omar Hassan'});
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String method, String path, [Object? body, String? token]) async {
    final r = await s.call(method, path, token: token ?? theatre, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : (await s.json(r.change(body: text))));
  }

  test('the supplies list starts with the paper form\'s 41 items and can be changed', () async {
    final (c, list) = await call('GET', '/api/theatre/supplies');
    expect(c, 200);
    expect((list as List).length, 41);
    expect(list.first['name'], 'سيت فرش');
    final (c2, added) = await call('POST', '/api/theatre/supplies', {'name': 'شاش'});
    expect(c2, 201);
    expect((await call('POST', '/api/theatre/supplies', {'name': 'شاش'})).$1, 409);
    expect((await call('PUT', '/api/theatre/supplies/${added['id']}', {'active': false})).$1, 200);
    expect(((await call('GET', '/api/theatre/supplies')).$2 as List).length, 41);
    expect(((await call('GET', '/api/theatre/supplies?includeInactive=true')).$2 as List).length, 42);
  });

  test('enter surgery, add supplies quickly, end surgery', () async {
    final (_, patients) = await call('GET', '/api/theatre/patients');
    final p1 = (patients as List).firstWhere((p) => p['pid'] == 'P1') as Map;
    expect(p1['openRecordId'], isNull);
    expect(p1.containsKey('conditionDescription'), isFalse);

    final (c, rec) = await call('POST', '/api/theatre/records', {'pid': 'P1', 'theatre': '2'});
    expect(c, 201);
    expect(rec['status'], 'open');
    expect(rec['surgeon'], 'Dr K');
    expect(rec['operation'], 'Appendectomy');
    expect(rec['number'], '001');
    expect((await call('POST', '/api/theatre/records', {'pid': 'P1'})).$1, 409);
    expect(s.count("SELECT COUNT(*) FROM patients WHERE pid = 'P1' AND in_surgery = 1 AND time_in_surgery IS NOT NULL"), 1);

    final id = rec['id'];
    await call('POST', '/api/theatre/records/$id/items', {'name': 'كفوف'});
    final (_, twice) = await call('POST', '/api/theatre/records/$id/items', {'name': 'كفوف'});
    expect(twice['items'], hasLength(1));
    expect(twice['items'][0]['count'], 2);
    final (_, noted) = await call('POST', '/api/theatre/records/$id/items', {'name': 'خيط نايلون', 'note': '3/0'});
    expect(noted['items'], hasLength(2));
    final itemId = noted['items'][1]['id'];
    final (_, changed) = await call('PUT', '/api/theatre/records/$id/items/$itemId', {'count': 3});
    expect(changed['items'][1]['count'], 3);
    expect((await call('PUT', '/api/theatre/records/$id/items/$itemId', {'count': 0})).$1, 400);
    final (_, removed) = await call('DELETE', '/api/theatre/records/$id/items/$itemId');
    expect(removed['items'], hasLength(1));
    expect((await call('PUT', '/api/theatre/records/$id', {'orNurse': 'Sara'})).$2['orNurse'], 'Sara');

    final (_, open) = await call('GET', '/api/theatre/records?status=open');
    expect([for (final r in open as List) r['pid']], ['P1']);

    final (ce, ended) = await call('POST', '/api/theatre/records/$id/end');
    expect(ce, 200);
    expect(ended['status'], 'closed');
    expect(s.count("SELECT COUNT(*) FROM patients WHERE pid = 'P1' AND in_surgery = 0 AND time_out_surgery IS NOT NULL"), 1);
    expect(((await call('GET', '/api/theatre/records?status=open')).$2 as List), isEmpty);
    expect(((await call('GET', '/api/theatre/records?status=closed&q=Zainab')).$2 as List), hasLength(1));

    // Ended: staff can no longer change it; Admin can correct it.
    expect((await call('POST', '/api/theatre/records/$id/items', {'name': 'كاون'})).$1, 400);
    expect((await call('POST', '/api/theatre/records/$id/end')).$1, 400);
    expect((await call('POST', '/api/theatre/records/$id/items', {'name': 'كاون'}, s.admin)).$1, 200);
    // And the patient can go in again for a second operation.
    expect((await call('POST', '/api/theatre/records', {'pid': 'P1'})).$1, 201);
  });

  test('the operating room sees its department only; other roles are refused', () async {
    expect((await call('GET', '/api/patients')).$1, 403);
    expect((await call('GET', '/api/patients/P1')).$1, 403);
    expect((await call('GET', '/api/billing/invoices')).$1, 403);
    expect((await call('GET', '/api/me')).$1, 200);
    expect((await call('GET', '/api/home-stats')).$1, 200);
    final nurse = await s.makeUser('n1', 'Nurse');
    expect((await call('GET', '/api/theatre/records', null, nurse)).$1, 403);
    expect((await call('POST', '/api/theatre/records', {'pid': 'P2'}, nurse)).$1, 403);
    expect((await call('GET', '/api/theatre/records', null, s.admin)).$1, 200);
  });

  test('Admin\'s switch turns the operating room off; the roles home has its card', () async {
    expect((await s.call('PUT', '/api/admin/roles/Theatre/access', token: s.admin, body: {'theatre': false})).statusCode, 200);
    expect((await call('GET', '/api/theatre/records')).$1, 403);
    final (_, cards) = await call('GET', '/api/admin/roles', null, s.admin);
    final card = (cards as List).firstWhere((c) => c['role'] == 'Theatre') as Map;
    expect((card['metrics'] as Map).keys, containsAll(['inTheatre', 'surgeriesToday']));
  });
}
