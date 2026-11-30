import 'dart:convert';

import 'package:test/test.dart';

import 'helpers.dart';

/// 1.18.0: the letters' font, Amiri (the letters program's) or Noto.
void main() {
  late TestServer s;
  late String writer;
  setUp(() async {
    s = await TestServer.start();
    writer = await s.makeUser('w1', 'Writer');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, [Object? body]) async {
    final r = await s.call(m, path, token: writer, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  test('Amiri by default; the Writer can choose Noto; nothing else is taken', () async {
    expect((await call('GET', '/api/settings/letters')).$2['fontName'], 'amiri');
    expect((await call('PUT', '/api/settings/letters', {'fontName': 'times'})).$1, 400);
    final (c, saved) = await call('PUT', '/api/settings/letters', {'fontName': 'noto'});
    expect(c, 200);
    expect(saved['fontName'], 'noto');
    expect((await call('GET', '/api/settings/letters')).$2['fontName'], 'noto');
  });
}
