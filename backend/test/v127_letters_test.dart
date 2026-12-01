import 'dart:convert';

import 'package:test/test.dart';

import 'package:hospital_backend/utils/arabic.dart';

import 'helpers.dart';

/// 1.27.0, the letters program v4: the search ignores how Arabic is
/// typed, the archive can show every letter that is not cancelled, and a
/// cancelled letter can be restored with its number.
void main() {
  late TestServer s;
  late String writer;
  late String other;
  setUp(() async {
    s = await TestServer.start();
    writer = await s.makeUser('w1', 'Writer');
    other = await s.makeUser('w2', 'Writer');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, [Object? body, String? token]) async {
    final r = await s.call(m, path, token: token ?? writer, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  Future<Map> issue(Map<String, Object?> extra) async {
    final (c, l) = await call('POST', '/api/letters', {
      'direction': 'outgoing', 'language': 'ar', 'correspondent': 'دائرة الصحة', 'subject': 'طلب', 'body': 'نص',
      'issue': true, ...extra,
    });
    expect(c, 201, reason: '$l');
    return l as Map;
  }

  List numbers(dynamic page) => [for (final l in page['items']) l['number']];

  test('normalizeArabic', () {
    expect(normalizeArabic('أحمد إبراهيم آمنة'), 'احمد ابراهيم امنه');
    expect(normalizeArabic('مُسْتَشْفَى  الـشفاء'), 'مستشفي الشفاء');
    expect(normalizeArabic('رقم ٢٠٢٦ و ۱۲'), 'رقم 2026 و 12');
    expect(normalizeArabic('Ahmed'), 'ahmed');
  });

  test('the search matches hamza, ة/ه, ى/ي, diacritics and Arabic digits', () async {
    await issue({'number': '501', 'patientName': 'أحمد عبد الله', 'subject': 'تقرير طبي'});
    await issue({'number': '502', 'patientName': 'فاطمة علي', 'correspondent': 'مستشفى الكرامة'});
    expect(numbers((await call('GET', '/api/letters?q=${Uri.encodeQueryComponent('احمد')}')).$2), ['501']);
    expect(numbers((await call('GET', '/api/letters?q=${Uri.encodeQueryComponent('فاطمه')}')).$2), ['502']);
    expect(numbers((await call('GET', '/api/letters?q=${Uri.encodeQueryComponent('مستشفي')}')).$2), ['502']);
    expect(numbers((await call('GET', '/api/letters?q=${Uri.encodeQueryComponent('تَقْرير')}')).$2), ['501']);
    expect(numbers((await call('GET', '/api/letters?q=${Uri.encodeQueryComponent('٥٠٢')}')).$2), ['502']);
    // % and _ are plain text, not wildcards.
    expect((await call('GET', '/api/letters?q=%25')).$2['items'], isEmpty);
  });

  test('status=active hides cancelled letters; cancelled ones are restored with their number', () async {
    final a = await issue({'number': '601'});
    await issue({'number': '602'});
    final (c1, cancelled) = await call('POST', '/api/letters/${a['id']}/cancel', {'reason': 'خطأ في الاسم'});
    expect(c1, 200);
    expect(cancelled['status'], 'cancelled');
    expect(numbers((await call('GET', '/api/letters?status=active')).$2), ['602']);
    expect(numbers((await call('GET', '/api/letters?status=cancelled')).$2), ['601']);
    expect((await call('GET', '/api/letters')).$2['total'], 2);

    // Not someone else's, and only a cancelled letter.
    expect((await call('POST', '/api/letters/${a['id']}/restore', {}, other)).$1, 403);
    final (c2, restored) = await call('POST', '/api/letters/${a['id']}/restore', {});
    expect(c2, 200);
    expect(restored['status'], 'issued');
    expect(restored['number'], '601');
    expect(restored['cancelReason'], isNull);
    expect([for (final h in restored['history']) h['action']], contains('restored'));
    expect((await call('POST', '/api/letters/${a['id']}/restore', {})).$2['code'], 'letter_not_cancelled');
    expect(numbers((await call('GET', '/api/letters?status=active')).$2), containsAll(['601', '602']));
  });
}
