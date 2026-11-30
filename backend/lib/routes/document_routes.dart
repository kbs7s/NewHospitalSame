import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/sessions.dart';
import '../utils/notify.dart';

const _json = {'content-type': 'application/json'};

/// One kind of patient document: its number prefix, the fields it may
/// hold and which of them must be filled in before it can be issued.
class DocumentType {
  final String prefix;
  final List<String> fields;
  final List<String> required;
  const DocumentType(this.prefix, this.fields, this.required);
}

/// Fields every type has: who signs it.
const _signatureFields = ['signatoryName', 'signatoryTitle'];

const documentTypes = {
  'discharge_summary': DocumentType('DIS', [
    'admissionDate', 'dischargeDate', 'admissionDiagnosis', 'finalDiagnosis', 'procedures',
    'hospitalCourse', 'conditionAtDischarge', 'dischargeMedications', 'followUpInstructions',
    'followUpDate', ..._signatureFields,
  ], ['finalDiagnosis']),
  'medical_report': DocumentType('MED', [
    'addressedTo', 'diagnosis', 'reportText', 'recommendations', ..._signatureFields,
  ], ['diagnosis', 'reportText']),
  'sick_leave': DocumentType('SL', [
    'addressedTo', 'fromDate', 'toDate', 'diagnosis', 'showDiagnosis', ..._signatureFields,
  ], ['fromDate', 'toDate']),
  'referral': DocumentType('REF', [
    'referredTo', 'urgency', 'reason', 'clinicalSummary', 'currentMedications', ..._signatureFields,
  ], ['referredTo', 'reason']),
};

const _dateFields = {'admissionDate', 'dischargeDate', 'followUpDate', 'fromDate', 'toDate'};
const _maxFieldLength = 8000;

/// A real calendar date written YYYY-MM-DD (so 2026-02-31 is refused).
bool _isDate(String text) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return false;
  final t = DateTime.tryParse(text);
  return t != null && t.toIso8601String().startsWith(text);
}

/// Who may do what (checked here, not only in the app):
///  - Doctor, Admin: create drafts, edit/issue/delete their own drafts
///    (Admin: anyone's), cancel what they issued (Admin: anything).
///  - Reception: view and print issued/cancelled documents, to hand
///    them to patients. No drafts.
///  - Everyone else: no access.
/// Hidden (removed) patients' documents are Admin only.
const _writers = ['Admin', 'Doctor'];
const _readers = ['Admin', 'Doctor'];

/// Patient documents: discharge summary, medical report, sick leave,
/// referral.
///
///   GET    /api/documents?pid=&type=&status=&from=&to=&q=&page=&pageSize=
///          → { items, total, page, pageSize }   newest first, 50 per page
///   GET    /api/documents/:id          with history
///   POST   /api/documents              { pid, type, language, content }  → draft
///   PUT    /api/documents/:id          { language?, content? }  drafts only
///   POST   /api/documents/:id/issue    gives it its number; then read-only
///   POST   /api/documents/:id/cancel   { reason }  issued only; keeps its number
///   POST   /api/documents/:id/printed  records a print in the history
///   DELETE /api/documents/:id          drafts only
Router documentRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, List<String> roles) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  void history(int docId, String action, String username, [String? note]) => db.execute(
      'INSERT INTO patient_document_history (doc_id, action, username, note) VALUES (?, ?, ?, ?);',
      [docId, action, username, note]);

  Map<String, dynamic> toJson(Row r) {
    final snapshot = r['patient_snapshot'] == null
        ? null
        : (jsonDecode(r['patient_snapshot'] as String) as Map).cast<String, dynamic>();
    return {
      'id': r['id'],
      'number': r['number'],
      'pid': r['pid'],
      'type': r['type'],
      'language': r['language'],
      'status': r['status'],
      'content': jsonDecode(r['content'] as String),
      // Issued documents show the patient as they were when issued.
      'patient': snapshot ??
          {'name': r['p_name'], 'age': r['p_age'], 'sex': r['p_sex']},
      'createdBy': r['created_by'],
      'createdAt': r['created_at'],
      'updatedAt': r['updated_at'],
      'issuedBy': r['issued_by'],
      'issuedAt': r['issued_at'],
      'cancelledBy': r['cancelled_by'],
      'cancelledAt': r['cancelled_at'],
      'cancelReason': r['cancel_reason'],
    };
  }

  const select = '''
    SELECT d.*, p.p_name, p.p_age, p.p_sex, p.hidden FROM patient_documents d
    LEFT JOIN patients p ON p.pid = d.pid
  ''';

  /// The document if [user] may see it, else null (reported as 404, so
  /// a document's existence isn't revealed to someone who can't see it).
  Row? visible(AppUser user, Object? id) {
    final rows = db.select('$select WHERE d.id = ?;', [id is String ? int.tryParse(id) : id]);
    if (rows.isEmpty) return null;
    final d = rows.first;
    if (d['hidden'] == 1 && user.role != 'Admin') return null;
    if (d['status'] == 'draft' && user.role == 'Reception') return null;
    return d;
  }

  bool ownsOrAdmin(AppUser user, Object? username) => user.role == 'Admin' || user.username == username;

  /// Checks a content object for [type]: only its own fields, text up to
  /// 8000 characters, dates as YYYY-MM-DD, valid choices. Returns the
  /// clean content or an error response.
  (Response?, Map<String, Object?>) readContent(String type, Object? raw) {
    final spec = documentTypes[type]!;
    final content = <String, Object?>{};
    if (raw == null) return (null, content);
    if (raw is! Map) return (badRequest('content must be an object', code: 'invalid_body'), content);
    for (final MapEntry(:key, :value) in raw.entries) {
      if (!spec.fields.contains(key)) {
        return (badRequest('Unknown field $key', code: 'document_field_invalid', params: {'field': key}), content);
      }
      if (value == null) continue;
      if (key == 'showDiagnosis') {
        if (value is! bool) {
          return (badRequest('showDiagnosis must be true or false', code: 'document_field_invalid', params: {'field': key}), content);
        }
        content[key] = value;
        continue;
      }
      if (value is! String) {
        return (badRequest('$key must be text', code: 'document_field_invalid', params: {'field': key}), content);
      }
      final text = value.trim();
      if (text.length > _maxFieldLength) {
        return (badRequest('$key is too long', code: 'document_field_invalid', params: {'field': key}), content);
      }
      if (text.isEmpty) continue;
      if (_dateFields.contains(key) && !_isDate(text)) {
        return (badRequest('$key must be a date (YYYY-MM-DD)', code: 'invalid_date'), content);
      }
      if (key == 'urgency' && !['routine', 'urgent'].contains(text)) {
        return (badRequest('urgency must be routine or urgent', code: 'document_field_invalid', params: {'field': key}), content);
      }
      content[key] = text;
    }
    if (type == 'sick_leave' && content['fromDate'] != null && content['toDate'] != null) {
      final from = DateTime.parse(content['fromDate'] as String), to = DateTime.parse(content['toDate'] as String);
      final days = to.difference(from).inDays + 1;
      if (days < 1 || days > 365) {
        return (badRequest('The leave must be 1–365 days, ending on or after it starts', code: 'invalid_time_range'), content);
      }
      content['days'] = days; // worked out here, never trusted from the app
    }
    return (null, content);
  }

  String nextNumber(String prefix) {
    final year = DateTime.now().year;
    final key = 'docseq_${prefix}_$year';
    final rows = db.select('SELECT value FROM app_settings WHERE key = ?;', [key]);
    final next = (rows.isEmpty ? 0 : int.tryParse(rows.first['value'] as String? ?? '') ?? 0) + 1;
    db.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
        [key, '$next']);
    return '$prefix-$year-${next.toString().padLeft(4, '0')}';
  }

  Response detail(int id, {int status = 200}) {
    final d = db.select('$select WHERE d.id = ?;', [id]).first;
    final h = db.select(
        'SELECT * FROM patient_document_history WHERE doc_id = ? ORDER BY timestamp DESC, id DESC;', [id]);
    return Response(status,
        body: jsonEncode({
          ...toJson(d),
          'history': [
            for (final r in h)
              {'action': r['action'], 'username': r['username'], 'timestamp': r['timestamp'], 'note': r['note']}
          ],
        }),
        headers: _json);
  }

  router.get('/', (Request request) {
    final denied = allow(request, _readers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    if (user.role != 'Admin') where.add('COALESCE(p.hidden, 0) = 0');
    if (user.role == 'Reception') where.add("d.status != 'draft'");
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('d.pid = ?');
      args.add(q['pid']);
    }
    if (q['type']?.isNotEmpty ?? false) {
      where.add('d.type = ?');
      args.add(q['type']);
    }
    if (q['status']?.isNotEmpty ?? false) {
      where.add('d.status = ?');
      args.add(q['status']);
    }
    // Date range on the issue date (drafts: when created).
    for (final (param, op) in [('from', '>='), ('to', '<')]) {
      final v = q[param];
      if (v == null || v.isEmpty) continue;
      final t = DateTime.tryParse(v);
      if (t == null) return badRequest('$param is not a valid date', code: 'invalid_date');
      where.add('COALESCE(d.issued_at, d.created_at) $op ?');
      args.add(sqliteUtc(t));
    }
    final text = q['q']?.trim() ?? '';
    if (text.isNotEmpty) {
      where.add("(d.number LIKE ? OR d.pid LIKE ? OR p.p_name LIKE ? OR d.patient_snapshot LIKE ?)");
      args.addAll(['%$text%', '%$text%', '%$text%', '%$text%']);
    }
    final page = (int.tryParse(q['page'] ?? '') ?? 1).clamp(1, 1000000);
    final pageSize = (int.tryParse(q['pageSize'] ?? '') ?? 50).clamp(1, 200);
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final total = db.select(
        'SELECT COUNT(*) AS n FROM patient_documents d LEFT JOIN patients p ON p.pid = d.pid $filter;',
        args).first['n'];
    final rows = db.select(
        '$select $filter ORDER BY COALESCE(d.issued_at, d.created_at) DESC, d.id DESC LIMIT ? OFFSET ?;',
        [...args, pageSize, (page - 1) * pageSize]);
    return Response.ok(
        jsonEncode({'items': rows.map(toJson).toList(), 'total': total, 'page': page, 'pageSize': pageSize}),
        headers: _json);
  });

  router.get('/<id>', (Request request, String id) {
    final denied = allow(request, _readers);
    if (denied != null) return denied;
    final d = visible(userOf(request)!, id);
    if (d == null) return notFound('Document not found', code: 'document_not_found');
    return detail(d['id'] as int);
  });

  router.post('/', (Request request) async {
    final denied = allow(request, _writers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final body = jsonDecode(await request.readAsString()) as Map;
    final pid = (body['pid'] as String? ?? '').trim();
    final type = body['type'] as String? ?? '';
    final language = body['language'] as String? ?? 'ar';
    if (!documentTypes.containsKey(type)) {
      return badRequest('Unknown document type', code: 'document_type_invalid');
    }
    if (!['ar', 'en'].contains(language)) return badRequest('language must be ar or en');
    final patient = db.select('SELECT hidden FROM patients WHERE pid = ?;', [pid]);
    if (patient.isEmpty || (patient.first['hidden'] == 1 && user.role != 'Admin')) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    final (error, content) = readContent(type, body['content']);
    if (error != null) return error;
    final id = inTransaction(db, () {
      db.execute(
          'INSERT INTO patient_documents (pid, type, language, content, created_by) VALUES (?, ?, ?, ?, ?);',
          [pid, type, language, jsonEncode(content), user.username]);
      final id = db.lastInsertRowId;
      history(id, 'created', user.username);
      return id;
    });
    return detail(id, status: 201);
  });

  router.put('/<id>', (Request request, String id) async {
    final denied = allow(request, _writers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    // Body first, then every check and the write with no await between,
    // so nobody can issue it in the meantime.
    final body = jsonDecode(await request.readAsString()) as Map;
    final d = visible(user, id);
    if (d == null) return notFound('Document not found', code: 'document_not_found');
    if (d['status'] != 'draft') {
      return badRequest('Issued documents cannot be changed — cancel it and issue a new one',
          code: 'document_not_draft');
    }
    if (!ownsOrAdmin(user, d['created_by'])) return forbidden();
    final language = body['language'] as String? ?? d['language'] as String;
    if (!['ar', 'en'].contains(language)) return badRequest('language must be ar or en');
    var content = (jsonDecode(d['content'] as String) as Map).cast<String, Object?>();
    if (body.containsKey('content')) {
      final (error, clean) = readContent(d['type'] as String, body['content']);
      if (error != null) return error;
      content = clean;
    }
    inTransaction(db, () {
      db.execute(
          "UPDATE patient_documents SET language = ?, content = ?, updated_at = datetime('now') WHERE id = ?;",
          [language, jsonEncode(content), d['id']]);
      history(d['id'] as int, 'edited', user.username);
    });
    return detail(d['id'] as int);
  });

  router.post('/<id>/issue', (Request request, String id) {
    final denied = allow(request, _writers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final d = visible(user, id);
    if (d == null) return notFound('Document not found', code: 'document_not_found');
    if (d['status'] != 'draft') return badRequest('Already issued', code: 'document_not_draft');
    if (!ownsOrAdmin(user, d['created_by'])) return forbidden();
    final type = documentTypes[d['type']]!;
    final content = (jsonDecode(d['content'] as String) as Map).cast<String, Object?>();
    for (final field in type.required) {
      if ((content[field] as String?)?.isNotEmpty != true) {
        return badRequest('$field is required before issuing',
            code: 'document_field_required', params: {'field': field});
      }
    }
    final patient = db.select('SELECT p_name, p_age, p_sex FROM patients WHERE pid = ?;', [d['pid']]).first;
    inTransaction(db, () {
      final number = nextNumber(type.prefix);
      db.execute('''
        UPDATE patient_documents SET status = 'issued', number = ?, issued_by = ?,
          issued_at = datetime('now'), updated_at = datetime('now'), patient_snapshot = ?
        WHERE id = ?;
      ''', [
        number,
        user.username,
        jsonEncode({'name': patient['p_name'], 'age': patient['p_age'], 'sex': patient['p_sex']}),
        d['id'],
      ]);
      history(d['id'] as int, 'issued', user.username, number);
      db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
          [d['pid'], 'Document issued', number, user.username]);
      // Ready to print at the desk; the Writer may need to write a letter.
      final params = {'number': number, 'docType': d['type'], 'document': d['id']};
      notifyRoles(db, 'paper_ready', actor: user.username, pid: d['pid'] as String, params: params);
      notifyRoles(db, 'document_issued', actor: user.username, pid: d['pid'] as String, params: params);
    });
    return detail(d['id'] as int);
  });

  router.post('/<id>/cancel', (Request request, String id) async {
    final denied = allow(request, _writers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final body = jsonDecode(await request.readAsString()) as Map;
    final d = visible(user, id);
    if (d == null) return notFound('Document not found', code: 'document_not_found');
    if (d['status'] != 'issued') {
      return badRequest('Only issued documents can be cancelled', code: 'document_not_issued');
    }
    if (!ownsOrAdmin(user, d['issued_by'])) return forbidden();
    final reason = (body['reason'] as String? ?? '').trim();
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');
    if (reason.length > 500) return badRequest('Reason is too long', code: 'invalid_input');
    inTransaction(db, () {
      db.execute('''
        UPDATE patient_documents SET status = 'cancelled', cancelled_by = ?, cancelled_at = datetime('now'),
          cancel_reason = ?, updated_at = datetime('now') WHERE id = ? AND status = 'issued';
      ''', [user.username, reason, d['id']]);
      history(d['id'] as int, 'cancelled', user.username, reason);
      db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
          [d['pid'], 'Document cancelled', '${d['number']} · $reason', user.username]);
    });
    return detail(d['id'] as int);
  });

  router.post('/<id>/printed', (Request request, String id) {
    final denied = allow(request, _readers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final d = visible(user, id);
    if (d == null) return notFound('Document not found', code: 'document_not_found');
    history(d['id'] as int, 'printed', user.username);
    return Response.ok('{"ok":true}', headers: _json);
  });

  router.delete('/<id>', (Request request, String id) {
    final denied = allow(request, _writers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final d = visible(user, id);
    if (d == null) return notFound('Document not found', code: 'document_not_found');
    if (d['status'] != 'draft') {
      return badRequest('Issued documents are never deleted — cancel it instead', code: 'document_not_draft');
    }
    if (!ownsOrAdmin(user, d['created_by'])) return forbidden();
    inTransaction(db, () {
      history(d['id'] as int, 'deleted', user.username);
      db.execute("DELETE FROM patient_documents WHERE id = ? AND status = 'draft';", [d['id']]);
    });
    return Response.ok('{"ok":true}', headers: _json);
  });

  return router;
}
