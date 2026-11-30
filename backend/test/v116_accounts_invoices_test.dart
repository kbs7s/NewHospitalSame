import 'package:test/test.dart';

import 'helpers.dart';

/// 1.16.0: Accounts (the Accountant, and Admin) sees every invoice, read
/// only, by doctor, date, name, number, status, patient type, operation
/// and insurer, with the totals of what matches.
void main() {
  late TestServer s;
  late String acc, billing, desk;

  setUp(() async {
    s = await TestServer.start();
    acc = await s.makeUser('acc', 'Accountant');
    billing = await s.makeUser('cash', 'Billing');
    desk = await s.makeUser('desk', 'Reception');
    final db = s.appDb.db;
    await s.addPatient('P1', extra: {'pName': 'Zainab Ali', 'doctorName': 'Dr Karim', 'surgType': 'Appendectomy', 'type': 'Regular'});
    await s.addPatient('P2', extra: {'pName': 'Omar Hassan', 'doctorName': 'Dr Huda', 'surgType': 'Caesarean', 'type': 'Insurance'});
    await s.addPatient('P3', extra: {'pName': 'Laith Kareem', 'doctorName': 'Dr Karim', 'surgType': 'PCI', 'type': 'Catheterization'});
    db.execute("INSERT INTO insurance_companies (id, name) VALUES (7, 'National Insurance');");
    void inv(String number, String pid, int total, int paid, String status, String createdAt,
            {bool outside = false, int? insurer}) =>
        db.execute('''
          INSERT INTO invoices (number, pid, subtotal, total, paid, status, created_by, created_at, is_outside, outside_name,
            insurance_company_id, insurance_share)
          VALUES (?, ?, ?, ?, ?, ?, 'cash', ?, ?, ?, ?, ?);
        ''', [
          number, pid, total, total, paid, status, createdAt, outside ? 1 : 0, outside ? 'Walk-in Ahmed' : null,
          insurer, insurer == null ? 0 : total ~/ 2,
        ]);
    inv('INV-1', 'P1', 100000, 100000, 'paid', '2026-10-01 09:00:00');
    inv('INV-2', 'P2', 200000, 50000, 'partial', '2026-10-10 09:00:00', insurer: 7);
    inv('INV-3', 'P3', 300000, 0, 'unpaid', '2026-10-20 09:00:00');
    inv('INV-4', 'OUT-1', 40000, 40000, 'paid', '2026-10-20 10:00:00', outside: true);
    inv('INV-5', 'P1', 999999, 0, 'cancelled', '2026-10-21 10:00:00');
  });
  tearDown(() => s.close());

  Future<Map> list(String token, [String query = '']) async {
    final r = await s.call('GET', '/api/accounts/invoices$query', token: token);
    expect(r.statusCode, 200);
    return await s.json(r) as Map;
  }

  List numbers(Map m) => [for (final i in m['items'] as List) i['number']];

  test('all invoices but the cancelled, newest first, with totals and the choices', () async {
    final all = await list(acc);
    expect(numbers(all), ['INV-4', 'INV-3', 'INV-2', 'INV-1']);
    expect(all['totals'], {'count': 4, 'total': 640000, 'paid': 190000, 'balance': 450000, 'discount': 0, 'insuranceShare': 100000});
    expect((all['choices'] as Map)['doctors'], ['Dr Huda', 'Dr Karim']);
    expect((all['choices'] as Map)['insurers'], [{'id': 7, 'name': 'National Insurance'}]);
    final out = (all['items'] as List).first as Map;
    expect([out['patientName'], out['patientType'], out['pid']], ['Walk-in Ahmed', 'outside', null]);
  });

  test('each filter', () async {
    expect(numbers(await list(acc, '?doctor=Dr%20Karim')), ['INV-3', 'INV-1']);
    expect(numbers(await list(acc, '?from=2026-10-05&to=2026-10-15')), ['INV-2']);
    expect(numbers(await list(acc, '?q=Omar')), ['INV-2']);
    expect(numbers(await list(acc, '?q=Walk')), ['INV-4']);
    expect(numbers(await list(acc, '?number=INV-3')), ['INV-3']);
    expect(numbers(await list(acc, '?status=partial')), ['INV-2']);
    expect(numbers(await list(acc, '?status=cancelled')), ['INV-5']);
    expect(numbers(await list(acc, '?ptype=Insurance')), ['INV-2']);
    expect(numbers(await list(acc, '?ptype=Catheterization')), ['INV-3']);
    expect(numbers(await list(acc, '?ptype=Regular')), ['INV-1']);
    expect(numbers(await list(acc, '?ptype=outside')), ['INV-4']);
    expect(numbers(await list(acc, '?operation=PCI')), ['INV-3']);
    expect(numbers(await list(acc, '?insurerId=7')), ['INV-2']);
    final both = await list(acc, '?doctor=Dr%20Karim&status=unpaid');
    expect([numbers(both), (both['totals'] as Map)['balance']], [['INV-3'], 300000]);
    // Paging: the totals stay those of everything that matches.
    final page = await list(acc, '?limit=2');
    expect([numbers(page), page['hasMore'], (page['totals'] as Map)['count']], [['INV-4', 'INV-3'], true, 4]);
  });

  test('Accountant and Admin only, read only', () async {
    await list(s.admin);
    for (final t in [billing, desk]) {
      expect((await s.call('GET', '/api/accounts/invoices', token: t)).statusCode, 403);
    }
    expect((await s.call('POST', '/api/accounts/invoices', token: acc, body: {})).statusCode, isNot(200));
    // Admin's switch for the Accountant's section covers it.
    await s.call('PUT', '/api/admin/roles/Accountant/access', token: s.admin, body: {'accounts': false});
    expect((await s.call('GET', '/api/accounts/invoices', token: acc)).statusCode, 403);
  });
}
