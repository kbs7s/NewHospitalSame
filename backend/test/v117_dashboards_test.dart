import 'package:test/test.dart';

import 'helpers.dart';

/// 1.17.0: the numbers behind the Writer's and the Accountant's
/// dashboards (laid out like the letters program's home).
void main() {
  late TestServer s;
  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  test('letter stats: today, this week, the last 12 months, recipients and writers', () async {
    final writer = await s.makeUser('writer1', 'Writer');
    for (final (to, type) in [('Ministry', 'free'), ('Ministry', 'medical_report'), ('Court', 'free')]) {
      final r = await s.call('POST', '/api/letters', token: writer, body: {
        'direction': 'outgoing',
        'letterType': type,
        'subject': 'S',
        'body': 'B',
        'correspondent': to,
        'issue': true,
      });
      expect(r.statusCode, 201, reason: await r.readAsString());
    }
    final st = await s.json(await s.call('GET', '/api/letters/stats', token: writer)) as Map;
    expect([st['all'], st['today'], st['week'], st['month'], st['lastMonth']], [3, 3, 3, 3, 0]);
    expect((st['months'] as List), hasLength(12));
    expect((st['months'] as List).last['count'], 3);
    expect((st['byTypeMonth'] as Map)['free'], 2);
    expect((st['topCorrespondents'] as List).first, {'name': 'Ministry', 'count': 2});
    expect((st['byWriter'] as List).single['count'], 3);
    expect(st.containsKey('unanswered'), isTrue);
  });

  test('accounts home: counts, kinds, months, doctors and the latest sheets', () async {
    final acc = await s.makeUser('acc', 'Accountant');
    final now = DateTime.now();
    final day = '${now.year}-${'${now.month}'.padLeft(2, '0')}-${'${now.day}'.padLeft(2, '0')}';
    for (final price in [100, 250]) {
      final r = await s.call('POST', '/api/accounts/sheets/supp', token: acc, body: {
        'patient': 'P$price',
        'doc': 'Dr K',
        'date': day,
        'items': [
          {'name': 'Plate', 'price': price}
        ],
      });
      expect(r.statusCode, 201, reason: await r.readAsString());
    }
    final h = await s.json(await s.call('GET', '/api/accounts/home', token: acc)) as Map;
    expect([h['today'], h['month'], h['all'], h['monthAmount']], [2, 2, 2, 350]);
    expect((h['byKind'] as Map)['supp'], {'all': 2, 'month': 2});
    expect((h['months'] as List), hasLength(12));
    expect((h['topDoctors'] as List).single, {'name': 'Dr K', 'count': 2});
    expect((h['recent'] as List).first['patient'], 'P250');
    final nurse = await s.makeUser('n1', 'Nurse');
    expect((await s.call('GET', '/api/accounts/home', token: nurse)).statusCode, 403);
  });
}
