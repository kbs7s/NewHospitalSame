import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/money.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};
const _money = ['Admin', 'Billing'];

/// Every movement of money as one list: what came in (payments, not
/// deposits applied to an invoice, and deposits) and what went out
/// (refunds, doctor payouts, reversals — negative amounts).
const _cashEntries = '''
  SELECT 'payment' AS kind, p.received_by AS user, p.method, p.currency, p.amount AS iqd, p.amount_cur AS cur,
    p.received_at AS at, p.reversal_of FROM payments p WHERE p.method != 'deposit'
  UNION ALL SELECT 'deposit', received_by, method, currency, amount, amount_cur, received_at, NULL FROM deposits
  UNION ALL SELECT 'refund', refunded_by, method, currency, -amount, -amount_cur, refunded_at, NULL FROM refunds
  UNION ALL SELECT 'payout', paid_by, method, 'IQD', -amount, -amount, paid_at, NULL FROM doctor_payouts
''';

/// The billing reports and the Billing dashboard (1.9.0, stage B).
/// Added to the /api/money router. (Doctor dues and payouts were removed
/// in 1.10.0; payouts made before stay in the cash reports.)
///
///   GET  /reports/daily-cash?from=&to=    by day, user, method and currency
///   GET  /reports/income?from=&to=        by service, by the patient's doctor, and outside patients
///   GET  /reports/aging                   patient balances 0-30, 31-60, 61-90, 90+ days
///   GET  /reports/insurers?from=&to=      money owed per insurer
///   GET  /reports/insurers/:id?from=&to=  one insurer's statement
///   GET  /reports/adjustments?from=&to=   discounts, refunds and reversals by user
///   GET  /dashboard                       today's takings, open shifts, money owed, approvals
void addMoneyReportRoutes(Router router, Database db) {
  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, List<String> roles) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  /// from (inclusive) and to (exclusive) as stored UTC text; null = open.
  (String?, String?) range(Request r) {
    String? at(String? v) {
      final t = DateTime.tryParse(v ?? '');
      return t == null ? null : sqliteUtc(t);
    }

    final q = r.url.queryParameters;
    return (at(q['from']), at(q['to']));
  }

  /// ` AND col >= ? AND col < ?` for the range given.
  (String, List<Object?>) rangeSql(String col, (String?, String?) r) => (
        [if (r.$1 != null) ' AND $col >= ?', if (r.$2 != null) ' AND $col < ?'].join(),
        [if (r.$1 != null) r.$1, if (r.$2 != null) r.$2],
      );

  Response ok(Object body) => Response.ok(jsonEncode(body), headers: _json);

  // -------------------------------------------------------------- reports

  router.get('/reports/daily-cash', (Request request) {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final (sql, args) = rangeSql('at', range(request));
    // Grouped by the server PC's local day in Dart (the bundled SQLite
    // has no 'localtime').
    final groups = <String, Map<String, dynamic>>{};
    for (final r in db.select('SELECT * FROM ($_cashEntries) WHERE 1 = 1$sql ORDER BY at;', args)) {
      final t = DateTime.parse('${(r['at'] as String).replaceFirst(' ', 'T')}Z').toLocal();
      final day = '${t.year}-${'${t.month}'.padLeft(2, '0')}-${'${t.day}'.padLeft(2, '0')}';
      final g = groups.putIfAbsent('$day|${r['user']}|${r['method']}|${r['currency']}', () => {
            'day': day,
            'user': r['user'],
            'method': r['method'],
            'currency': r['currency'],
            'count': 0,
            'inIqd': 0,
            'outIqd': 0,
            'netIqd': 0,
            // In the entry's own currency: whole IQD, or USD cents.
            'netCur': 0,
          });
      final iqd = r['iqd'] as int;
      g['count'] += 1;
      g[iqd > 0 ? 'inIqd' : 'outIqd'] += iqd.abs();
      g['netIqd'] += iqd;
      g['netCur'] += r['cur'] as int;
    }
    final out = groups.values.toList()
      ..sort((a, b) => [a['day'], a['user'], a['method'], a['currency']]
          .join('|')
          .compareTo([b['day'], b['user'], b['method'], b['currency']].join('|')));
    return ok({
      'rows': out,
      'inIqd': out.fold<int>(0, (s, r) => s + (r['inIqd'] as int)),
      'outIqd': out.fold<int>(0, (s, r) => s + (r['outIqd'] as int)),
      'netIqd': out.fold<int>(0, (s, r) => s + (r['netIqd'] as int)),
      'netUsdCents': out.where((r) => r['currency'] == 'USD').fold<int>(0, (s, r) => s + (r['netCur'] as int)),
    });
  });

  router.get('/reports/income', (Request request) {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final (sql, args) = rangeSql('i.created_at', range(request));
    const from = '''
      FROM invoice_items it JOIN invoices i ON i.id = it.invoice_id LEFT JOIN billing_services s ON s.id = it.service_id
      WHERE i.status != 'cancelled' AND i.is_open = 0''';
    // Room nights have no price-list item: they are one row (name null).
    final byService = db.select('''
      SELECT CASE WHEN it.auto_source LIKE 'room:%' THEN NULL ELSE COALESCE(s.name, it.description) END AS name,
        COUNT(*) AS n, SUM(it.qty) AS qty, SUM(it.line_total) AS amount
      $from$sql GROUP BY 1 ORDER BY amount DESC, name;
    ''', args);
    // By the patient's own (treating) doctor; outside patients are one row.
    final byDoctor = db.select('''
      SELECT CASE WHEN i.is_outside = 1 THEN NULL ELSE COALESCE(NULLIF(TRIM(pa.doctor_name), ''), '-') END AS doctor,
        i.is_outside, COUNT(DISTINCT i.id) AS n, SUM(it.line_total) AS amount
      $from$sql GROUP BY 1, 2 ORDER BY amount DESC;
    '''.replaceFirst('LEFT JOIN billing_services', 'LEFT JOIN patients pa ON pa.pid = i.pid LEFT JOIN billing_services'),
        args);
    final outside = db.select('''
      SELECT COUNT(*) AS n, COALESCE(SUM(total), 0) AS amount FROM invoices
      WHERE status != 'cancelled' AND is_outside = 1${rangeSql('created_at', range(request)).$1};
    ''', rangeSql('created_at', range(request)).$2).first;
    final (isql, iargs) = rangeSql('created_at', range(request));
    final totals = db.select('''
      SELECT COALESCE(SUM(subtotal), 0) AS gross, COALESCE(SUM(discount), 0) AS discount,
        COALESCE(SUM(total), 0) AS net, COALESCE(SUM(paid), 0) AS paid
      FROM invoices WHERE status != 'cancelled' AND is_open = 0$isql;
    ''', iargs).first;
    return ok({
      'byService': [
        for (final r in byService) {'name': r['name'], 'count': r['n'], 'qty': r['qty'], 'amount': r['amount']}
      ],
      'byDoctor': [
        for (final r in byDoctor)
          {'doctorName': r['doctor'], 'outside': r['is_outside'] == 1, 'count': r['n'], 'amount': r['amount']}
      ],
      'outsideCount': outside['n'],
      'outsideAmount': outside['amount'],
      'gross': totals['gross'],
      'discount': totals['discount'],
      'net': totals['net'],
      'paid': totals['paid'],
    });
  });

  router.get('/reports/aging', (Request request) {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final rows = db.select('''
      SELECT i.pid, COALESCE(i.outside_name, pa.p_name) AS p_name, i.is_outside,
        CAST(julianday('now') - julianday(i.created_at) AS INTEGER) AS days,
        (i.total - i.insurance_share) - (i.paid - COALESCE((SELECT SUM(amount) FROM payments
          WHERE invoice_id = i.id AND payer = 'insurance'), 0)) AS balance
      FROM invoices i LEFT JOIN patients pa ON pa.pid = i.pid
      WHERE i.status IN ('unpaid', 'partial') AND i.is_open = 0;
    ''');
    const buckets = ['d0_30', 'd31_60', 'd61_90', 'd90'];
    String bucket(int d) => d <= 30 ? 'd0_30' : d <= 60 ? 'd31_60' : d <= 90 ? 'd61_90' : 'd90';
    final byPid = <String, Map<String, dynamic>>{};
    for (final r in rows) {
      final balance = r['balance'] as int;
      if (balance <= 0) continue;
      final p = byPid.putIfAbsent(r['pid'] as String,
          () => {
                'pid': r['pid'],
                'patientName': r['p_name'],
                'outside': r['is_outside'] == 1,
                for (final b in buckets) b: 0,
                'total': 0,
              });
      p[bucket(r['days'] as int)] += balance;
      p['total'] += balance;
    }
    final patients = byPid.values.toList()..sort((a, b) => (b['total'] as int).compareTo(a['total'] as int));
    return ok({
      'patients': patients,
      'totals': {
        for (final b in [...buckets, 'total']) b: patients.fold<int>(0, (s, p) => s + (p[b] as int)),
      },
    });
  });

  /// Insured invoices with what the insurer was to pay and has paid.
  List<Row> insuredInvoices((String?, String?) r, {int? insurerId}) {
    final (sql, args) = rangeSql('i.created_at', r);
    return db.select('''
      SELECT i.id, i.number, i.pid, COALESCE(i.outside_name, pa.p_name) AS p_name, i.policy_number, i.created_at, i.total, i.insurance_share,
        i.insurance_company_id, ic.name AS insurer,
        COALESCE((SELECT SUM(amount) FROM payments WHERE invoice_id = i.id AND payer = 'insurance'), 0) AS ins_paid
      FROM invoices i JOIN insurance_companies ic ON ic.id = i.insurance_company_id
        LEFT JOIN patients pa ON pa.pid = i.pid
      WHERE i.status != 'cancelled' AND i.insurance_share > 0${insurerId == null ? '' : ' AND ic.id = ?'}$sql
      ORDER BY i.created_at, i.id;
    ''', [if (insurerId != null) insurerId, ...args]);
  }

  router.get('/reports/insurers', (Request request) {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final groups = <int, Map<String, dynamic>>{};
    for (final r in insuredInvoices(range(request))) {
      final g = groups.putIfAbsent(r['insurance_company_id'] as int,
          () => {'id': r['insurance_company_id'], 'name': r['insurer'], 'invoices': 0, 'share': 0, 'paid': 0, 'owed': 0});
      g['invoices'] += 1;
      g['share'] += r['insurance_share'] as int;
      g['paid'] += r['ins_paid'] as int;
      g['owed'] += (r['insurance_share'] as int) - (r['ins_paid'] as int);
    }
    final list = groups.values.toList()..sort((a, b) => (b['owed'] as int).compareTo(a['owed'] as int));
    return ok({'insurers': list, 'owed': list.fold<int>(0, (s, g) => s + (g['owed'] as int))});
  });

  router.get('/reports/insurers/<id>', (Request request, String id) {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final ins = db.select('SELECT id, name FROM insurance_companies WHERE id = ?;', [int.tryParse(id)]);
    if (ins.isEmpty) return notFound('Insurer not found', code: 'insurer_not_found');
    final invoices = [
      for (final r in insuredInvoices(range(request), insurerId: ins.first['id'] as int))
        {
          'invoiceId': r['id'],
          'number': r['number'],
          'pid': r['pid'],
          'patientName': r['p_name'],
          'policyNumber': r['policy_number'],
          'createdAt': r['created_at'],
          'total': r['total'],
          'share': r['insurance_share'],
          'paid': r['ins_paid'],
          'balance': (r['insurance_share'] as int) - (r['ins_paid'] as int),
        }
    ];
    int sum(String k) => invoices.fold<int>(0, (s, i) => s + (i[k] as int));
    return ok({
      'id': ins.first['id'],
      'name': ins.first['name'],
      'invoices': invoices,
      'share': sum('share'),
      'paid': sum('paid'),
      'balance': sum('balance'),
    });
  });

  router.get('/reports/adjustments', (Request request) {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final r = range(request);
    final (dsql, dargs) = rangeSql('created_at', r);
    final (rsql, rargs) = rangeSql('refunded_at', r);
    final (vsql, vargs) = rangeSql('p.received_at', r);
    final rows = <Map<String, dynamic>>[
      for (final d in db.select('''
        SELECT number, pid, discount, discount_reason, discount_status, created_by, created_at FROM invoices
        WHERE discount > 0 AND status != 'cancelled'$dsql;
      ''', dargs))
        {
          'kind': 'discount',
          'at': d['created_at'],
          'user': d['created_by'],
          'ref': d['number'],
          'pid': d['pid'],
          'amount': d['discount'],
          'reason': d['discount_reason'],
          'status': d['discount_status'],
        },
      for (final f in db.select('SELECT * FROM refunds WHERE 1 = 1$rsql;', rargs))
        {
          'kind': 'refund',
          'at': f['refunded_at'],
          'user': f['refunded_by'],
          'ref': f['number'],
          'pid': f['pid'],
          'amount': f['amount'],
          'reason': f['reason'],
        },
      for (final v in db.select('''
        SELECT p.*, i.number, i.pid FROM payments p JOIN invoices i ON i.id = p.invoice_id
        WHERE p.reversal_of IS NOT NULL$vsql;
      ''', vargs))
        {
          'kind': 'reversal',
          'at': v['received_at'],
          'user': v['received_by'],
          'ref': v['number'],
          'pid': v['pid'],
          'amount': -(v['amount'] as int),
          'reason': v['reason'],
        },
    ]..sort((a, b) => (a['at'] as String).compareTo(b['at'] as String));
    final byUser = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final u = byUser.putIfAbsent(
          row['user'] as String, () => {'user': row['user'], 'discount': 0, 'refund': 0, 'reversal': 0, 'count': 0});
      u[row['kind'] as String] += row['amount'] as int;
      u['count'] += 1;
    }
    return ok({'rows': rows, 'byUser': byUser.values.toList()..sort((a, b) => '${a['user']}'.compareTo('${b['user']}'))});
  });

  // ------------------------------------------------------------ dashboard

  router.get('/dashboard', (Request request) {
    final denied = allow(request, _money);
    if (denied != null) return denied;
    final now = DateTime.now();
    final dayStart = DateTime(now.year, now.month, now.day); // the server PC's local day
    final today = db.select('''
      SELECT currency, SUM(CASE WHEN iqd > 0 THEN iqd ELSE 0 END) AS in_iqd,
        SUM(CASE WHEN iqd < 0 THEN -iqd ELSE 0 END) AS out_iqd, SUM(cur) AS net_cur
      FROM ($_cashEntries) WHERE at >= ? AND at < ? GROUP BY currency;
    ''', [sqliteUtc(dayStart), sqliteUtc(dayStart.add(const Duration(days: 1)))]);
    int col(String c) => today.fold<int>(0, (s, r) => s + (r[c] as int));
    final usd = today.where((r) => r['currency'] == 'USD');
    final owed = db.select('''
      SELECT COALESCE(SUM((i.total - i.insurance_share) - (i.paid - ins.p)), 0) AS patients,
        COALESCE(SUM(i.insurance_share - ins.p), 0) AS insurers
      FROM invoices i JOIN (SELECT id, COALESCE((SELECT SUM(amount) FROM payments
        WHERE invoice_id = invoices.id AND payer = 'insurance'), 0) AS p FROM invoices) ins ON ins.id = i.id
      WHERE i.status IN ('unpaid', 'partial') AND i.is_open = 0;
    ''').first;
    final open = db.select('''
      SELECT COUNT(*) AS n, COALESCE(SUM(total), 0) AS amount FROM invoices WHERE is_open = 1 AND status != 'cancelled';
    ''').first;
    final deposits = db.select('''
      SELECT (SELECT COALESCE(SUM(amount), 0) FROM deposits) - (SELECT COALESCE(SUM(amount), 0) FROM refunds)
        - (SELECT COALESCE(SUM(amount), 0) FROM payments WHERE method = 'deposit') AS held;
    ''').first['held'] as int;
    return ok({
      'todayInIqd': col('in_iqd'),
      'todayOutIqd': col('out_iqd'),
      'todayUsdCents': usd.fold<int>(0, (s, r) => s + (r['net_cur'] as int)),
      'openShifts': [
        for (final s in db.select('SELECT * FROM cash_shifts WHERE closed_at IS NULL ORDER BY opened_at;'))
          () {
            final e = expectedCash(db, s['id'] as int);
            return {
              'id': s['id'],
              'username': s['username'],
              'openedAt': s['opened_at'],
              'expectedIqd': e.iqd,
              'expectedUsdCents': e.usdCents,
            };
          }(),
      ],
      'owedByPatients': owed['patients'],
      'owedByInsurers': owed['insurers'],
      'openStays': open['n'],
      'openStaysAmount': open['amount'],
      'depositsHeld': deposits,
      'awaitingApprovals': db.select('''
        SELECT COUNT(*) AS n FROM invoices WHERE discount_status = 'pending' AND status != 'cancelled';
      ''').first['n'],
    });
  });
}
