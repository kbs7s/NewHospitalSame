import 'package:test/test.dart';

import 'helpers.dart';

/// 1.18.0: the pharmacy (الصيدلية) — the Pharmacist role, the drug list,
/// prescriptions / invoices (cash, prescription only, on an inpatient's
/// account), Admin's approval for edits, cancels and price changes, the
/// pharmacy's patients, Accounts → Invoices, and Admin's switch.
void main() {
  late TestServer s;
  late String ph, doc, acc;
  setUp(() async {
    s = await TestServer.start();
    ph = await s.makeUser('ph1', 'Pharmacist');
    doc = await s.makeUser('doc1', 'Doctor');
    acc = await s.makeUser('acc1', 'Accountant');
    await s.addPatient('IN1', extra: {'pName': 'Ali Hasan', 'pAge': '40', 'pSex': 'M', 'alerts': 'Penicillin allergy'});
    await s.addPatient('OUT1', extra: {'pName': 'Sara'});
    s.appDb.db.execute("UPDATE patients SET discharged = 1 WHERE pid = 'OUT1';");
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String m, String path, {Object? body, String? token}) async {
    final r = await s.call(m, path, token: token ?? ph, body: body);
    return (r.statusCode, await s.json(r));
  }

  Map<String, Object?> rx({String status = 'cash', String? pid, String patient = 'Walk-in', int discount = 0}) => {
        'patient': patient,
        if (pid != null) 'pid': pid,
        'status': status,
        'discount': discount,
        'doctor': 'Dr K',
        'lines': [
          {'name': 'Flagyl', 'strength': '500 mg', 'count': 2, 'dosage': '1 x 3', 'unitPrice': 1500},
          {'name': 'Ferofolic', 'count': 1, 'unitPrice': 3500},
          {'name': ''},
        ],
      };

  test('the Pharmacist works in the pharmacy only; Doctors are refused', () async {
    expect((await call('GET', '/api/pharmacy/drugs')).$1, 200);
    expect((await call('GET', '/api/patients')).$1, 403);
    expect((await call('GET', '/api/billing/invoices')).$1, 403);
    expect((await call('GET', '/api/pharmacy/drugs', token: doc)).$1, 403);
    expect((await call('GET', '/api/pharmacy/drugs', token: s.admin)).$1, 200);
    final (_, me) = await call('GET', '/api/me');
    expect(me['role'], 'Pharmacist');
  });

  test('a cash sale: lines, discount, tax off by default, numbers in order', () async {
    final (c, r) = await call('POST', '/api/pharmacy/rx', body: rx(discount: 500));
    expect(c, 201, reason: '$r');
    expect((r['number'], r['subtotal'], r['discount'], r['tax'], r['total']), (1, 6500, 500, 0, 6000));
    expect((r['lines'] as List).length, 2);
    final (_, r2) = await call('POST', '/api/pharmacy/rx', body: {...rx(), 'taxPct': 10});
    expect((r2['number'], r2['tax'], r2['total']), (2, 650, 7150));
    expect((await call('GET', '/api/pharmacy/next-number')).$2['number'], 3);
    expect((await call('POST', '/api/pharmacy/rx', body: {...rx(), 'lines': []})).$1, 400);
    expect((await call('POST', '/api/pharmacy/rx', body: rx(discount: 99999))).$1, 400);
  });

  test('a prescription only has no prices', () async {
    final (_, r) = await call('POST', '/api/pharmacy/rx', body: rx(status: 'rx', discount: 100));
    expect((r['total'], r['discount'], (r['lines'] as List).first['unitPrice']), (0, 0, 0));
  });

  test('on account: an inpatient only; one line on the stay invoice; a cancel takes it off', () async {
    expect((await call('POST', '/api/pharmacy/rx', body: rx(status: 'account'))).$1, 400);
    expect((await call('POST', '/api/pharmacy/rx', body: rx(status: 'account', pid: 'OUT1'))).$1, 400);
    final (c, r) = await call('POST', '/api/pharmacy/rx', body: rx(status: 'account', pid: 'IN1'));
    expect(c, 201, reason: '$r');
    expect(r['patient'], 'Walk-in');
    int line() => s.count("SELECT COUNT(*) FROM invoice_items WHERE auto_source = 'pharmacy:${r['id']}' AND line_total = 6500");
    expect(line(), 1);
    // The Pharmacist's cancel waits for Admin; Admin's goes through.
    final (c2, asked) = await call('POST', '/api/pharmacy/rx/${r['id']}/cancel', body: {'reason': 'wrong patient'});
    expect(c2, 202);
    expect(asked['change']['kind'], 'pharmacy_cancel');
    expect(line(), 1);
    expect((await call('PUT', '/api/pharmacy/rx/${r['id']}', body: rx(status: 'account', pid: 'IN1'))).$1, 409);
    final id = asked['change']['id'];
    expect((await call('POST', '/api/changes/$id/decide', token: s.admin, body: {'decision': 'approve'})).$1, 200);
    expect(line(), 0);
    expect((await call('GET', '/api/pharmacy/rx/${r['id']}')).$2['cancelled'], isTrue);
  });

  test('an edit by the Pharmacist waits for Admin; by Admin it is made at once', () async {
    final (_, r) = await call('POST', '/api/pharmacy/rx', body: rx());
    final (c, asked) = await call('PUT', '/api/pharmacy/rx/${r['id']}', body: rx(discount: 1000));
    expect(c, 202);
    expect(asked['change']['details']['totalAfter'], 5500);
    expect((await call('GET', '/api/pharmacy/rx/${r['id']}')).$2['total'], 6500);
    // Another edit by the Pharmacist is refused while it waits; Admin's is made.
    expect((await call('PUT', '/api/pharmacy/rx/${r['id']}', body: rx(discount: 300))).$1, 409);
    final (c2, made) = await call('PUT', '/api/pharmacy/rx/${r['id']}', body: rx(discount: 200), token: s.admin);
    expect((c2, made['total']), (200, 6300));
  });

  test('drugs: added at once, a price change waits for Admin, a name change does not', () async {
    final (c, d) = await call('POST', '/api/pharmacy/drugs', body: {'name': 'Amoxil', 'strength': '500 mg', 'unitPrice': 2000});
    expect(c, 201);
    expect((await call('POST', '/api/pharmacy/drugs', body: {'name': 'amoxil'})).$1, 409);
    expect((await call('PUT', '/api/pharmacy/drugs/${d['id']}', body: {'form': 'Capsule'})).$1, 200);
    final (c2, asked) = await call('PUT', '/api/pharmacy/drugs/${d['id']}', body: {'unitPrice': 2500});
    expect(c2, 202);
    expect((asked['change']['details']['priceBefore'], asked['change']['details']['priceAfter']), (2000, 2500));
    final list = (await call('GET', '/api/pharmacy/drugs')).$2 as List;
    expect((list.single['unitPrice'], list.single['form']), (2000, 'Capsule'));
  });

  test('the pharmacy\'s patients, the lookup, and Accounts → Invoices', () async {
    await call('POST', '/api/pharmacy/rx', body: {...rx(pid: 'IN1', patient: 'Ali Hasan'), 'allergy': 'Penicillin'});
    await call('POST', '/api/pharmacy/rx', body: rx(patient: 'Omar'));
    await call('POST', '/api/pharmacy/rx', body: rx(status: 'rx', patient: 'Omar'));
    final pts = (await call('GET', '/api/pharmacy/patients')).$2 as List;
    final ali = pts.firstWhere((p) => p['pid'] == 'IN1');
    expect((ali['allergy'], ali['alerts'], ali['inHospital']), ('Penicillin', 'Penicillin allergy', true));
    expect(pts.firstWhere((p) => p['patient'] == 'Omar')['count'], 2);
    final look = (await call('GET', '/api/pharmacy/lookup?q=Ali')).$2 as List;
    expect((look.single['pid'], look.single['inHospital']), ('IN1', true));
    final (c, inv) = await call('GET', '/api/accounts/invoices?ptype=pharmacy', token: acc);
    expect(c, 200);
    // Cash sales only (a prescription has no money).
    expect([for (final i in inv['items']) i['patientType']], ['pharmacy', 'pharmacy']);
    expect(inv['totals']['paid'], 13000);
  });

  test('Admin\'s switch turns the pharmacy off', () async {
    expect((await call('PUT', '/api/admin/roles/Pharmacist/access', body: {'pharmacy': false}, token: s.admin)).$1, 200);
    final (c, r) = await call('GET', '/api/pharmacy/drugs');
    expect((c, r['code']), (403, 'feature_off'));
  });
}
