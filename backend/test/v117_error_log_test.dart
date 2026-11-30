import 'dart:convert';

import 'package:hospital_backend/models/user.dart';
import 'package:hospital_backend/utils/error_log.dart';
import 'package:hospital_backend/utils/sessions.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// 1.17.0: the error log — where an error happened, for whom, its stack
/// trace, and a reference the user can quote.
void main() {
  late TestServer s;

  setUp(() async => s = await TestServer.start());
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String method, String path, {String? token, Object? body}) async {
    final r = await s.call(method, path, token: token ?? s.admin, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  test('an unexpected server error is saved with where, who and the stack; the answer carries its reference', () async {
    final user = AppUser(id: 1, username: 'karim', role: 'Nurse');
    final handler = const Pipeline()
        .addMiddleware(errorMiddleware())
        .addMiddleware((inner) => (r) => inner(r.change(context: {'user': user})))
        .addMiddleware(errorUserTag())
        .addHandler((Request r) => throw StateError('the board broke'));
    final r = await handler(Request('GET', Uri.parse('http://localhost/api/rooms/board?q=secret')));
    expect(r.statusCode, 500);
    final body = jsonDecode(await r.readAsString()) as Map;
    expect(body['code'], 'internal_error');
    final ref = body['params']['ref'] as String;
    expect(ref, startsWith('E-'));

    final (_, list) = await call('GET', '/api/errors');
    final e = (list as List).single as Map;
    expect(e['ref'], ref);
    expect(e['path'], '/api/rooms/board', reason: 'never the search text');
    expect([e['method'], e['status'], e['username'], e['role'], e['source']], ['GET', 500, 'karim', 'Nurse', 'server']);
    final (_, detail) = await call('GET', '/api/errors/${e['id']}');
    expect(detail['stack'], contains('v117_error_log_test.dart'));
    expect(detail['message'], contains('the board broke'));

    // The same error again adds to its count.
    await handler(Request('GET', Uri.parse('http://localhost/api/rooms/board')));
    final (_, again) = await call('GET', '/api/errors');
    expect((again as List).single['occurrences'], 2);
  });

  test('a database refusal and a wrong-typed field are logged too, with a reference', () async {
    s.failNext('rooms');
    final (c, body) = await call('POST', '/api/rooms', body: {'roomNumber': '9', 'floor': '1', 'bedCount': 1});
    expect(c, 409);
    expect(body['params']['ref'], startsWith('E-'));
    final (c2, body2) = await call('POST', '/api/rooms', body: {'roomNumber': 9});
    expect(c2, 400);
    expect(body2['params']['ref'], startsWith('E-'));
    final (_, list) = await call('GET', '/api/errors');
    expect([for (final e in list as List) e['status']], containsAll([409, 400]));
  });

  test('apps report crashes (every role, even the Writer); only Admin reads and fixes the log', () async {
    final writer = await s.makeUser('w1', 'Writer');
    final (c, rep) = await call('POST', '/api/errors/report',
        token: writer,
        body: {'message': 'Null check operator used on a null value', 'stack': '#0 LettersScreen.build', 'screen': 'LettersScreen', 'appVersion': '1.17.0', 'platform': 'windows'});
    expect(c, 200);
    final ref = rep['ref'] as String;
    expect((await call('GET', '/api/errors', token: writer)).$1, 403);

    final (_, list) = await call('GET', '/api/errors?source=app');
    final e = (list as List).single as Map;
    expect([e['ref'], e['username'], e['role'], e['path'], e['appVersion']], [ref, 'w1', 'Writer', 'LettersScreen', '1.17.0']);
    expect(((await call('GET', '/api/errors?q=$ref')).$2 as List), hasLength(1));
    expect(((await call('GET', '/api/errors/summary')).$2 as Map)['open'], 1);

    final (_, fixed) = await call('POST', '/api/errors/${e['id']}/resolve', body: {'note': 'fixed in 1.17.1'});
    expect([fixed['resolved'], fixed['resolvedBy'], fixed['note']], [true, 'admin', 'fixed in 1.17.1']);
    expect(((await call('GET', '/api/errors')).$2 as List), isEmpty);
    expect(((await call('GET', '/api/errors?status=fixed')).$2 as List), hasLength(1));
    await call('POST', '/api/errors/${e['id']}/reopen');
    expect(((await call('GET', '/api/errors')).$2 as List), hasLength(1));
    await call('POST', '/api/errors/${e['id']}/resolve');
    await call('POST', '/api/errors/clear-fixed');
    expect(((await call('GET', '/api/errors?status=all')).$2 as List), isEmpty);
  });

  test('Admin\'s card counts the errors not yet fixed', () async {
    ErrorLog.record(source: 'server', message: 'backup failed');
    final (_, cards) = await call('GET', '/api/admin/roles');
    final admin = (cards as List).firstWhere((c) => c['role'] == 'Admin') as Map;
    expect(admin['metrics']['openErrors'], 1);
    expect(admin['alerts'], greaterThanOrEqualTo(1));
  });
}
