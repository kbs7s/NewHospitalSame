import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../models/user.dart';
import 'accounts.dart';
import 'insurance.dart';
import 'money.dart';
import 'notify.dart';
import 'sessions.dart';

/// 1.17.0: every change that touches money — editing or cancelling an
/// invoice, the price list, a refund, an accounts sheet, an insurance
/// case's amounts or its cancelling, the insurance price list — waits
/// for Admin's approval when anyone but Admin makes it.
///
/// The change is first checked exactly as if it were made (inside a
/// savepoint that is then rolled back), so a wrong one is refused at
/// once with its usual message. A right one is kept as a request: Admin
/// sees what it changes (before → after) and approves or refuses it; an
/// approved request is replayed through the same handler, after making
/// sure its target hasn't changed in the meantime (else it is "stale"
/// and has to be asked again). While a request waits, its target takes
/// no other change and an invoice takes no payment.
///
/// The handlers behind these rules must do their work synchronously
/// after reading the body (no file or network I/O): nothing else runs
/// while the check's savepoint is open.
class ChangeRule {
  final String method;
  final RegExp path;
  final String kind;

  /// What the change is about ('invoice:12'), from the path or the
  /// request's body; null = nothing to lock.
  final String? Function(RegExpMatch m, Map body) target;

  /// When set, only a change this says yes to (given the target before
  /// and as it would be after, see [changeSnapshot]) waits for Admin;
  /// any other is made at once.
  final bool Function(Object? before, Object? after)? onlyIf;

  /// Admin is shown the target as it would be after (its snapshot)
  /// rather than the handler's answer.
  final bool afterIsSnapshot;
  const ChangeRule(this.method, this.path, this.kind, this.target, {this.onlyIf, this.afterIsSnapshot = false});
}

final changeRules = [
  ChangeRule('PUT', RegExp(r'^api/billing/invoices/(\d+)$'), 'invoice_edit', (m, b) => 'invoice:${m[1]}'),
  ChangeRule('POST', RegExp(r'^api/billing/invoices/(\d+)/cancel$'), 'invoice_cancel', (m, b) => 'invoice:${m[1]}'),
  ChangeRule('POST', RegExp(r'^api/billing/services$'), 'price_add', (m, b) => null),
  ChangeRule('PUT', RegExp(r'^api/billing/services/(\d+)$'), 'price_edit', (m, b) => 'service:${m[1]}'),
  ChangeRule('POST', RegExp(r'^api/money/patients/([^/]+)/refunds$'), 'refund',
      (m, b) => 'refund:${Uri.decodeComponent(m[1]!)}'),
  ChangeRule('PUT', RegExp(r'^api/accounts/sheets/(\w+)/(\d+)$'), 'sheet_edit', (m, b) => 'sheet:${m[1]}:${m[2]}'),
  // Insurance: a case's amounts or its cancelling (a phone or name fix,
  // or the next step of its status, is made at once), the price list.
  ChangeRule('PUT', RegExp(r'^api/insurance/cases/(\d+)$'), 'ins_case_edit', (m, b) => 'ins_case:${m[1]}',
      onlyIf: (before, after) => _insMoneyChanged(before, after) || _insCancelChanged(before, after),
      afterIsSnapshot: true),
  ChangeRule('POST', RegExp(r'^api/insurance/cases/(\d+)/status$'), 'ins_case_cancel', (m, b) => 'ins_case:${m[1]}',
      onlyIf: _insCancelChanged, afterIsSnapshot: true),
  ChangeRule('PUT', RegExp(r'^api/insurance/catalog$'), 'ins_price', (m, b) => 'ins_price:${'${b['name'] ?? ''}'.trim()}',
      onlyIf: (before, after) =>
          before is! Map || after is! Map || before['total'] != after['total'] || before['lab_fee'] != after['lab_fee'],
      afterIsSnapshot: true),
  ChangeRule('POST', RegExp(r'^api/insurance/catalog/delete$'), 'ins_price_delete',
      (m, b) => 'ins_price:${'${b['name'] ?? ''}'.trim()}',
      onlyIf: (before, after) => before != null, afterIsSnapshot: true),
  // 1.18.0, the pharmacy: editing or cancelling a saved Rx, and a drug's
  // price (its name, form or dosage is changed at once).
  ChangeRule('PUT', RegExp(r'^api/pharmacy/rx/(\d+)$'), 'pharmacy_edit', (m, b) => 'pharmacy_rx:${m[1]}',
      afterIsSnapshot: true),
  ChangeRule('POST', RegExp(r'^api/pharmacy/rx/(\d+)/cancel$'), 'pharmacy_cancel', (m, b) => 'pharmacy_rx:${m[1]}',
      afterIsSnapshot: true),
  // 1.20.0: cancelling a payment request.
  ChangeRule('POST', RegExp(r'^api/charges/(\d+)/cancel$'), 'charge_cancel', (m, b) => 'charge:${m[1]}',
      afterIsSnapshot: true),
  // 1.24.3: a cashier's payment reversal waits for Admin.
  ChangeRule('POST', RegExp(r'^api/billing/payments/(\d+)/reverse$'), 'payment_reverse', (m, b) => 'payment:${m[1]}'),
  ChangeRule('PUT', RegExp(r'^api/pharmacy/drugs/(\d+)$'), 'drug_price', (m, b) => 'pharmacy_drug:${m[1]}',
      onlyIf: (before, after) => before is! Map || after is! Map || before['unit_price'] != after['unit_price'],
      afterIsSnapshot: true),
];

const _insMoney = ['total', 'dir_pct', 'dir_share', 'patient_share', 'lab_fee'];

bool _insMoneyChanged(Object? before, Object? after) =>
    before is! Map || after is! Map || _insMoney.any((k) => before[k] != after[k]);

bool _insCancelChanged(Object? before, Object? after) =>
    (before is Map && before['status'] == insCancelled) != (after is Map && after['status'] == insCancelled);

/// True for an app before 1.17.0: those send no `X-App-Version` and
/// can't read a 202 "waiting for Admin" answer.
bool olderApp(Request request) {
  final v = request.headers['x-app-version'];
  if (v == null) return true;
  final parts = [for (final p in v.split('+').first.split('.')) int.tryParse(p) ?? 0];
  while (parts.length < 3) {
    parts.add(0);
  }
  return parts[0] < 1 || (parts[0] == 1 && parts[1] < 17);
}

/// What an older app is told (in both languages: it shows the server's
/// text for a code it doesn't know).
Response _olderAppAnswer(String code, String english, String arabic) => apiError(409, code, '$arabic / $english');

const _json = {'content-type': 'application/json'};
int _savepointSeq = 0;

(ChangeRule, RegExpMatch)? matchChangeRule(String method, String path) {
  for (final r in changeRules) {
    if (r.method != method) continue;
    final m = r.path.firstMatch(path);
    if (m != null) return (r, m);
  }
  return null;
}

/// The request waiting on [target], if any.
Row? pendingChangeFor(Database db, String target) =>
    db.select("SELECT * FROM change_requests WHERE target = ? AND status = 'pending' LIMIT 1;", [target]).firstOrNull;

/// 409 when [target] already has a request waiting for Admin.
Response? changePendingError(Database db, String target) {
  final p = pendingChangeFor(db, target);
  if (p == null) return null;
  return apiError(409, 'change_pending', 'A change of this is waiting for Admin\'s approval',
      {'by': p['requested_by'], 'id': p['id']});
}

Map<String, Object?> _map(Row r) => {for (final k in r.keys) k: r[k]};

/// The target as it is now: what a request changes, and how Admin's
/// approval knows it is still the same.
Object? changeSnapshot(Database db, String kind, String? target) {
  final parts = target?.split(':') ?? const <String>[];
  switch (kind) {
    case 'invoice_edit' || 'invoice_cancel':
      final id = int.tryParse(parts.elementAtOrNull(1) ?? '');
      final inv = db.select('''
        SELECT i.number, i.pid, i.status, i.subtotal, i.discount, i.discount_status, i.discount_reason, i.total, i.paid,
          i.insurance_share, i.insurance_company_id, i.policy_number, i.notes, i.is_open, i.is_outside,
          COALESCE(i.outside_name, p.p_name) AS patient_name
        FROM invoices i LEFT JOIN patients p ON p.pid = i.pid WHERE i.id = ?;
      ''', [id]).firstOrNull;
      if (inv == null) return null;
      return {
        ..._map(inv),
        'items': [
          for (final r in db.select(
              'SELECT description, qty, unit_price, auto_source FROM invoice_items WHERE invoice_id = ? ORDER BY id;', [id]))
            _map(r),
        ],
      };
    case 'price_edit':
      final row = db.select('SELECT * FROM billing_services WHERE id = ?;', [int.tryParse(parts[1])]).firstOrNull;
      return row == null ? null : _map(row);
    case 'refund':
      final pid = parts.skip(1).join(':');
      final name = db.select('SELECT p_name FROM patients WHERE pid = ?;', [pid]).firstOrNull?['p_name'];
      return {'pid': pid, 'patient_name': name, 'deposit': depositBalance(db, pid)};
    case 'sheet_edit':
      final row = db.select('SELECT kind, number, day, patient, data, updated_at FROM acc_sheets WHERE kind = ? AND number = ?;',
          [parts[1], int.tryParse(parts[2])]).firstOrNull;
      return row == null ? null : _map(row);
    case 'ins_case_edit' || 'ins_case_cancel':
      // Not when it was printed or sent on WhatsApp: those may happen
      // while the request waits.
      final row = db.select('''
        SELECT number, day, health_no, pid, patient, insured, phone, doctor, operation, status,
          total, dir_pct, dir_share, patient_share, lab_fee, notes
        FROM ins_cases WHERE number = ? AND deleted_at IS NULL;
      ''', [int.tryParse(parts.elementAtOrNull(1) ?? '')]).firstOrNull;
      return row == null ? null : _map(row);
    case 'ins_price' || 'ins_price_delete':
      final row = db.select('SELECT name, total, lab_fee FROM ins_catalog WHERE name = ?;', [parts.skip(1).join(':')])
          .firstOrNull;
      return row == null ? null : _map(row);
    case 'pharmacy_edit' || 'pharmacy_cancel':
      final id = int.tryParse(parts.elementAtOrNull(1) ?? '');
      final row = db.select('''
        SELECT number, day, pid, patient, status, subtotal, discount, tax, total, cancelled, cancel_reason
        FROM pharmacy_rx WHERE id = ?;
      ''', [id]).firstOrNull;
      if (row == null) return null;
      return {
        ..._map(row),
        'items': [
          for (final r in db.select(
              'SELECT name AS description, count AS qty, unit_price FROM pharmacy_rx_lines WHERE rx_id = ? ORDER BY id;', [id]))
            _map(r),
        ],
      };
    case 'charge_cancel':
      final row = db.select('''
        SELECT c.id, c.pid, c.department, c.items, c.amount, c.status, p.p_name AS patient_name
        FROM charge_requests c LEFT JOIN patients p ON p.pid = c.pid WHERE c.id = ?;
      ''', [int.tryParse(parts.elementAtOrNull(1) ?? '')]).firstOrNull;
      return row == null ? null : _map(row);
    case 'payment_reverse':
      final row = db.select('''
        SELECT pa.id, pa.amount, pa.method, pa.currency, pa.received_by, i.number, i.pid,
          COALESCE(i.outside_name, p.p_name) AS patient_name,
          (SELECT COUNT(*) FROM payments r WHERE r.reversal_of = pa.id) AS reversed
        FROM payments pa JOIN invoices i ON i.id = pa.invoice_id LEFT JOIN patients p ON p.pid = i.pid WHERE pa.id = ?;
      ''', [int.tryParse(parts.elementAtOrNull(1) ?? '')]).firstOrNull;
      return row == null ? null : _map(row);
    case 'drug_price':
      final row = db.select('SELECT name, strength, unit_price, active FROM pharmacy_drugs WHERE id = ?;',
          [int.tryParse(parts.elementAtOrNull(1) ?? '')]).firstOrNull;
      return row == null ? null : _map(row);
  }
  return null;
}

/// What Admin is shown: the change in a few fields, by kind.
Map<String, Object?> changeDetails(String kind, Map? before, Map? after, Map? body) {
  List<Map<String, Object?>> items(Object? list, String price) => [
        for (final it in (list as List?) ?? const [])
          {'description': (it as Map)['description'], 'qty': it['qty'], 'unitPrice': it[price]},
      ];
  switch (kind) {
    case 'invoice_edit':
      return {
        'number': before?['number'],
        'name': before?['patient_name'],
        'totalBefore': before?['total'],
        'totalAfter': after?['total'],
        'discountBefore': before?['discount'],
        'discountAfter': after?['discount'],
        'itemsBefore': items(before?['items'], 'unit_price'),
        'itemsAfter': items(after?['items'], 'unitPrice'),
      };
    case 'invoice_cancel':
      return {'number': before?['number'], 'name': before?['patient_name'], 'total': before?['total'], 'reason': body?['reason']};
    case 'price_add':
      return {'name': after?['name'], 'priceAfter': after?['price']};
    case 'price_edit':
      return {
        'name': before?['name'],
        'nameAfter': after?['name'],
        'priceBefore': before?['price'],
        'priceAfter': after?['price'],
        'activeBefore': before?['active'] == 1,
        'activeAfter': after?['active'],
      };
    case 'refund':
      return {
        'pid': before?['pid'],
        'name': before?['patient_name'],
        'amount': after?['amount'],
        'method': after?['method'],
        'reason': after?['reason'],
        'deposit': before?['deposit'],
      };
    case 'sheet_edit':
      final data = before?['data'] is String ? jsonDecode(before!['data'] as String) as Map : const {};
      final sheetKind = '${before?['kind'] ?? ''}';
      return {
        'kind': sheetKind,
        'number': before?['number'],
        'patient': after?['patient'] ?? before?['patient'],
        'totalBefore': sheetKind.isEmpty ? null : sheetTotal(sheetKind, data),
        'totalAfter': after?['total'],
      };
    case 'ins_case_edit' || 'ins_case_cancel':
      return {
        'number': before?['number'],
        'name': before?['patient'],
        'statusBefore': before?['status'],
        'statusAfter': after?['status'],
        for (final (col, key) in const [
          ('total', 'total'),
          ('dir_pct', 'dirPct'),
          ('dir_share', 'dirShare'),
          ('patient_share', 'patientShare'),
          ('lab_fee', 'labFee'),
        ]) ...{'${key}Before': before?[col], '${key}After': after?[col]},
      };
    case 'ins_price':
      return {
        'name': after?['name'] ?? before?['name'],
        'totalBefore': before?['total'],
        'totalAfter': after?['total'],
        'labFeeBefore': before?['lab_fee'],
        'labFeeAfter': after?['lab_fee'],
      };
    case 'ins_price_delete':
      return {'name': before?['name'], 'total': before?['total'], 'labFee': before?['lab_fee']};
    case 'pharmacy_edit':
      return {
        'number': before?['number'],
        'name': before?['patient'],
        'totalBefore': before?['total'],
        'totalAfter': after?['total'],
        'discountBefore': before?['discount'],
        'discountAfter': after?['discount'],
        'itemsBefore': items(before?['items'], 'unit_price'),
        'itemsAfter': items(after?['items'], 'unit_price'),
      };
    case 'pharmacy_cancel':
      return {'number': before?['number'], 'name': before?['patient'], 'total': before?['total'], 'reason': body?['reason']};
    case 'charge_cancel':
      return {'name': before?['patient_name'], 'total': before?['amount'], 'department': before?['department'], 'reason': body?['reason']};
    case 'payment_reverse':
      return {
        'number': before?['number'],
        'name': before?['patient_name'],
        'amount': before?['amount'],
        'method': before?['method'],
        'receivedBy': before?['received_by'],
        'reason': body?['reason'],
      };
    case 'drug_price':
      return {
        'name': before?['name'],
        'nameAfter': after?['name'],
        'priceBefore': before?['unit_price'],
        'priceAfter': after?['unit_price'],
      };
  }
  return const {};
}

Map<String, dynamic> changeJson(Row r) {
  Map? decode(Object? s) => s == null ? null : jsonDecode(s as String) as Map?;
  final kind = r['kind'] as String;
  return {
    'id': r['id'],
    'kind': kind,
    'target': r['target'],
    'requestedBy': r['requested_by'],
    'requestedRole': r['requested_role'],
    'requestedAt': r['requested_at'],
    'status': r['status'],
    'decidedBy': r['decided_by'],
    'decidedAt': r['decided_at'],
    'note': r['note'],
    // An object, or a list (the insurance price list's answer).
    'result': r['result'] == null ? null : jsonDecode(r['result'] as String),
    'details': changeDetails(kind, decode(r['before']), decode(r['after']), decode(r['body'])),
  };
}

/// The invoice id of an invoice request ('invoice:12' → 12).
int? changeInvoiceId(String? target) =>
    target != null && target.startsWith('invoice:') ? int.tryParse(target.substring(8)) : null;

/// Lets money changes by anyone but Admin through only as requests for
/// Admin's approval (see [changeRules]). A replay of an approved
/// request carries `approvedBy` in its context and passes.
Middleware approvalGate(Database db) {
  return (Handler inner) {
    return (Request request) async {
      final user = request.context['user'] as AppUser?;
      if (user == null || user.role == 'Admin' || request.context['approvedBy'] != null) return inner(request);
      final found = matchChangeRule(request.method, request.url.path);
      if (found == null) return inner(request);
      final (rule, match) = found;
      final body = await request.readAsString();
      Map bodyMap = const {};
      try {
        final v = body.trim().isEmpty ? null : jsonDecode(body);
        if (v is Map) bodyMap = v;
      } on FormatException catch (_) {}
      final target = rule.target(match, bodyMap);
      if (target != null) {
        final busy = changePendingError(db, target);
        if (busy != null) {
          return olderApp(request)
              ? _olderAppAnswer('change_pending', 'A change of this is already waiting for Admin\'s approval.',
                  'يوجد تعديل على هذا بانتظار موافقة المدير.')
              : busy;
        }
      }
      final before = changeSnapshot(db, rule.kind, target);

      // The check: the change is made, its answer and the target as it
      // would be kept, and undone.
      final savepoint = 'approval_check_${++_savepointSeq}';
      db.execute('SAVEPOINT $savepoint;');
      late Response checked;
      late String answer;
      Object? after;
      try {
        checked = await inner(request.change(body: body));
        answer = await checked.readAsString();
        if (checked.statusCode < 300) after = changeSnapshot(db, rule.kind, target);
      } finally {
        db.execute('ROLLBACK TO $savepoint;');
        db.execute('RELEASE $savepoint;');
      }
      if (checked.statusCode >= 300) {
        return Response(checked.statusCode, body: answer, headers: checked.headers);
      }
      // Nothing here that needs Admin: made as asked.
      if (rule.onlyIf != null && !rule.onlyIf!(before, after)) return inner(request.change(body: body));

      final shown = rule.afterIsSnapshot ? (after == null ? null : jsonEncode(after)) : (answer.isEmpty ? null : answer);
      final row = inTransaction(db, () {
        db.execute('''
          INSERT INTO change_requests (kind, target, method, path, body, before, after, requested_by, requested_role)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        ''', [
          rule.kind, target, request.method, request.url.path, body, before == null ? null : jsonEncode(before),
          shown, user.username, user.role,
        ]);
        final id = db.lastInsertRowId;
        final r = db.select('SELECT * FROM change_requests WHERE id = ?;', [id]).first;
        final details = changeDetails(rule.kind, before as Map?, shown == null ? null : jsonDecode(shown) as Map?,
            bodyMap.isEmpty ? null : bodyMap);
        billingAudit(db, changeInvoiceId(target), 'Change requested', '${rule.kind} · #$id', user.username);
        notifyRoles(db, 'change_pending', actor: user.username, ref: 'change:$id', params: {
          'id': id,
          'kind': rule.kind,
          if (details['number'] != null) 'number': details['number'],
          if (details['name'] != null) 'name': details['name'],
        });
        return r;
      });
      if (olderApp(request)) {
        return _olderAppAnswer('approval_sent', 'Sent to Admin for approval — it takes effect when Admin approves.',
            'أُرسل التعديل إلى المدير للموافقة — يُطبَّق عند موافقته.');
      }
      return Response(202, body: jsonEncode({'approvalPending': true, 'change': changeJson(row)}), headers: _json);
    };
  };
}
