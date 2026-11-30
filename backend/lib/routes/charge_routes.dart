import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/notify.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// Who may ask for a patient's account to be paid (1.20.0): every
/// department that does something for a patient.
const chargeRequesters = [
  'Admin', 'Billing', 'Reception', 'Nurse', 'Doctor', 'ResidentDoctor', 'Lab', 'Radiology', 'Pharmacist', 'Theatre',
  'RoomManager', 'Insurance', 'Accountant',
];

/// Who settles them (turns them into invoice lines).
const chargeSettlers = ['Admin', 'Billing'];

/// Payment requests ("طلب حساب", 1.20.0): a department did a test or a
/// service for a patient and asks Billing to collect it. Until Billing
/// settles it, every department sees that the patient owes
/// (`openCharges` on the patient, routes/patient_routes.dart).
///
///   GET  /api/charges?status=open|settled|cancelled&pid=   newest first
///   POST /api/charges                { pid, items: [{ description, amount?, serviceId? }], note? }
///   POST /api/charges/:id/settle     { invoiceId? }   (Billing / Admin, after the invoice is saved)
///   POST /api/charges/:id/cancel     { reason }       (waits for Admin when anyone else asks, utils/approvals.dart)
Router chargeRoutes(Database db) {
  final router = Router();

  Response? allow(Request r, List<String> roles) {
    final user = r.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!roles.contains(user.role)) return forbidden();
    return null;
  }

  Map<String, Object?> toJson(Row r) => {
        'id': r['id'],
        'pid': r['pid'],
        'patientName': r['patient_name'],
        'department': r['department'],
        'items': jsonDecode(r['items'] as String? ?? '[]'),
        'amount': r['amount'],
        'note': r['note'],
        'status': r['status'],
        'invoiceId': r['invoice_id'],
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'settledBy': r['settled_by'],
        'settledAt': r['settled_at'],
        'cancelReason': r['cancel_reason'],
      };

  const select = '''
    SELECT c.*, p.p_name AS patient_name FROM charge_requests c LEFT JOIN patients p ON p.pid = c.pid''';

  Row? one(int? id) => id == null ? null : db.select('$select WHERE c.id = ?;', [id]).firstOrNull;

  router.get('/', (Request request) {
    final denied = allow(request, chargeRequesters);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    final status = q['status'];
    if (status != null && status.isNotEmpty) {
      where.add('c.status = ?');
      args.add(status);
    }
    final pid = q['pid'];
    if (pid != null && pid.isNotEmpty) {
      where.add('c.pid = ?');
      args.add(pid);
    }
    final rows = db.select(
        '$select ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'} ORDER BY c.id DESC LIMIT 500;', args);
    return Response.ok(jsonEncode([for (final r in rows) toJson(r)]), headers: _json);
  });

  router.post('/', (Request request) async {
    final denied = allow(request, chargeRequesters);
    if (denied != null) return denied;
    final user = request.context['user'] as AppUser;
    final body = jsonDecode(await request.readAsString()) as Map;
    final pid = '${body['pid'] ?? ''}'.trim();
    if (db.select('SELECT 1 FROM patients WHERE pid = ? AND hidden = 0;', [pid]).isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    final items = <Map<String, Object?>>[];
    for (final it in (body['items'] as List?) ?? const []) {
      if (it is! Map) continue;
      final description = '${it['description'] ?? ''}'.trim();
      if (description.isEmpty) continue;
      final amount = it['amount'];
      if (amount != null && (amount is! int || amount < 0)) {
        return badRequest('An amount must be a whole number, 0 or more', code: 'charge_amount_invalid');
      }
      items.add({
        'description': description.length > 200 ? description.substring(0, 200) : description,
        'amount': amount ?? 0,
        if (it['serviceId'] is int) 'serviceId': it['serviceId'],
      });
    }
    if (items.isEmpty) return badRequest('Add at least one item', code: 'charge_items_required');
    final note = '${body['note'] ?? ''}'.trim();
    final total = items.fold<int>(0, (s, it) => s + (it['amount'] as int));
    db.execute('''
      INSERT INTO charge_requests (pid, department, items, amount, note, created_by)
      VALUES (?, ?, ?, ?, ?, ?);
    ''', [pid, user.role, jsonEncode(items), total, note.isEmpty ? null : note, user.username]);
    final id = db.lastInsertRowId;
    notifyRoles(db, 'charge_request', actor: user.username, pid: pid, ref: 'charge:$id', params: {
      'department': user.role,
      'amount': total,
    });
    return Response(201, body: jsonEncode(toJson(one(id)!)), headers: _json);
  });

  router.post('/<id>/settle', (Request request, String id) async {
    final denied = allow(request, chargeSettlers);
    if (denied != null) return denied;
    final user = request.context['user'] as AppUser;
    final row = one(int.tryParse(id));
    if (row == null) return notFound('Payment request not found', code: 'charge_not_found');
    if (row['status'] != 'open') {
      return apiError(409, 'charge_not_open', 'This payment request is already ${row['status']}');
    }
    final body = jsonDecode(await request.readAsString()) as Map;
    final invoiceId = body['invoiceId'];
    if (invoiceId != null &&
        (invoiceId is! int ||
            db.select('SELECT 1 FROM invoices WHERE id = ? AND pid = ?;', [invoiceId, row['pid']]).isEmpty)) {
      return badRequest('The invoice is not this patient\'s', code: 'charge_invoice_invalid');
    }
    db.execute('''
      UPDATE charge_requests SET status = 'settled', invoice_id = ?, settled_by = ?, settled_at = datetime('now')
      WHERE id = ?;
    ''', [invoiceId, user.username, row['id']]);
    return Response.ok(jsonEncode(toJson(one(row['id'] as int)!)), headers: _json);
  });

  // Cancelling is a money change: anyone but Admin waits for Admin's
  // approval (utils/approvals.dart replays this handler).
  router.post('/<id>/cancel', (Request request, String id) async {
    final denied = allow(request, chargeRequesters);
    if (denied != null) return denied;
    final user = request.context['user'] as AppUser;
    final row = one(int.tryParse(id));
    if (row == null) return notFound('Payment request not found', code: 'charge_not_found');
    if (row['status'] != 'open') {
      return apiError(409, 'charge_not_open', 'This payment request is already ${row['status']}');
    }
    final body = jsonDecode(await request.readAsString()) as Map;
    final reason = '${body['reason'] ?? ''}'.trim();
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');
    db.execute('''
      UPDATE charge_requests SET status = 'cancelled', cancel_reason = ?, settled_by = ?, settled_at = datetime('now')
      WHERE id = ?;
    ''', [reason, user.username, row['id']]);
    return Response.ok(jsonEncode(toJson(one(row['id'] as int)!)), headers: _json);
  });

  return router;
}
