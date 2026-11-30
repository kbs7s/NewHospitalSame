import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/approvals.dart';
import '../utils/money.dart';
import '../utils/sessions.dart';
import 'money_report_routes.dart';
import '../utils/notify.dart';

const _json = {'content-type': 'application/json'};

/// Who handles money. Reception may only take deposits and see the
/// patient's account.
const _money = ['Admin', 'Billing'];
const _desk = ['Admin', 'Billing', 'Reception'];

/// The patient account during a stay, deposits and refunds, discharge
/// clearance, cashier shifts and the billing settings (1.9.0).
///
///   GET  /api/money/patients/:pid/account          (Reception, Billing, Admin)
///   POST /api/money/patients/:pid/deposits         { amount, currency, method, note? }  (Reception, Billing, Admin)
///   POST /api/money/patients/:pid/apply-deposit    { invoiceId, amount }   (Billing, Admin)
///   POST /api/money/patients/:pid/refunds          { amount, currency, method, reason }  (Billing, Admin)
///   POST /api/money/patients/:pid/finalize         make the stay invoice final  (Billing, Admin)
///   POST /api/money/patients/:pid/discharge-approval { reason }  (Billing, Admin)
///   GET  /api/money/patients/:pid/clearance        براءة ذمة: does the patient owe anything?
///   GET  /api/money/shifts/current                 my open shift and its expected cash
///   POST /api/money/shifts/close                   { countedIqd, countedUsd?, note? }
///   GET  /api/money/shifts?from=&to=&user=         Admin: everyone's; others: their own
///   GET  /api/money/shifts/:id                     one shift with its entries
///   GET  /api/money/settings                       usdRate, discountLimitPct, blockDischarge
///   PUT  /api/money/settings                       (Admin)
///   …and the doctor dues, reports and dashboard in money_report_routes.dart.
Router moneyRoutes(AppDatabase appDb) {
  final db = appDb.db;
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, List<String> roles) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  Row? patient(String pid) {
    final rows = db.select('SELECT pid, p_name, doctor_name, hidden, discharged FROM patients WHERE pid = ?;', [pid]);
    return rows.isEmpty || rows.first['hidden'] == 1 ? null : rows.first;
  }

  Map<String, dynamic> cashJson(Row r) => {
        'currency': r['currency'],
        'amountCur': r['amount_cur'],
        'rate': r['rate'],
      };

  Map<String, dynamic> depositJson(Row r) => {
        'id': r['id'],
        'number': r['number'],
        'pid': r['pid'],
        'amount': r['amount'],
        ...cashJson(r),
        'method': r['method'],
        'note': r['note'],
        'receivedBy': r['received_by'],
        'receivedAt': r['received_at'],
      };

  Map<String, dynamic> refundJson(Row r) => {
        'id': r['id'],
        'number': r['number'],
        'pid': r['pid'],
        'amount': r['amount'],
        ...cashJson(r),
        'method': r['method'],
        'reason': r['reason'],
        'refundedBy': r['refunded_by'],
        'refundedAt': r['refunded_at'],
      };

  Map<String, dynamic> account(String pid, Row p) {
    final m = patientMoney(db, pid);
    final invoices = db.select('''
      SELECT i.*, (SELECT COALESCE(SUM(amount), 0) FROM payments WHERE invoice_id = i.id AND payer = 'insurance')
        AS insurance_paid FROM invoices i WHERE i.pid = ? AND i.status != 'cancelled' ORDER BY i.created_at, i.id;
    ''', [pid]);
    final openId = openStayInvoice(db, pid);
    final openLines = openId == null
        ? const <Map<String, dynamic>>[]
        : [
            for (final r in db.select('SELECT * FROM invoice_items WHERE invoice_id = ? ORDER BY id;', [openId]))
              {
                'id': r['id'],
                'description': r['description'],
                'qty': r['qty'],
                'unitPrice': r['unit_price'],
                'lineTotal': r['line_total'],
                'auto': r['auto_source'] != null,
              }
          ];
    return {
      'pid': pid,
      'patientName': p['p_name'],
      'doctorName': p['doctor_name'],
      'discharged': p['discharged'] == 1,
      'invoices': [
        for (final i in invoices)
          {
            'id': i['id'],
            'number': i['number'],
            'total': i['total'],
            'paid': i['paid'],
            'patientBalance': ((i['total'] as int) - (i['insurance_share'] as int)) -
                ((i['paid'] as int) - (i['insurance_paid'] as int)),
            'insuranceBalance': (i['insurance_share'] as int) - (i['insurance_paid'] as int),
            'status': i['status'],
            'isOpen': i['is_open'] == 1,
            'discountStatus': i['discount_status'],
            'createdAt': i['created_at'],
          }
      ],
      'openInvoiceId': openId,
      'openLines': openLines,
      'deposits': [for (final r in db.select('SELECT * FROM deposits WHERE pid = ? ORDER BY id;', [pid])) depositJson(r)],
      'refunds': [for (final r in db.select('SELECT * FROM refunds WHERE pid = ? ORDER BY id;', [pid])) refundJson(r)],
      'charges': invoices.fold<int>(0, (s, i) => s + (i['total'] as int)),
      'paid': invoices.fold<int>(0, (s, i) => s + (i['paid'] as int)),
      'owed': m.owed,
      'insuranceOwed': m.insuranceOwed,
      'depositBalance': m.deposit,
      // > 0: still owes after the deposit; < 0: money left to refund or apply.
      'net': m.net,
    };
  }

  router.get('/patients/<pid>/account', (Request request, String pid) {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final p = patient(pid);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    syncStayCharges(db, pid, username: userOf(request)!.username);
    return Response.ok(jsonEncode(account(pid, p)), headers: _json);
  });

  // ------------------------------------------------------------ deposits

  router.post('/patients/<pid>/deposits', (Request request, String pid) async {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final p = patient(pid);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final method = body['method'] as String? ?? 'cash';
    if (!AppDatabase.paymentMethods.contains(method)) return badRequest('Method must be cash, card or transfer');
    late Cash cash;
    final err = readCash(db, body, (c) => cash = c);
    if (err != null) return badRequest(err.$2, code: err.$1);
    final id = inTransaction(db, () {
      final shift = openShiftFor(db, user.username);
      final number = nextMoneyNumber(db, 'DEP');
      db.execute('''
        INSERT INTO deposits (number, pid, amount, currency, amount_cur, rate, method, note, received_by, shift_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [number, pid, cash.iqd, cash.currency, cash.amountCur, cash.rate, method, (body['note'] as String?)?.trim(),
        user.username, shift]);
      final id = db.lastInsertRowId;
      billingAudit(db, null, 'Deposit', '$number · $pid · ${cash.iqd} ($method, ${cash.currency})', user.username);
      return id;
    });
    return Response(201,
        body: jsonEncode(depositJson(db.select('SELECT * FROM deposits WHERE id = ?;', [id]).first)), headers: _json);
  });

  router.post('/patients/<pid>/apply-deposit', (Request request, String pid) async {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final p = patient(pid);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final amount = body['amount'];
    final rows = db.select('''
      SELECT i.*, (SELECT COALESCE(SUM(amount), 0) FROM payments WHERE invoice_id = i.id AND payer = 'insurance') AS ins_paid
      FROM invoices i WHERE i.id = ? AND i.pid = ?;
    ''', [body['invoiceId'], pid]);
    if (rows.isEmpty) return notFound('Invoice not found', code: 'invoice_not_found');
    final inv = rows.first;
    if (inv['status'] == 'cancelled') return badRequest('This invoice is cancelled', code: 'invoice_cancelled');
    if (inv['is_open'] == 1) return apiError(409, 'invoice_open', 'The stay invoice is still open — finalize it first');
    if (inv['discount_status'] == 'pending') {
      return apiError(409, 'discount_pending', 'The discount is waiting for Admin\'s approval');
    }
    final busy = changePendingError(db, 'invoice:${inv['id']}');
    if (busy != null) return busy;
    final balance = ((inv['total'] as int) - (inv['insurance_share'] as int)) - ((inv['paid'] as int) - (inv['ins_paid'] as int));
    final available = depositBalance(db, pid);
    if (amount is! int || amount <= 0) return badRequest('Amount must be a whole number > 0', code: 'invalid_amount');
    if (amount > available) {
      return badRequest('Only $available is left on deposit', code: 'deposit_too_low', params: {'available': available});
    }
    if (amount > balance) {
      return badRequest('Amount is more than the balance ($balance)',
          code: 'amount_over_balance', params: {'balance': balance, 'payer': 'patient'});
    }
    final owedBefore = patientMoney(db, pid).owed;
    inTransaction(db, () {
      db.execute('''
        INSERT INTO payments (invoice_id, amount, method, payer, note, received_by, currency, amount_cur)
        VALUES (?, ?, 'deposit', 'patient', ?, ?, 'IQD', ?);
      ''', [inv['id'], amount, 'Deposit applied', user.username, amount]);
      recalcInvoice(db, inv['id'] as int);
      billingAudit(db, inv['id'] as int, 'Deposit applied', '$amount', user.username);
      if (owedBefore > 0 && patientMoney(db, pid).owed <= 0) {
        notifyRoles(db, 'patient_cleared', actor: user.username, pid: pid);
      }
    });
    return Response.ok(jsonEncode(account(pid, p)), headers: _json);
  });

  router.post('/patients/<pid>/refunds', (Request request, String pid) async {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final p = patient(pid);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final method = body['method'] as String? ?? 'cash';
    final reason = (body['reason'] as String? ?? '').trim();
    if (!AppDatabase.paymentMethods.contains(method)) return badRequest('Method must be cash, card or transfer');
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');
    late Cash cash;
    final err = readCash(db, body, (c) => cash = c);
    if (err != null) return badRequest(err.$2, code: err.$1);
    final available = depositBalance(db, pid);
    if (cash.iqd > available) {
      return badRequest('Only $available is left on deposit', code: 'deposit_too_low', params: {'available': available});
    }
    // 1.24.2: only what the patient does not owe goes back. Before, the
    // whole deposit could be refunded while invoices were still unpaid
    // (found in the pre-handover test: the patient left owing).
    syncStayCharges(db, pid, username: user.username);
    final m = patientMoney(db, pid);
    final credit = m.deposit - (m.owed > 0 ? m.owed : 0);
    if (cash.iqd > credit) {
      return badRequest('The patient still owes ${m.owed}: only ${credit < 0 ? 0 : credit} can be refunded',
          code: 'refund_over_credit', params: {'available': credit < 0 ? 0 : credit, 'owed': m.owed});
    }
    final id = inTransaction(db, () {
      final shift = openShiftFor(db, user.username);
      final number = nextMoneyNumber(db, 'RFD');
      db.execute('''
        INSERT INTO refunds (number, pid, amount, currency, amount_cur, rate, method, reason, refunded_by, shift_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [number, pid, cash.iqd, cash.currency, cash.amountCur, cash.rate, method, reason, user.username, shift]);
      final id = db.lastInsertRowId;
      billingAudit(db, null, 'Refund', '$number · $pid · ${cash.iqd} ($method, ${cash.currency}) · $reason', user.username);
      return id;
    });
    return Response(201,
        body: jsonEncode(refundJson(db.select('SELECT * FROM refunds WHERE id = ?;', [id]).first)), headers: _json);
  });

  router.post('/patients/<pid>/finalize', (Request request, String pid) {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final p = patient(pid);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final id = inTransaction(db, () => finalizeStay(db, pid, userOf(request)!.username));
    if (id == null) return badRequest('There is no open stay invoice', code: 'no_open_invoice');
    return Response.ok(jsonEncode(account(pid, p)), headers: _json);
  });

  // ---------------------------------------------------- discharge clearance

  router.post('/patients/<pid>/discharge-approval', (Request request, String pid) async {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final p = patient(pid);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final reason = (body['reason'] as String? ?? '').trim();
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');
    syncStayCharges(db, pid, username: user.username);
    final owed = patientMoney(db, pid).net;
    inTransaction(db, () {
      db.execute('INSERT INTO discharge_approvals (pid, owed, reason, approved_by) VALUES (?, ?, ?, ?);',
          [pid, owed, reason, user.username]);
      billingAudit(db, null, 'Discharge approved with balance', '$pid · $owed · $reason', user.username);
      notifyRoles(db, 'discharge_approved', actor: user.username, pid: pid, params: {'owed': owed});
    });
    return Response.ok(jsonEncode({'pid': pid, 'owed': owed, 'approved': true}), headers: _json);
  });

  router.get('/patients/<pid>/clearance', (Request request, String pid) {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final p = patient(pid);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    syncStayCharges(db, pid, username: userOf(request)!.username);
    final m = patientMoney(db, pid);
    return Response.ok(
        jsonEncode({
          'pid': pid,
          'patientName': p['p_name'],
          'doctorName': p['doctor_name'],
          'owed': m.owed,
          'depositBalance': m.deposit,
          'net': m.net,
          'insuranceOwed': m.insuranceOwed,
          // Cleared when the patient's own share is settled (insurers'
          // balances don't count).
          'cleared': m.net <= 0,
          'checkedAt': sqliteUtc(DateTime.now()),
          'checkedBy': userOf(request)!.username,
        }),
        headers: _json);
  });

  // ---------------------------------------------------------------- shifts

  Map<String, dynamic> shiftJson(Row r) {
    final expected = r['closed_at'] == null
        ? expectedCash(db, r['id'] as int)
        : (iqd: r['expected_iqd'] as int? ?? 0, usdCents: r['expected_usd'] as int? ?? 0);
    int? diff(String counted, int exp) => r[counted] == null ? null : (r[counted] as int) - exp;
    return {
      'id': r['id'],
      'username': r['username'],
      'openedAt': r['opened_at'],
      'closedAt': r['closed_at'],
      'expectedIqd': expected.iqd,
      'expectedUsdCents': expected.usdCents,
      'countedIqd': r['counted_iqd'],
      'countedUsdCents': r['counted_usd'],
      'differenceIqd': diff('counted_iqd', expected.iqd),
      'differenceUsdCents': diff('counted_usd', expected.usdCents),
      'note': r['note'],
    };
  }

  /// Every money entry of a shift, for its report.
  List<Map<String, dynamic>> shiftEntries(int id) => [
        for (final r in db.select('''
          SELECT 'payment' AS kind, p.id, i.number AS ref, i.pid, p.amount, p.currency, p.amount_cur, p.method,
            p.received_at AS at, p.reversal_of FROM payments p JOIN invoices i ON i.id = p.invoice_id WHERE p.shift_id = ?
          UNION ALL SELECT 'deposit', id, number, pid, amount, currency, amount_cur, method, received_at, NULL
            FROM deposits WHERE shift_id = ?
          UNION ALL SELECT 'refund', id, number, pid, -amount, currency, -amount_cur, method, refunded_at, NULL
            FROM refunds WHERE shift_id = ?
          UNION ALL SELECT 'payout', id, number, doctor_name, -amount, 'IQD', -amount, method, paid_at, NULL
            FROM doctor_payouts WHERE shift_id = ?
          ORDER BY at, id;
        ''', [id, id, id, id]))
          {
            'kind': r['reversal_of'] != null ? 'reversal' : r['kind'],
            'ref': r['ref'],
            'pid': r['pid'],
            'amount': r['amount'],
            'currency': r['currency'],
            'amountCur': r['amount_cur'],
            'method': r['method'],
            'at': r['at'],
          }
      ];

  router.get('/shifts/current', (Request request) {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM cash_shifts WHERE username = ? AND closed_at IS NULL ORDER BY id LIMIT 1;',
        [userOf(request)!.username]);
    if (rows.isEmpty) return Response.ok(jsonEncode({'shift': null}), headers: _json);
    return Response.ok(
        jsonEncode({'shift': shiftJson(rows.first), 'entries': shiftEntries(rows.first['id'] as int)}),
        headers: _json);
  });

  router.post('/shifts/close', (Request request) async {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final rows =
        db.select('SELECT * FROM cash_shifts WHERE username = ? AND closed_at IS NULL ORDER BY id LIMIT 1;', [user.username]);
    if (rows.isEmpty) return badRequest('You have no open shift', code: 'no_open_shift');
    final body = jsonDecode(await request.readAsString()) as Map;
    final countedIqd = body['countedIqd'];
    final countedUsd = body['countedUsd'] ?? 0; // dollars, up to 2 decimals
    if (countedIqd is! int || countedIqd < 0 || countedIqd > maxMoney) {
      return badRequest('Enter the counted IQD as a whole number', code: 'invalid_amount');
    }
    if (countedUsd is! num || countedUsd < 0 || countedUsd > maxMoney / 10000) {
      return badRequest('Enter the counted USD', code: 'invalid_amount');
    }
    final id = rows.first['id'] as int;
    final expected = expectedCash(db, id);
    inTransaction(db, () {
      db.execute('''
        UPDATE cash_shifts SET closed_at = datetime('now'), expected_iqd = ?, expected_usd = ?, counted_iqd = ?,
          counted_usd = ?, note = ? WHERE id = ? AND closed_at IS NULL;
      ''', [expected.iqd, expected.usdCents, countedIqd, (countedUsd * 100).round(), (body['note'] as String?)?.trim(), id]);
      billingAudit(db, null, 'Shift closed',
          '#$id · IQD ${countedIqd - expected.iqd} · USD ${((countedUsd * 100).round() - expected.usdCents) / 100}',
          user.username);
    });
    final r = db.select('SELECT * FROM cash_shifts WHERE id = ?;', [id]).first;
    return Response.ok(jsonEncode({'shift': shiftJson(r), 'entries': shiftEntries(id)}), headers: _json);
  });

  router.get('/shifts', (Request request) {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    if (user.role != 'Admin') {
      where.add('username = ?');
      args.add(user.username);
    } else if (q['user']?.isNotEmpty ?? false) {
      where.add('username = ?');
      args.add(q['user']);
    }
    for (final (param, op) in [('from', '>='), ('to', '<')]) {
      final t = DateTime.tryParse(q[param] ?? '');
      if (t != null) {
        where.add('opened_at $op ?');
        args.add(sqliteUtc(t));
      }
    }
    final rows = db.select(
        'SELECT * FROM cash_shifts ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'} ORDER BY opened_at DESC, id DESC LIMIT 200;',
        args);
    return Response.ok(jsonEncode([for (final r in rows) shiftJson(r)]), headers: _json);
  });

  router.get('/shifts/<id>', (Request request, String id) {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final rows = db.select('SELECT * FROM cash_shifts WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty || (user.role != 'Admin' && rows.first['username'] != user.username)) {
      return notFound('Shift not found', code: 'shift_not_found');
    }
    return Response.ok(
        jsonEncode({'shift': shiftJson(rows.first), 'entries': shiftEntries(rows.first['id'] as int)}),
        headers: _json);
  });

  // -------------------------------------------------------------- settings

  Map<String, dynamic> settings() => {
        'usdRate': usdRate(db),
        'discountLimitPct': discountLimitPct(db),
        'blockDischarge': blockDischarge(db),
      };

  router.get('/settings', (Request request) {
    final denied = allow(request, _desk);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final rate = body['usdRate'], pct = body['discountLimitPct'], block = body['blockDischarge'];
    if (rate != null && (rate is! int || rate < 0 || rate > 1000000)) {
      return badRequest('The USD rate must be a whole number of IQD', code: 'invalid_amount');
    }
    if (pct != null && (pct is! int || pct < 0 || pct > 100)) {
      return badRequest('The discount limit must be 0–100%', code: 'invalid_input');
    }
    if (block != null && block is! bool) return badRequest('blockDischarge must be true or false');
    final user = userOf(request)!.username;
    inTransaction(db, () {
      if (rate is int) putMoneySetting(db, 'usd_rate', '$rate');
      if (pct is int) putMoneySetting(db, 'discount_limit_pct', '$pct');
      if (block is bool) putMoneySetting(db, 'block_discharge', block ? '1' : '0');
      billingAudit(db, null, 'Billing settings', jsonEncode(body), user);
    });
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  addMoneyReportRoutes(router, db);
  return router;
}
