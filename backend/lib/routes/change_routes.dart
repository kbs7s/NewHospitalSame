import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../models/user.dart';
import '../utils/approvals.dart';
import '../utils/money.dart';
import '../utils/notify.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// 1.17.0: the money changes waiting for Admin (utils/approvals.dart).
///
///   GET  /api/changes?status=pending|all   Admin: everyone's; others: their own
///   POST /api/changes/:id/decide  { decision: approve|refuse, note? }  (Admin)
///
/// [replay] runs an approved change through the API as its requester.
Router changeRoutes(Database db, Handler replay) {
  final router = Router();

  router.get('/', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    final all = request.url.queryParameters['status'] == 'all';
    final where = [
      if (!all) "status = 'pending'",
      if (user.role != 'Admin') 'requested_by = ?',
    ];
    final rows = db.select('''
      SELECT * FROM change_requests ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}
      ORDER BY ${all ? 'requested_at DESC, id DESC LIMIT 200' : 'requested_at, id'};
    ''', [if (user.role != 'Admin') user.username]);
    return Response.ok(jsonEncode(rows.map(changeJson).toList()), headers: _json);
  });

  router.post('/<id>/decide', (Request request, String id) async {
    final admin = request.context['user'] as AppUser?;
    if (admin == null) return unauthorized();
    if (admin.role != 'Admin') return forbidden();
    final row = db.select('SELECT * FROM change_requests WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (row == null) return notFound('Request not found', code: 'change_not_found');
    if (row['status'] != 'pending') return apiError(409, 'change_decided', 'This request was already decided');
    final body = jsonDecode(await request.readAsString()) as Map;
    final decision = body['decision'];
    if (decision != 'approve' && decision != 'refuse') return badRequest('decision must be approve or refuse');
    final note = (body['note'] as String?)?.trim();
    final kind = row['kind'] as String;
    final target = row['target'] as String?;

    void finish(String status, {String? result}) {
      final details = changeJson(row)['details'] as Map;
      db.execute('''
        UPDATE change_requests SET status = ?, decided_by = ?, decided_at = datetime('now'), note = ?, result = ?
        WHERE id = ?;
      ''', [status, admin.username, note == null || note.isEmpty ? null : note, result, row['id']]);
      billingAudit(db, changeInvoiceId(target), switch (status) {
        'approved' => 'Change approved',
        'refused' => 'Change refused',
        _ => 'Change not made',
      }, '$kind · #${row['id']}${note == null || note.isEmpty ? '' : ' · $note'}', admin.username);
      // The person who asked hears the answer.
      notifyUsers(db, 'change_decided', [row['requested_by'] as String], actor: admin.username, ref: 'change:${row['id']}', params: {
        'id': row['id'],
        'kind': kind,
        'status': status,
        if (details['number'] != null) 'number': details['number'],
        if (details['name'] != null) 'name': details['name'],
        if (changeInvoiceId(target) != null) 'invoice': changeInvoiceId(target),
      });
    }

    // [resultStatus]: the status the change itself answered with.
    Response decided([int? resultStatus]) => Response.ok(
        jsonEncode({
          ...changeJson(db.select('SELECT * FROM change_requests WHERE id = ?;', [row['id']]).first),
          if (resultStatus != null) 'resultStatus': resultStatus,
        }),
        headers: _json);

    if (decision == 'refuse') {
      inTransaction(db, () => finish('refused'));
      return decided();
    }

    // The target must still be as it was when the change was asked.
    final now = changeSnapshot(db, kind, target);
    if ((now == null ? null : jsonEncode(now)) != row['before']) {
      inTransaction(db, () => finish('stale'));
      return apiError(409, 'change_stale', 'This has changed since the request — it has to be asked again');
    }
    final requester = db.select('SELECT * FROM users WHERE username = ?;', [row['requested_by']]).firstOrNull;
    final asUser = requester == null
        ? AppUser(id: 0, username: row['requested_by'] as String, role: row['requested_role'] as String)
        : AppUser.fromRow(requester);
    final res = await replay(Request(row['method'] as String, Uri.parse('http://localhost/${row['path']}'),
        headers: const {'content-type': 'application/json'},
        body: row['body'] as String?,
        context: {'user': asUser, 'approvedBy': admin.username}));
    final answer = await res.readAsString();
    if (res.statusCode >= 300) {
      inTransaction(db, () => finish('failed', result: answer));
      return Response(res.statusCode, body: answer, headers: res.headers);
    }
    inTransaction(db, () => finish('approved', result: answer));
    return decided(res.statusCode);
  });

  return router;
}
