import 'dart:convert';

import 'package:test/test.dart';

import 'helpers.dart';
import 'v113_insurance_test.dart' show today;

/// 1.18.0: the insurance program's report by status, with "exclude cancelled".
void main() {
  late TestServer s;
  late String ins;
  setUp(() async {
    s = await TestServer.start();
    ins = await s.makeUser('uins', 'Insurance');
  });
  tearDown(() => s.close());

  Future<dynamic> call(String m, String path, [Object? body]) async {
    final r = await s.call(m, path, token: ins, body: body);
    final text = await r.readAsString();
    return text.isEmpty ? null : jsonDecode(text);
  }

  Map<String, Object?> kase(num total, String status) => {
        'date': today(),
        'name': 'سجى',
        'doctor': 'لميعة',
        'operation': 'قيصرية',
        'status': status,
        'total': total,
      };

  test('the report groups by status and keeps cancelled cases only when asked', () async {
    final d = today();
    await call('POST', '/api/insurance/cases', kase(1000, 'تم الرفع'));
    await call('POST', '/api/insurance/cases', kase(2000, 'تم الرفع'));
    await call('POST', '/api/insurance/cases', kase(5000, 'ملغاة'));
    final r = await call('GET', '/api/insurance/report?from=$d&to=$d');
    expect([for (final g in r['byStatus']) (g['key'], g['count'], g['total'])], [('تم الرفع', 2, 3000)]);
    expect(r['byDoctor'].single['total'], 3000);
    final all = await call('GET', '/api/insurance/report?from=$d&to=$d&excludeCancelled=0');
    expect([for (final g in all['byStatus']) (g['key'], g['total'])], [('ملغاة', 5000), ('تم الرفع', 3000)]);
    expect(all['byDoctor'].single['total'], 8000);
    // The totals leave cancelled cases out of the money either way.
    expect(all['totals']['total'], 3000);
    expect(all['totals']['cancelled'], 1);
  });
}
