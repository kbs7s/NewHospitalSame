import 'package:test/test.dart';

import 'helpers.dart';

/// 1.18.0: the supply program's live board — waiting, Start, End — its
/// print header settings and "restore the 41 defaults".
void main() {
  late TestServer s;
  late String theatre;

  setUp(() async {
    s = await TestServer.start();
    theatre = await s.makeUser('or1', 'Theatre');
    await s.addPatient('P1', extra: {'pName': 'Zainab Ali', 'doctorName': 'Dr K', 'surgType': 'Appendectomy'});
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String method, String path, [Object? body, String? token]) async {
    final r = await s.call(method, path, token: token ?? theatre, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : (await s.json(r.change(body: text))));
  }

  test('a patient waits on the board, then starts (onto the Surgery board) and ends', () async {
    final (c, rec) = await call('POST', '/api/theatre/records', {'pid': 'P1', 'waiting': true});
    expect(c, 201);
    expect(rec['waiting'], isTrue);
    expect(s.count("SELECT COUNT(*) FROM patients WHERE pid = 'P1' AND time_in_surgery IS NOT NULL"), 0);
    // Items can be prepared while waiting; ending needs a start.
    expect((await call('POST', '/api/theatre/records/${rec['id']}/items', {'name': 'كفوف', 'count': 2})).$1, 200);
    expect((await call('POST', '/api/theatre/records/${rec['id']}/end')).$1, 409);
    // The started list (and a 1.17 app's) leaves it out; the waiting list has it.
    expect(((await call('GET', '/api/theatre/records?status=open')).$2 as List), isEmpty);
    expect(((await call('GET', '/api/theatre/records?status=waiting')).$2 as List).single['id'], rec['id']);
    final p1 = ((await call('GET', '/api/theatre/patients')).$2 as List).firstWhere((p) => p['pid'] == 'P1');
    expect((p1['openRecordId'], p1['waitingRecordId']), (null, rec['id']));
    // Only one at a time.
    expect((await call('POST', '/api/theatre/records', {'pid': 'P1'})).$1, 409);

    final (c2, started) = await call('POST', '/api/theatre/records/${rec['id']}/start');
    expect(c2, 200);
    expect(started['waiting'], isFalse);
    expect(s.count("SELECT COUNT(*) FROM patients WHERE pid = 'P1' AND time_in_surgery IS NOT NULL"), 1);
    expect((await call('POST', '/api/theatre/records/${rec['id']}/start')).$1, 409);
    expect((await call('DELETE', '/api/theatre/records/${rec['id']}')).$1, 409);
    expect((await call('POST', '/api/theatre/records/${rec['id']}/end')).$1, 200);
    expect(s.count("SELECT COUNT(*) FROM patients WHERE pid = 'P1' AND time_out_surgery IS NOT NULL"), 1);
  });

  test('a waiting patient can be taken off the board', () async {
    final (_, rec) = await call('POST', '/api/theatre/records', {'pid': 'P1', 'waiting': true});
    expect((await call('DELETE', '/api/theatre/records/${rec['id']}')).$1, 200);
    expect(s.count('SELECT COUNT(*) FROM theatre_records'), 0);
  });

  test('the A5 form header is Admin\'s; the 41 items come back', () async {
    final (_, d) = await call('GET', '/api/theatre/settings');
    expect(d['orientation'], 'portrait');
    expect((await call('PUT', '/api/theatre/settings', {'unit': 'x'})).$1, 403);
    final (c, saved) = await call('PUT', '/api/theatre/settings',
        {'hospital': 'H', 'formTitle': 'F', 'unit': 'U', 'footer': 'N', 'orientation': 'landscape'}, s.admin);
    expect(c, 200);
    expect(saved, {'hospital': 'H', 'formTitle': 'F', 'unit': 'U', 'footer': 'N', 'orientation': 'landscape'});
    expect((await call('GET', '/api/theatre/settings')).$2['orientation'], 'landscape');

    final list = (await call('GET', '/api/theatre/supplies')).$2 as List;
    await call('PUT', '/api/theatre/supplies/${list.first['id']}', {'active': false});
    s.appDb.db.execute("DELETE FROM theatre_supplies WHERE name = 'كفوف';");
    expect(((await call('GET', '/api/theatre/supplies')).$2 as List).length, 39);
    expect((await call('POST', '/api/theatre/supplies/defaults')).$1, 403);
    final (c2, r) = await call('POST', '/api/theatre/supplies/defaults', null, s.admin);
    expect(c2, 200);
    expect(r, {'added': 1, 'total': 41});
    expect(((await call('GET', '/api/theatre/supplies')).$2 as List).length, 41);
  });
}
