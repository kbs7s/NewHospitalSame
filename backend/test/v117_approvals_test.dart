import 'package:hospital_backend/utils/approvals.dart' show olderApp;
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// 1.17.0: a money change by anyone but Admin waits for Admin's
/// approval — checked at once, made only when Admin approves, refused or
/// "stale" otherwise; the invoice takes no payment while it waits.
void main() {
  late TestServer s;
  late String billing, accountant, insurance;
  setUp(() async {
    s = await TestServer.start();
    billing = await s.makeUser('cashier', 'Billing');
    accountant = await s.makeUser('acc', 'Accountant');
    insurance = await s.makeUser('clerk', 'Insurance');
  });
  tearDown(() => s.close());

  Future<Map<String, dynamic>> ok(dynamic call, [int status = 200]) async {
    final r = await call;
    final body = await s.json(r);
    expect(r.statusCode, status, reason: '$body');
    return (body as Map).cast<String, dynamic>();
  }

  Future<String> code(dynamic call, int status) async {
    final r = await call;
    final body = await s.json(r) as Map;
    expect(r.statusCode, status, reason: '$body');
    return body['code'] as String;
  }

  Future<Map<String, dynamic>> invoice(String pid, {int price = 100000}) =>
      ok(s.call('POST', '/api/billing/invoices', token: billing, body: {
        'pid': pid,
        'items': [
          {'description': 'Consultation', 'qty': 1, 'unitPrice': price}
        ],
      }), 201);

  Map<String, Object?> edit(int price) => {
        'items': [
          {'description': 'Consultation', 'qty': 2, 'unitPrice': price}
        ],
      };

  Future<Map<String, dynamic>> decide(int id, String decision, {int status = 200, String? token}) =>
      ok(s.call('POST', '/api/changes/$id/decide', token: token ?? s.admin, body: {'decision': decision}), status);

  Future<List> changes(String token, {bool all = false}) async =>
      await s.json(await s.call('GET', '/api/changes${all ? '?status=all' : ''}', token: token)) as List;

  test('an invoice edit by Billing waits; Admin sees before and after and approves it', () async {
    await s.addPatient('A1');
    final inv = await invoice('A1');
    final asked = await ok(s.call('PUT', '/api/billing/invoices/${inv['id']}', token: billing, body: edit(150000)), 202);
    expect(asked['approvalPending'], isTrue);
    final change = asked['change'] as Map;
    expect([change['kind'], change['status'], change['requestedBy']], ['invoice_edit', 'pending', 'cashier']);
    expect((change['details'] as Map)['totalBefore'], 100000);
    expect((change['details'] as Map)['totalAfter'], 300000);

    // Nothing changed yet; the invoice says it waits.
    final now = await ok(s.call('GET', '/api/billing/invoices/${inv['id']}', token: billing));
    expect(now['total'], 100000);
    expect(now['changePending'], isTrue);
    expect((now['pendingChange'] as Map)['requestedBy'], 'cashier');
    // No payment and no second change while it waits.
    expect(
        await code(s.call('POST', '/api/billing/invoices/${inv['id']}/payments',
            token: billing, body: {'amount': 1000, 'method': 'cash'}), 409),
        'change_pending');
    expect(await code(s.call('PUT', '/api/billing/invoices/${inv['id']}', token: billing, body: edit(1)), 409),
        'change_pending');

    // Admin hears about it and sees it; Billing sees only their own.
    expect(s.count("SELECT COUNT(*) FROM notifications WHERE username = 'admin' AND type = 'change_pending';"), 1);
    expect(await changes(s.admin), hasLength(1));
    expect(await changes(billing), hasLength(1));
    expect(await changes(accountant), isEmpty);
    expect(await code(s.call('POST', '/api/changes/${change['id']}/decide', token: billing, body: {'decision': 'approve'}), 403),
        'forbidden');

    final done = await decide(change['id'] as int, 'approve');
    expect([done['status'], done['decidedBy']], ['approved', 'admin']);
    final after = await ok(s.call('GET', '/api/billing/invoices/${inv['id']}', token: billing));
    expect(after['total'], 300000);
    expect(after['changePending'], isFalse);
    // Made as the cashier's edit, approved by Admin; the cashier is told.
    final history = [for (final h in after['history'] as List) '${h['action']}·${h['username']}'];
    expect(history, containsAll(['Edited·cashier', 'Change approved·admin', 'Change requested·cashier']));
    expect(s.count("SELECT COUNT(*) FROM notifications WHERE username = 'cashier' AND type = 'change_decided';"), 1);
    expect(await code(s.call('POST', '/api/changes/${change['id']}/decide', token: s.admin, body: {'decision': 'approve'}), 409),
        'change_decided');
  });

  test('a wrong change is refused at once and leaves nothing behind; Admin\'s own change is made', () async {
    await s.addPatient('A2');
    final inv = await invoice('A2');
    expect(
        await code(
            s.call('PUT', '/api/billing/invoices/${inv['id']}',
                token: billing, body: {...edit(100000), 'discount': 1000}),
            400),
        'discount_reason_required');
    expect(s.count('SELECT COUNT(*) FROM change_requests;'), 0);

    // The check made nothing: no price, no number used.
    await ok(s.call('POST', '/api/billing/services', token: billing, body: {'name': 'X-ray', 'price': 25000}), 202);
    expect(s.count("SELECT COUNT(*) FROM billing_services WHERE name = 'X-ray';"), 0);
    final next = await invoice('A2');
    expect(next['number'], 'INV-${DateTime.now().year}-0002');

    final mine = await ok(s.call('PUT', '/api/billing/invoices/${inv['id']}', token: s.admin, body: edit(50000)));
    expect(mine['total'], 100000);
  });

  test('refused: nothing changes; stale: the invoice changed since, so nothing is made', () async {
    await s.addPatient('A3');
    final inv = await invoice('A3');
    final one = await ok(s.call('POST', '/api/billing/invoices/${inv['id']}/cancel',
        token: billing, body: {'reason': 'duplicate'}), 202);
    final refused = await decide((one['change'] as Map)['id'] as int, 'refuse');
    expect(refused['status'], 'refused');
    expect((await ok(s.call('GET', '/api/billing/invoices/${inv['id']}', token: billing)))['status'], 'unpaid');

    final two = await ok(s.call('PUT', '/api/billing/invoices/${inv['id']}', token: billing, body: edit(70000)), 202);
    // Admin changes the invoice meanwhile.
    await ok(s.call('PUT', '/api/billing/invoices/${inv['id']}', token: s.admin, body: edit(90000)));
    expect(await code(s.call('POST', '/api/changes/${(two['change'] as Map)['id']}/decide',
        token: s.admin, body: {'decision': 'approve'}), 409), 'change_stale');
    expect((await ok(s.call('GET', '/api/billing/invoices/${inv['id']}', token: billing)))['total'], 180000);
    final mine = await changes(billing, all: true);
    expect([for (final c in mine) c['status']], ['stale', 'refused']);
  });

  test('prices, a refund and an accounts sheet wait for Admin too', () async {
    // A price change.
    final added = await ok(s.call('POST', '/api/billing/services', token: s.admin, body: {'name': 'ECG', 'price': 10000}), 201);
    final price =
        await ok(s.call('PUT', '/api/billing/services/${added['id']}', token: billing, body: {'price': 12000}), 202);
    expect((price['change'] as Map)['details'], containsPair('priceAfter', 12000));
    await decide((price['change'] as Map)['id'] as int, 'approve');
    expect(s.count('SELECT price FROM billing_services WHERE id = ?;', [added['id']]), 12000);

    // A refund of a deposit.
    await s.addPatient('A4');
    await ok(s.call('POST', '/api/money/patients/A4/deposits', token: billing, body: {'amount': 50000, 'method': 'cash'}),
        201);
    final refund = await ok(
        s.call('POST', '/api/money/patients/A4/refunds', token: billing, body: {'amount': 20000, 'reason': 'Left'}), 202);
    expect(s.count('SELECT COUNT(*) FROM refunds;'), 0);
    await decide((refund['change'] as Map)['id'] as int, 'approve');
    expect(s.count('SELECT COUNT(*) FROM refunds;'), 1);

    // An accounts sheet: made at once, edited with approval.
    final sheet = await ok(
        s.call('POST', '/api/accounts/sheets/supp',
            token: accountant,
            body: {
              'patient': 'P',
              'doc': 'Dr K',
              'date': '2026-10-01',
              'items': [
                {'name': 'Plate', 'price': 100}
              ]
            }),
        201);
    final changed = await ok(
        s.call('PUT', '/api/accounts/sheets/supp/${sheet['number']}',
            token: accountant,
            body: {
              'patient': 'P',
              'doc': 'Dr K',
              'date': '2026-10-01',
              'items': [
                {'name': 'Plate', 'price': 300}
              ]
            }),
        202);
    expect((changed['change'] as Map)['details'], containsPair('totalAfter', 300));
    await decide((changed['change'] as Map)['id'] as int, 'approve');
    final saved = await ok(s.call('GET', '/api/accounts/sheets/supp/${sheet['number']}', token: accountant));
    expect(saved['total'], 300);
    // Admin's roles home counts what waits.
    expect(s.count("SELECT COUNT(*) FROM change_requests WHERE status = 'approved';"), 3);
  });

  Map<String, Object?> kase({num total = 1000, String status = 'تم الرفع', String phone = '07701234567'}) => {
        'date': '2026-10-01',
        'name': 'سجى',
        'phone': phone,
        'doctor': 'لميعة',
        'operation': 'زائدة دودية',
        'status': status,
        'total': total,
        'dirPct': 85,
        'labFee': 100,
      };

  test('insurance: a change of a case\'s amounts or its cancelling waits; a phone fix or the next status is made', () async {
    final c = await ok(s.call('POST', '/api/insurance/cases', token: insurance, body: kase()), 201);
    final n = c['number'];

    // Not money: made at once.
    final fixed = await ok(s.call('PUT', '/api/insurance/cases/$n', token: insurance, body: kase(phone: '07800000000')));
    expect(fixed['phone'], '07800000000');
    final step = await ok(s.call('POST', '/api/insurance/cases/$n/status', token: insurance, body: {'status': 'تم الموافقة'}));
    expect(step['status'], 'تم الموافقة');
    expect(s.count('SELECT COUNT(*) FROM change_requests;'), 0);

    // The amount: waits, with before → after for Admin.
    final asked = await ok(
        s.call('PUT', '/api/insurance/cases/$n', token: insurance, body: kase(total: 2000, status: 'تم الموافقة')), 202);
    final change = asked['change'] as Map;
    expect([change['kind'], change['target']], ['ins_case_edit', 'ins_case:$n']);
    final details = change['details'] as Map;
    expect([details['number'], details['name'], details['totalBefore'], details['totalAfter']], [n, 'سجى', 1000, 2000]);
    expect([details['dirShareBefore'], details['dirShareAfter']], [850, 1700]);
    expect(s.count('SELECT CAST(total AS INTEGER) FROM ins_cases WHERE number = ?;', [n]), 1000);
    final waiting = await ok(s.call('GET', '/api/insurance/cases/$n', token: insurance));
    expect((waiting['pendingChange'] as Map)['requestedBy'], 'clerk');
    // Nothing else while it waits, not even a phone fix or a status step.
    expect(await code(s.call('PUT', '/api/insurance/cases/$n', token: insurance, body: kase(phone: '1')), 409),
        'change_pending');
    expect(await code(s.call('POST', '/api/insurance/cases/$n/status', token: insurance, body: {'status': 'تم الرفع'}), 409),
        'change_pending');
    // Printing it is fine, and doesn't make the request stale.
    await ok(s.call('POST', '/api/insurance/cases/$n/printed', token: insurance));
    await decide(change['id'] as int, 'approve');
    final after = await ok(s.call('GET', '/api/insurance/cases/$n', token: insurance));
    expect([after['total'], after['dirShare'], after['updatedBy'], after.containsKey('pendingChange')],
        [2000, 1700, 'clerk', isFalse]);
    expect(s.count("SELECT COUNT(*) FROM notifications WHERE username = 'clerk' AND type = 'change_decided';"), 1);

    // Cancelling, and taking a cancel back, wait too.
    final cancel = await ok(s.call('POST', '/api/insurance/cases/$n/status', token: insurance, body: {'status': 'ملغاة'}), 202);
    expect((cancel['change'] as Map)['kind'], 'ins_case_cancel');
    expect(((cancel['change'] as Map)['details'] as Map)['statusAfter'], 'ملغاة');
    await decide((cancel['change'] as Map)['id'] as int, 'approve');
    expect((await ok(s.call('GET', '/api/insurance/cases/$n', token: insurance)))['status'], 'ملغاة');
    await ok(s.call('POST', '/api/insurance/cases/$n/status', token: insurance, body: {'status': 'تم الرفع'}), 202);

    // Admin's own changes are made at once.
    final c2 = await ok(s.call('POST', '/api/insurance/cases', token: insurance, body: kase()), 201);
    final mine = await ok(s.call('PUT', '/api/insurance/cases/${c2['number']}', token: s.admin, body: kase(total: 3000)));
    expect(mine['total'], 3000);
  });

  test('insurance: the price list waits; a wrong one is refused at once; stale when changed meanwhile', () async {
    Future<List> catalog(String name, num? total, {String? token, int status = 200}) async {
      final r = await s.call('PUT', '/api/insurance/catalog',
          token: token ?? insurance, body: {'name': name, 'total': total, 'labFee': 20});
      final body = await s.json(r);
      expect(r.statusCode, status, reason: '$body');
      return status == 200 ? body as List : [body];
    }

    await catalog('ختان', 300, token: s.admin);
    // The same price again: nothing to approve.
    await catalog('ختان', 300);
    expect(s.count('SELECT COUNT(*) FROM change_requests;'), 0);
    expect(await code(s.call('PUT', '/api/insurance/catalog', token: insurance, body: {'name': ' '}), 400),
        'ins_fields_required');

    final add = (await catalog('زائدة دودية', 750, status: 202)).single as Map;
    expect(((add['change'] as Map)['details'] as Map), containsPair('totalAfter', 750));
    expect(s.count("SELECT COUNT(*) FROM ins_catalog WHERE name = 'زائدة دودية';"), 0);
    final done = await decide((add['change'] as Map)['id'] as int, 'approve');
    expect(done['result'], isList);
    expect(s.count("SELECT CAST(total AS INTEGER) FROM ins_catalog WHERE name = 'زائدة دودية';"), 750);

    final raise = (await catalog('ختان', 400, status: 202)).single as Map;
    expect(((raise['change'] as Map)['details'] as Map)['totalBefore'], 300);
    expect(await code(s.call('POST', '/api/insurance/catalog/delete', token: insurance, body: {'name': 'ختان'}), 409),
        'change_pending');
    // Admin changes it meanwhile: the request is stale.
    await catalog('ختان', 350, token: s.admin);
    expect(await code(s.call('POST', '/api/changes/${(raise['change'] as Map)['id']}/decide',
        token: s.admin, body: {'decision': 'approve'}), 409), 'change_stale');

    final del = await ok(s.call('POST', '/api/insurance/catalog/delete', token: insurance, body: {'name': 'ختان'}), 202);
    expect(((del['change'] as Map)['details'] as Map)['total'], 350);
    await decide((del['change'] as Map)['id'] as int, 'approve');
    expect(s.count("SELECT COUNT(*) FROM ins_catalog WHERE name = 'ختان';"), 0);
    // Deleting a price that isn't there asks nothing.
    final gone = await s.call('POST', '/api/insurance/catalog/delete', token: insurance, body: {'name': 'ختان'});
    expect(gone.statusCode, 200);
  });

  test('an app before 1.17.0 is told in words: its request is kept and Admin decides', () async {
    await s.addPatient('A5');
    final inv = await invoice('A5');
    final r = await s.call('PUT', '/api/billing/invoices/${inv['id']}', token: billing, body: edit(150000), appVersion: null);
    final body = await s.json(r) as Map;
    expect([r.statusCode, body['code']], [409, 'approval_sent']);
    expect(body['error'], allOf(contains('Admin'), contains('المدير')));
    expect((await changes(s.admin)).single['kind'], 'invoice_edit');
    // Asking again: told it waits, in both languages.
    final again = await s.call('PUT', '/api/billing/invoices/${inv['id']}', token: billing, body: edit(1), appVersion: null);
    final b2 = await s.json(again) as Map;
    expect([again.statusCode, b2['code']], [409, 'change_pending']);
    expect(b2['error'], contains('المدير'));
    // A later app gets the 202.
    final c = await ok(s.call('POST', '/api/insurance/cases', token: insurance, body: kase()), 201);
    await ok(
        s.call('PUT', '/api/insurance/cases/${c['number']}', token: insurance, body: kase(total: 5), appVersion: '1.18.2'),
        202);
  });

  test('which apps count as older than 1.17.0', () {
    bool older(String? v) =>
        olderApp(Request('GET', Uri.parse('http://localhost/'), headers: {if (v != null) 'x-app-version': v}));
    expect([older(null), older('1.16.0'), older('1.9.3'), older('0.20.0')], everyElement(isTrue));
    expect([older('1.17.0'), older('1.17.0+18'), older('1.20.1'), older('2.0.0')], everyElement(isFalse));
  });
}
