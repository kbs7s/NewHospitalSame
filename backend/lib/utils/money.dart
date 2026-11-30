import 'package:sqlite3/sqlite3.dart';
import '../db.dart';

/// Shared money rules (1.9.0): settings, numbering, currency, cashier
/// shifts, a patient's balance after deposits, and the stay invoice that
/// collects charges automatically while a patient is in hospital.
///
/// Amounts are whole IQD. USD is taken as cents (2 decimals) and kept
/// with the rate used, plus its IQD value, which is what every balance
/// and report adds up.

/// Largest amount accepted anywhere.
const maxMoney = 1000000000000;

String? _setting(Database db, String key) {
  final rows = db.select('SELECT value FROM app_settings WHERE key = ?;', [key]);
  return rows.isEmpty ? null : rows.first['value'] as String?;
}

void putMoneySetting(Database db, String key, String value) => db.execute(
    'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
    [key, value]);

/// IQD per 1 USD (Admin sets it); 0 = not set, so USD is refused.
int usdRate(Database db) => int.tryParse(_setting(db, 'usd_rate') ?? '') ?? 0;

/// Largest discount Billing may give without Admin, as % of the subtotal.
int discountLimitPct(Database db) => int.tryParse(_setting(db, 'discount_limit_pct') ?? '') ?? 10;

/// Block discharging a patient who still owes money (on by default).
bool blockDischarge(Database db) => _setting(db, 'block_discharge') != '0';

void billingAudit(Database db, int? invoiceId, String action, String? details, String username) => db.execute(
    'INSERT INTO billing_audit (invoice_id, action, details, username) VALUES (?, ?, ?, ?);',
    [invoiceId, action, details, username]);

/// `PREFIX-<year>-0001`, numbered per calendar year, never reused
/// (INV invoices, DEP deposits, RFD refunds, DPO doctor payouts).
String nextMoneyNumber(Database db, String prefix) {
  final year = DateTime.now().year;
  final key = prefix == 'INV' ? 'invoice_seq_$year' : '${prefix.toLowerCase()}_seq_$year';
  final next = (int.tryParse(_setting(db, key) ?? '') ?? 0) + 1;
  putMoneySetting(db, key, '$next');
  return '$prefix-$year-${next.toString().padLeft(4, '0')}';
}

/// Money handed over: [currency] and [amountCur] (IQD, or USD cents),
/// the [rate] used and the [iqd] value.
class Cash {
  final String currency;
  final int amountCur;
  final int? rate;
  final int iqd;
  const Cash(this.currency, this.amountCur, this.rate, this.iqd);
}

/// Reads `{ amount, currency }` from a request body. IQD amounts are
/// whole numbers; USD may have 2 decimals. Returns (error code, message)
/// or the money.
(String, String)? readCash(Database db, Map body, void Function(Cash) out) {
  final currency = (body['currency'] as String?) ?? 'IQD';
  final raw = body['amount'];
  if (!AppDatabase.currencies.contains(currency)) return ('invalid_input', 'Currency must be IQD or USD');
  if (currency == 'IQD') {
    if (raw is! int || raw <= 0 || raw > maxMoney) return ('invalid_amount', 'Amount must be a whole number > 0');
    out(Cash('IQD', raw, null, raw));
    return null;
  }
  if (raw is! num || raw <= 0 || raw > maxMoney / 10000) return ('invalid_amount', 'Amount must be > 0');
  final cents = (raw * 100).round();
  if ((raw * 100 - cents).abs() > 0.000001) return ('invalid_amount', 'USD amounts have at most 2 decimals');
  final rate = usdRate(db);
  if (rate <= 0) return ('usd_rate_missing', 'Set the USD rate first (Admin → Billing settings)');
  out(Cash('USD', cents, rate, (cents * rate / 100).round()));
  return null;
}

/// The user's open cashier shift, opened now if they have none: every
/// payment, deposit and refund they take belongs to it.
int openShiftFor(Database db, String username) {
  final open = db.select('SELECT id FROM cash_shifts WHERE username = ? AND closed_at IS NULL ORDER BY id LIMIT 1;',
      [username]);
  if (open.isNotEmpty) return open.first['id'] as int;
  db.execute('INSERT INTO cash_shifts (username) VALUES (?);', [username]);
  return db.lastInsertRowId;
}

/// Cash a shift should hold, per currency (IQD, and USD in cents): cash
/// payments and deposits in, cash refunds and reversals out.
({int iqd, int usdCents}) expectedCash(Database db, int shiftId) {
  int sum(String sql) => db.select(sql, [shiftId]).first['s'] as int;
  // Reversals are stored negative (amount and amount_cur), so they
  // simply subtract.
  int forCurrency(String c) =>
      sum("SELECT COALESCE(SUM(amount_cur), 0) AS s FROM payments WHERE shift_id = ? AND method = 'cash' AND currency = '$c';") +
      sum("SELECT COALESCE(SUM(amount_cur), 0) AS s FROM deposits WHERE shift_id = ? AND method = 'cash' AND currency = '$c';") -
      sum("SELECT COALESCE(SUM(amount_cur), 0) AS s FROM refunds WHERE shift_id = ? AND method = 'cash' AND currency = '$c';") -
      (c == 'IQD'
          ? sum("SELECT COALESCE(SUM(amount), 0) AS s FROM doctor_payouts WHERE shift_id = ? AND method = 'cash';")
          : 0);

  return (iqd: forCurrency('IQD'), usdCents: forCurrency('USD'));
}

/// A patient's money in IQD: what their own share still owes on invoices
/// (the stay invoice included; insurers' shares excluded), what they have
/// left on deposit, and the difference (> 0: they still owe).
({int owed, int insuranceOwed, int deposit, int net}) patientMoney(Database db, String pid) {
  final inv = db.select('''
    SELECT COALESCE(SUM(i.total - i.insurance_share), 0) AS pat_total,
      COALESCE(SUM(i.paid - (SELECT COALESCE(SUM(amount), 0) FROM payments WHERE invoice_id = i.id AND payer = 'insurance')), 0)
        AS pat_paid,
      COALESCE(SUM(i.insurance_share - (SELECT COALESCE(SUM(amount), 0) FROM payments WHERE invoice_id = i.id AND payer = 'insurance')), 0)
        AS ins_owed
    FROM invoices i WHERE i.pid = ? AND i.status != 'cancelled';
  ''', [pid]).first;
  final owed = (inv['pat_total'] as int) - (inv['pat_paid'] as int);
  final deposit = depositBalance(db, pid);
  return (owed: owed, insuranceOwed: inv['ins_owed'] as int, deposit: deposit, net: owed - deposit);
}

/// Deposits taken, less refunds and less what was applied to invoices.
int depositBalance(Database db, String pid) {
  int one(String sql) => db.select(sql, [pid]).first['s'] as int;
  return one('SELECT COALESCE(SUM(amount), 0) AS s FROM deposits WHERE pid = ?;') -
      one('SELECT COALESCE(SUM(amount), 0) AS s FROM refunds WHERE pid = ?;') -
      one("SELECT COALESCE(SUM(p.amount), 0) AS s FROM payments p JOIN invoices i ON i.id = p.invoice_id "
          "WHERE i.pid = ? AND p.method = 'deposit';");
}

/// Recomputes an invoice's subtotal, total, paid and status from its
/// lines and payments (reversals are negative) — the one place invoice
/// arithmetic happens.
void recalcInvoice(Database db, int id) {
  final inv = db.select('SELECT discount, status FROM invoices WHERE id = ?;', [id]).first;
  final subtotal =
      db.select('SELECT COALESCE(SUM(line_total), 0) AS s FROM invoice_items WHERE invoice_id = ?;', [id]).first['s']
          as int;
  final paid =
      db.select('SELECT COALESCE(SUM(amount), 0) AS s FROM payments WHERE invoice_id = ?;', [id]).first['s'] as int;
  final discount = (inv['discount'] as int).clamp(0, subtotal);
  final total = subtotal - discount;
  db.execute('UPDATE invoices SET insurance_share = MIN(insurance_share, ?) WHERE id = ?;', [total, id]);
  final status = inv['status'] == 'cancelled'
      ? 'cancelled'
      : paid >= total
          ? 'paid'
          : paid > 0
              ? 'partial'
              : 'unpaid';
  db.execute('''
    UPDATE invoices SET subtotal = ?, discount = ?, total = ?, paid = ?, status = ?, updated_at = datetime('now')
    WHERE id = ?;
  ''', [subtotal, discount, total, paid, status, id]);
}

/// The patient's open stay invoice, if any.
int? openStayInvoice(Database db, String pid) {
  final rows = db.select(
      "SELECT id FROM invoices WHERE pid = ? AND is_open = 1 AND status != 'cancelled' ORDER BY id LIMIT 1;", [pid]);
  return rows.isEmpty ? null : rows.first['id'] as int;
}

class _Charge {
  final String source;
  final String description;
  final int qty;
  final int unitPrice;
  final int? serviceId;
  _Charge(this.source, this.description, this.qty, this.unitPrice, {this.serviceId});
}

DateTime _localDay(String utc) {
  final t = DateTime.parse('${utc.replaceFirst(' ', 'T')}${utc.endsWith('Z') ? '' : 'Z'}').toLocal();
  return DateTime(t.year, t.month, t.day);
}


/// What the stay has used so far, as automatic charges:
///  - room nights: from each "Room assigned" in the patient's history to
///    the next one (or discharge, or now), counted in local calendar days,
///    at the room's daily rate; at least one night for the stay;
///  - each lab test ordered whose test is linked to a price;
///  - each finished OR booking whose surgery type is linked to a price,
///    with the surgeon's default share.
List<_Charge> _stayCharges(Database db, Row patient) {
  final pid = patient['pid'] as String;
  final out = <_Charge>[];

  // Room nights, split by room.
  final moves = db.select(
      "SELECT id, details, timestamp FROM patient_movements WHERE pid = ? AND action = 'Room assigned' ORDER BY timestamp, id;",
      [pid]);
  final end = patient['discharged'] == 1 && patient['time_out'] != null
      ? _localDay(patient['time_out'] as String)
      : _localDay(sqliteUtc(DateTime.now()));
  final segments = <(int, String, String, int)>[]; // movement id, room, floor, nights
  for (var i = 0; i < moves.length; i++) {
    final m = RegExp(r'^Room (.*) · Floor (.*)$').firstMatch((moves[i]['details'] as String?) ?? '');
    if (m == null) continue;
    final from = _localDay(moves[i]['timestamp'] as String);
    final to = i + 1 < moves.length ? _localDay(moves[i + 1]['timestamp'] as String) : end;
    segments.add((moves[i]['id'] as int, m.group(1)!.trim(), m.group(2)!.trim(), to.difference(from).inDays.clamp(0, 3650)));
  }
  if (segments.isNotEmpty && segments.every((s) => s.$4 == 0)) {
    final last = segments.removeLast();
    segments.add((last.$1, last.$2, last.$3, 1));
  }
  for (final (id, room, floor, nights) in segments) {
    if (nights <= 0) continue;
    final rate = db.select('SELECT daily_rate FROM rooms WHERE room_number = ? AND floor = ? AND active = 1 LIMIT 1;',
        [room, floor]);
    final price = rate.isEmpty ? null : rate.first['daily_rate'] as int?;
    if (price == null || price <= 0) continue;
    out.add(_Charge('room:$id', 'إقامة غرفة $room · طابق $floor', nights, price));
  }

  // Lab tests ordered (not cancelled) and linked to a price.
  for (final r in db.select('''
    SELECT o.id, s.id AS service_id, s.name, s.price FROM lab_orders o
    JOIN billing_services s ON s.lab_test_id = o.test_id AND s.active = 1
    WHERE o.pid = ? AND o.status != 'cancelled' ORDER BY o.id;
  ''', [pid])) {
    out.add(_Charge('lab:${r['id']}', r['name'] as String, 1, r['price'] as int, serviceId: r['service_id'] as int));
  }

  // Imaging exams ordered (not cancelled) and linked to a price.
  for (final r in db.select('''
    SELECT o.id, s.id AS service_id, s.name, s.price FROM radiology_orders o
    JOIN billing_services s ON s.radiology_exam_id = o.exam_id AND s.active = 1
    WHERE o.pid = ? AND o.status != 'cancelled' ORDER BY o.id;
  ''', [pid])) {
    out.add(_Charge('rad:${r['id']}', r['name'] as String, 1, r['price'] as int, serviceId: r['service_id'] as int));
  }

  // Blood bags issued to the patient, by component, and the crossmatch
  // fee for each compatible crossmatch (if Admin linked prices).
  for (final r in db.select('''
    SELECT u.id, u.unit_no, s.id AS service_id, s.name, s.price FROM blood_units u
    JOIN billing_services s ON s.blood_component = u.component AND s.active = 1
    WHERE u.issued_pid = ? AND u.status = 'issued' ORDER BY u.id;
  ''', [pid])) {
    out.add(_Charge('blood:${r['id']}', '${r['name']} · ${r['unit_no']}', 1, r['price'] as int,
        serviceId: r['service_id'] as int));
  }
  final xmFee = db.select("SELECT id, name, price FROM billing_services WHERE blood_component = 'XM' AND active = 1 LIMIT 1;");
  if (xmFee.isNotEmpty) {
    for (final x in db.select("SELECT id FROM blood_crossmatches WHERE pid = ? AND result = 'compatible' ORDER BY id;", [pid])) {
      out.add(_Charge('xm:${x['id']}', xmFee.first['name'] as String, 1, xmFee.first['price'] as int,
          serviceId: xmFee.first['id'] as int));
    }
  }

  // 1.18.0: the pharmacy's prescriptions put on the account, one line each.
  for (final r in db.select(
      "SELECT id, number, total FROM pharmacy_rx WHERE pid = ? AND status = 'account' AND cancelled = 0 ORDER BY id;",
      [pid])) {
    if ((r['total'] as int) <= 0) continue;
    out.add(_Charge('pharmacy:${r['id']}', 'Pharmacy Rx #${r['number']}', 1, r['total'] as int));
  }

  // Finished operations linked to a price by their surgery type.
  for (final b in db.select("SELECT * FROM or_bookings WHERE pid = ? AND status = 'done' ORDER BY id;", [pid])) {
    final type = (b['surgery_type'] as String?)?.trim() ?? '';
    if (type.isEmpty) continue;
    final s = db.select(
        'SELECT * FROM billing_services WHERE active = 1 AND LOWER(TRIM(operation_name)) = LOWER(?) LIMIT 1;', [type]);
    if (s.isEmpty) continue;
    out.add(_Charge('or:${b['id']}', s.first['name'] as String, 1, s.first['price'] as int,
        serviceId: s.first['id'] as int));
  }
  return out;
}

/// Brings the patient's open stay invoice up to date with what the stay
/// has used (see [_stayCharges]); creates it at the first charge. Lines
/// Billing changed are left alone; lines Billing removed never come back;
/// nothing is charged twice (each line has a unique source). Run inside
/// the caller's transaction or on its own; safe to call any time.
void syncStayCharges(Database db, String pid, {String username = 'system'}) {
  final rows = db.select('SELECT * FROM patients WHERE pid = ? AND hidden = 0;', [pid]);
  if (rows.isEmpty) return;
  final patient = rows.first;
  inTransaction(db, () {
    var invoiceId = openStayInvoice(db, pid);
    // A discharged patient's stay is closed: nothing is added any more.
    if (invoiceId == null && patient['discharged'] == 1) return;
    final charges = _stayCharges(db, patient);
    final skipped = {for (final r in db.select('SELECT source FROM billing_auto_skips;')) r['source'] as String};
    final existing = {
      for (final r in db.select('SELECT * FROM invoice_items WHERE auto_source IS NOT NULL AND auto_source IN '
          '(${charges.isEmpty ? "''" : List.filled(charges.length, '?').join(', ')});', [for (final c in charges) c.source]))
        r['auto_source'] as String: r,
    };
    final wanted = {for (final c in charges) c.source};
    var changed = false;
    for (final c in charges) {
      if (skipped.contains(c.source)) continue;
      final line = existing[c.source];
      if (line != null) {
        // Already charged (on this invoice or an earlier one). Only room
        // nights grow; a line Billing changed is theirs now.
        if (line['invoice_id'] == invoiceId &&
            line['auto_edited'] == 0 &&
            (line['qty'] != c.qty || line['unit_price'] != c.unitPrice)) {
          db.execute('UPDATE invoice_items SET qty = ?, unit_price = ?, line_total = ? WHERE id = ?;',
              [c.qty, c.unitPrice, c.qty * c.unitPrice, line['id']]);
          changed = true;
        }
        continue;
      }
      if (invoiceId == null) {
        final number = nextMoneyNumber(db, 'INV');
        db.execute('INSERT INTO invoices (number, pid, created_by, is_open, notes) VALUES (?, ?, ?, 1, ?);',
            [number, pid, username, null]);
        invoiceId = db.lastInsertRowId;
        billingAudit(db, invoiceId, 'Stay invoice opened', number, username);
      }
      db.execute('''
        INSERT INTO invoice_items (invoice_id, service_id, description, qty, unit_price, line_total, auto_source)
        VALUES (?, ?, ?, ?, ?, ?, ?);
      ''', [invoiceId, c.serviceId, c.description, c.qty, c.unitPrice, c.qty * c.unitPrice, c.source]);
      changed = true;
    }
    // A charge that no longer applies (a lab order cancelled) leaves the
    // open invoice, unless Billing changed it.
    if (invoiceId != null) {
      for (final r in db.select(
          'SELECT id, auto_source FROM invoice_items WHERE invoice_id = ? AND auto_source IS NOT NULL AND auto_edited = 0;',
          [invoiceId])) {
        if (!wanted.contains(r['auto_source'])) {
          db.execute('DELETE FROM invoice_items WHERE id = ?;', [r['id']]);
          changed = true;
        }
      }
    }
    if (changed && invoiceId != null) recalcInvoice(db, invoiceId);
  });
}

/// Makes the stay invoice final (at discharge, or when Billing says so):
/// charges are brought up to date, then it takes payments like any other.
int? finalizeStay(Database db, String pid, String username) {
  syncStayCharges(db, pid, username: username);
  final id = openStayInvoice(db, pid);
  if (id == null) return null;
  db.execute("UPDATE invoices SET is_open = 0, finalized_at = datetime('now'), updated_at = datetime('now') WHERE id = ?;",
      [id]);
  billingAudit(db, id, 'Finalized', null, username);
  return id;
}
