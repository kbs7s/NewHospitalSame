import 'dart:convert';

import 'package:test/test.dart';

import 'helpers.dart';

/// 1.17.0: the writer's ready texts, the attachments line, the stamp,
/// the QR code and the line spacing.
void main() {
  late TestServer s;
  late String writer;

  setUp(() async {
    s = await TestServer.start();
    writer = await s.makeUser('w1', 'Writer');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String method, String path, {String? token, Object? body}) async {
    final r = await s.call(method, path, token: token ?? writer, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  test('the writers share ready texts: three to start with, add and delete', () async {
    final (c, list) = await call('GET', '/api/letters/templates');
    expect(c, 200);
    expect([for (final t in list as List) t['name']], containsAll(['كتاب تغطية مرفقات', 'تأييد استمرار بالدوام']));
    final (c2, added) = await call('POST', '/api/letters/templates',
        body: {'name': 'شكر وتقدير', 'subject': 'شكر', 'body': 'نتقدم إليكم بالشكر...'});
    expect(c2, 201);
    expect(added['createdBy'], 'w1');
    expect((await call('POST', '/api/letters/templates', body: {'name': 'x', 'body': ''})).$1, 400);
    expect(((await call('GET', '/api/letters/templates', token: s.admin)).$2 as List), hasLength(4));
    await call('DELETE', '/api/letters/templates/${added['id']}');
    expect(((await call('GET', '/api/letters/templates')).$2 as List), hasLength(3));
    final nurse = await s.makeUser('n1', 'Nurse');
    expect((await call('GET', '/api/letters/templates', token: nurse)).$1, 403);
  });

  test('a letter keeps its attachments line', () async {
    final (c, l) = await call('POST', '/api/letters', body: {
      'direction': 'outgoing',
      'letterType': 'free',
      'correspondent': 'مديرية الصحة',
      'subject': 'مرفقات',
      'body': 'نرفق لكم طياً',
      'fields': {'att': 'طياً كتاب', 'cc': 'الأرشيف'},
    });
    expect(c, 201);
    expect(l['fields']['att'], 'طياً كتاب');
  });

  test('the writer sets the QR default and line spacing; only Admin sets the stamp', () async {
    final (c, set) = await call('PUT', '/api/settings/letters', body: {'qrDefault': true, 'lineSpacing': 'wide'});
    expect(c, 200);
    expect([set['qrDefault'], set['lineSpacing']], [true, 'wide']);
    expect((await call('PUT', '/api/settings/letters', body: {'lineSpacing': 'huge'})).$1, 400);
    const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';
    expect((await call('PUT', '/api/settings/letters/stamp-image', body: {'mime': 'image/png', 'dataBase64': png})).$1, 403);
    final (c2, withStamp) = await call('PUT', '/api/settings/letters/stamp-image',
        token: s.admin, body: {'mime': 'image/png', 'dataBase64': png});
    expect(c2, 200);
    expect(withStamp['stampImageBase64'], png);
    final (_, gone) = await call('DELETE', '/api/settings/letters/stamp-image', token: s.admin);
    expect(gone['stampImageBase64'], isNull);
  });
}
