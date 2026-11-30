import 'package:hospital_backend/utils/blood.dart' show localDay;
import 'package:test/test.dart';

import 'helpers.dart';

/// 1.25.0: the hospital's licenses and work permits.
void main() {
  late TestServer s;
  late String writer;
  setUp(() async {
    s = await TestServer.start();
    writer = await s.makeUser('writer1', 'Writer');
  });
  tearDown(() => s.close());

  String day(int offset) =>
      DateTime.parse('${localDay()}T00:00:00Z').add(Duration(days: offset)).toIso8601String().substring(0, 10);

  Future<Map> add(Map<String, Object?> b, {String? token, int status = 201}) async {
    final r = await s.call('POST', '/api/licenses', token: token ?? writer, body: b);
    final j = await s.json(r);
    expect(r.statusCode, status, reason: '$j');
    return j as Map;
  }

  test('status by the end date and the reminder days; the list is sorted by the end', () async {
    final ok = await add({'name': 'المستشفى', 'kind': 'إجازة المستشفى', 'ref': '1234', 'issuer': 'وزارة الصحة', 'start': day(-5), 'end': day(30)});
    final warn = await add({'name': 'زينب كاظم', 'start': day(-20), 'end': day(5), 'remindDays': 7});
    final bad = await add({'name': 'حسين جاسم', 'start': day(-40), 'end': day(-2)});
    expect([ok['status'], warn['status'], bad['status']], ['ok', 'warn', 'bad']);
    expect(ok['kind'], 'إجازة المستشفى');
    expect([warn['daysLeft'], bad['daysLeft']], [5, -2]);
    final list = await s.json(await s.call('GET', '/api/licenses', token: writer)) as List;
    expect([for (final l in list) l['name']], ['حسين جاسم', 'زينب كاظم', 'المستشفى']);
    // The Writer's home counts the two to renew.
    final home = await s.json(await s.call('GET', '/api/home-stats', token: writer)) as Map;
    expect(home.toString(), contains('licensesDue: 2'));
  });

  test('a renewal closes the old letter; deleting the renewal opens it again', () async {
    final old = await add({'name': 'حسين جاسم', 'start': day(-40), 'end': day(-2)});
    final renewed = await add({'name': 'حسين جاسم', 'ref': '5678', 'start': day(-1), 'end': day(29), 'renewalOf': old['id']});
    expect(renewed['renewalOf'], old['id']);
    var list = await s.json(await s.call('GET', '/api/licenses', token: writer)) as List;
    expect(list.firstWhere((l) => l['id'] == old['id'])['status'], 'done');
    expect((await s.json(await s.call('POST', '/api/licenses', token: writer, body: {
      'name': 'x', 'start': day(0), 'end': day(1), 'renewalOf': old['id'],
    })))['code'], 'license_already_renewed');
    expect((await s.call('DELETE', '/api/licenses/${renewed['id']}', token: writer)).statusCode, 200);
    list = await s.json(await s.call('GET', '/api/licenses', token: writer)) as List;
    expect([list.single['id'], list.single['status']], [old['id'], 'bad']);
  });

  test('edit, and the fields are checked', () async {
    final l = await add({'name': 'علي', 'start': day(0), 'end': day(10)});
    final r = await s.call('PUT', '/api/licenses/${l['id']}', token: writer,
        body: {'name': 'علي حسن', 'kind': 'إجازة ممارسة المهنة', 'start': day(0), 'end': day(20), 'remindDays': 14, 'notes': 'لجنة'});
    final j = await s.json(r) as Map;
    expect([r.statusCode, j['name'], j['end'], j['remindDays'], j['notes']], [200, 'علي حسن', day(20), 14, 'لجنة']);
    Future<String> code(Map<String, Object?> b) async =>
        (await s.json(await s.call('POST', '/api/licenses', token: writer, body: b)))['code'] as String;
    expect(await code({'start': day(0), 'end': day(1)}), 'license_name_required');
    expect(await code({'name': 'x', 'start': day(0)}), 'license_dates_required');
    expect(await code({'name': 'x', 'start': day(5), 'end': day(1)}), 'license_end_before_start');
    expect(await code({'name': 'x', 'start': day(0), 'end': day(1), 'remindDays': 4}), 'invalid_input');
    expect(await code({'name': 'x', 'start': '2026-02-30', 'end': day(1)}), 'license_dates_required');
    expect((await s.call('PUT', '/api/licenses/999', token: writer, body: {'name': 'x', 'start': day(0), 'end': day(1)})).statusCode,
        404);
  });

  test('the letters office and Admin only', () async {
    await add({'name': 'Admin entry', 'start': day(0), 'end': day(1)}, token: s.admin);
    for (final role in ['Reception', 'Doctor', 'Nurse', 'Billing', 'Accountant', 'Insurance', 'Lab']) {
      final t = await s.makeUser('u_$role', role);
      expect((await s.call('GET', '/api/licenses', token: t)).statusCode, 403, reason: role);
      expect((await s.call('POST', '/api/licenses', token: t, body: {'name': 'x', 'start': day(0), 'end': day(1)})).statusCode,
          403, reason: role);
    }
  });
}
