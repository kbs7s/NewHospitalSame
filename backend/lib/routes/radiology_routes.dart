import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/edit_rules.dart';
import '../utils/money.dart';
import '../utils/notify.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';
import 'letter_routes.dart' show safeFileName;

const _json = {'content-type': 'application/json'};

const radiologyViewers = ['Admin', 'Doctor', 'ResidentDoctor', 'Nurse', 'Radiology'];
// 1.20: imaging adds an exam for a patient itself ("إضافة فحص").
const _orderers = ['Admin', 'Doctor', 'ResidentDoctor', 'Radiology'];
const _staff = ['Admin', 'Radiology'];
const modalities = ['xray', 'us', 'ct', 'mri', 'other'];

/// Each image or file attached to an exam: up to 20 MB.
const maxImageBytes = 20 * 1024 * 1024;

/// JPG, PNG, PDF, and DICOM (kept for download only).
String? sniffImageType(List<int> b) {
  if (b.length >= 4 && b[0] == 0x25 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x46) return 'application/pdf';
  if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return 'image/png';
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return 'image/jpeg';
  if (b.length >= 132 && b[128] == 0x44 && b[129] == 0x49 && b[130] == 0x43 && b[131] == 0x4D) return 'application/dicom';
  return null;
}

const _ext = {'application/pdf': 'pdf', 'image/png': 'png', 'image/jpeg': 'jpg', 'application/dicom': 'dcm'};

/// Radiology / imaging (الأشعة, 1.11.0), like the lab: doctors order one
/// or more exams; the Radiology role marks each one done (image taken),
/// attaches the images and writes the report (findings, impression,
/// normal or abnormal). A corrected report keeps every version. Only
/// Radiology writes reports; Admin may too, and that is logged. An exam
/// linked to a price goes on the open stay invoice, like lab tests.
///
///   GET  /api/radiology/exams[?includeInactive=true]
///   POST /api/radiology/exams              { name, nameAr?, modality, bodyPart? }  (Admin)
///   PUT  /api/radiology/exams/:id          same + active
///   GET  /api/radiology/orders?pid=&status=ordered|done|reported|cancelled|open|all
///   GET  /api/radiology/orders/:id         with images and report versions
///   POST /api/radiology/orders             { pid, examIds, priority?, notes? }  (Admin, Doctor)
///   POST /api/radiology/orders/:id/done    image taken  (Radiology, Admin)
///   POST /api/radiology/orders/:id/report  { findings, impression?, abnormal? }  (Radiology, Admin)
///   POST /api/radiology/orders/:id/cancel  { reason }  before Done (Admin, Doctor, Radiology)
///   POST /api/radiology/orders/:id/images  raw file body, header X-File-Name  (Radiology, Admin)
///   GET  /api/radiology/orders/:id/images/:imageId
Router radiologyRoutes(AppDatabase appDb) {
  final db = appDb.db;
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, List<String> roles) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  Map<String, dynamic> examJson(Row r) => {
        'id': r['id'],
        'name': r['name'],
        'nameAr': r['name_ar'],
        'modality': r['modality'],
        'bodyPart': r['body_part'],
        'active': r['active'] == 1,
      };

  const orderSelect = '''
    SELECT o.*, p.p_name, p.doctor_name AS patient_doctor, p.room_number, p.floor,
      (SELECT COUNT(*) FROM radiology_images i WHERE i.order_id = o.id) AS image_count
    FROM radiology_orders o LEFT JOIN patients p ON p.pid = o.pid
  ''';

  Map<String, dynamic> orderJson(Row r, {bool full = false}) => {
        'id': r['id'],
        'pid': r['pid'],
        'patientName': r['p_name'],
        'patientDoctor': r['patient_doctor'],
        'roomNumber': r['room_number'],
        'floor': r['floor'],
        'examId': r['exam_id'],
        'examName': r['exam_name'],
        'examNameAr': r['exam_name_ar'],
        'modality': r['modality'],
        'priority': r['priority'],
        'notes': r['notes'],
        'status': r['status'],
        'orderedBy': r['ordered_by'],
        'orderedAt': r['ordered_at'],
        'doneBy': r['done_by'],
        'doneAt': r['done_at'],
        'findings': r['findings'],
        'impression': r['impression'],
        'abnormal': r['abnormal'] == 1,
        'reportedBy': r['reported_by'],
        'reportedAt': r['reported_at'],
        'version': r['version'],
        'cancelReason': r['cancel_reason'],
        'cancelledBy': r['cancelled_by'],
        'cancelledAt': r['cancelled_at'],
        'imageCount': r['image_count'],
        if (full) ...{
          'images': [
            for (final i in db.select('SELECT * FROM radiology_images WHERE order_id = ? ORDER BY id;', [r['id']]))
              {
                'id': i['id'],
                'fileName': i['file_name'],
                'mime': i['mime'],
                'size': i['size'],
                'uploadedBy': i['uploaded_by'],
                'uploadedAt': i['uploaded_at'],
              }
          ],
          'versions': [
            for (final v in db.select(
                'SELECT * FROM radiology_report_versions WHERE order_id = ? ORDER BY version DESC;', [r['id']]))
              {
                'version': v['version'],
                'findings': v['findings'],
                'impression': v['impression'],
                'abnormal': v['abnormal'] == 1,
                'reportedBy': v['reported_by'],
                'reportedAt': v['reported_at'],
              }
          ],
        },
      };

  Map<String, dynamic>? orderById(int id) {
    final rows = db.select('$orderSelect WHERE o.id = ?;', [id]);
    return rows.isEmpty ? null : orderJson(rows.first, full: true);
  }

  Row? findOrder(String id) =>
      db.select('SELECT * FROM radiology_orders WHERE id = ?;', [int.tryParse(id)]).firstOrNull;

  // ------------------------------------------------------- catalog

  // Billing reads the list too, to link prices to exams.
  router.get('/exams', (Request request) {
    final denied = allow(request, [...radiologyViewers, 'Billing']);
    if (denied != null) return denied;
    final all = request.url.queryParameters['includeInactive'] == 'true';
    final rows = db.select('SELECT * FROM radiology_exams ${all ? '' : 'WHERE active = 1'} '
        "ORDER BY CASE modality WHEN 'xray' THEN 0 WHEN 'us' THEN 1 WHEN 'ct' THEN 2 WHEN 'mri' THEN 3 ELSE 4 END, "
        'name COLLATE NOCASE;');
    return Response.ok(jsonEncode(rows.map(examJson).toList()), headers: _json);
  });

  (Response?, Map<String, Object?>) readExam(Map body, Row? old) {
    String? text(String key, String? current, int max) {
      if (!body.containsKey(key)) return current;
      final v = (body[key] as String?)?.trim();
      return v == null || v.isEmpty ? null : (v.length > max ? v.substring(0, max) : v);
    }

    final name = text('name', old?['name'] as String?, 100);
    final modality = body['modality'] as String? ?? old?['modality'] as String? ?? 'xray';
    if (name == null) return (badRequest('Enter the exam name', code: 'name_required'), const {});
    if (!modalities.contains(modality)) return (badRequest('Unknown modality', code: 'invalid_input'), const {});
    return (
      null,
      {
        'name': name,
        'name_ar': text('nameAr', old?['name_ar'] as String?, 100),
        'modality': modality,
        'body_part': text('bodyPart', old?['body_part'] as String?, 60),
      }
    );
  }

  router.post('/exams', (Request request) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final (err, v) = readExam(jsonDecode(await request.readAsString()) as Map, null);
    if (err != null) return err;
    db.execute('INSERT INTO radiology_exams (name, name_ar, modality, body_part) VALUES (?, ?, ?, ?);',
        [v['name'], v['name_ar'], v['modality'], v['body_part']]);
    final row = db.select('SELECT * FROM radiology_exams WHERE id = ?;', [db.lastInsertRowId]).first;
    return Response(201, body: jsonEncode(examJson(row)), headers: _json);
  });

  router.put('/exams/<id>', (Request request, String id) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final old = db.select('SELECT * FROM radiology_exams WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (old == null) return notFound('Exam not found', code: 'rad_exam_not_found');
    final body = jsonDecode(await request.readAsString()) as Map;
    final (err, v) = readExam(body, old);
    if (err != null) return err;
    final active = body['active'] as bool?;
    db.execute('''
      UPDATE radiology_exams SET name = ?, name_ar = ?, modality = ?, body_part = ?, active = COALESCE(?, active)
      WHERE id = ?;
    ''', [v['name'], v['name_ar'], v['modality'], v['body_part'], active == null ? null : (active ? 1 : 0), old['id']]);
    final row = db.select('SELECT * FROM radiology_exams WHERE id = ?;', [old['id']]).first;
    return Response.ok(jsonEncode(examJson(row)), headers: _json);
  });

  // -------------------------------------------------------- orders

  router.get('/orders', (Request request) {
    final denied = allow(request, radiologyViewers);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final status = q['status'] ?? 'open';
    final where = <String>[];
    final args = <Object?>[];
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('o.pid = ?');
      args.add(q['pid']);
    }
    // open = still to do (ordered or image taken, no report yet).
    if (status == 'open') {
      where.add("o.status IN ('ordered', 'done')");
    } else if (status != 'all') {
      where.add('o.status = ?');
      args.add(status);
    }
    // Worklist: urgent first, then oldest. Reports: newest first.
    final order = status == 'open' || status == 'ordered' || status == 'done'
        ? "o.priority = 'urgent' DESC, o.ordered_at, o.id"
        : 'COALESCE(o.reported_at, o.cancelled_at, o.ordered_at) DESC, o.id DESC';
    final page = Paging.of(request, defaultLimit: 500);
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final total = db.select('SELECT COUNT(*) AS n FROM ($orderSelect $filter);', args).first['n'] as int;
    final rows = db.select('$orderSelect $filter ORDER BY $order ${page.sql};', [...args, ...page.args]);
    return page.respond([for (final r in rows) orderJson(r)], total);
  });

  router.get('/orders/<id>', (Request request, String id) {
    final denied = allow(request, radiologyViewers);
    if (denied != null) return denied;
    final o = orderById(int.tryParse(id) ?? -1);
    if (o == null) return notFound('Imaging order not found', code: 'rad_order_not_found');
    return Response.ok(jsonEncode(o), headers: _json);
  });

  router.post('/orders', (Request request) async {
    final denied = allow(request, _orderers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final body = jsonDecode(await request.readAsString()) as Map;
    final pid = (body['pid'] as String? ?? '').trim();
    final ids = (body['examIds'] as List? ?? const []).whereType<int>().toList();
    final priority = body['priority'] as String? ?? 'routine';
    if (db.select('SELECT 1 FROM patients WHERE pid = ? AND hidden = 0;', [pid]).isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    if (ids.isEmpty) return badRequest('Choose at least one exam', code: 'rad_no_exams');
    if (!['routine', 'urgent'].contains(priority)) return badRequest('Invalid priority');
    final exams = <Row>[];
    for (final id in ids) {
      final e = db.select('SELECT * FROM radiology_exams WHERE id = ? AND active = 1;', [id]).firstOrNull;
      if (e == null) return notFound('Exam not found', code: 'rad_exam_not_found');
      exams.add(e);
    }
    final notes = (body['notes'] as String?)?.trim();
    final created = inTransaction(db, () {
      final out = <Map<String, dynamic>>[];
      for (final e in exams) {
        db.execute('''
          INSERT INTO radiology_orders (pid, exam_id, exam_name, exam_name_ar, modality, priority, notes, ordered_by)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        ''', [pid, e['id'], e['name'], e['name_ar'], e['modality'], priority,
          notes == null || notes.isEmpty ? null : notes.substring(0, min(notes.length, 1000)), user.username]);
        out.add(orderById(db.lastInsertRowId)!);
      }
      // Exams linked to a price go on the patient's stay invoice.
      syncStayCharges(db, pid, username: user.username);
      notifyRoles(db, 'rad_order', actor: user.username, pid: pid, params: {
        'exams': [for (final o in out) o['examName']].join(', '),
        'urgent': priority == 'urgent',
      });
      return out;
    });
    return Response(201, body: jsonEncode(created), headers: _json);
  });

  router.post('/orders/<id>/done', (Request request, String id) {
    final denied = allow(request, _staff);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final o = findOrder(id);
    if (o == null) return notFound('Imaging order not found', code: 'rad_order_not_found');
    if (o['status'] != 'ordered') return badRequest('Only ordered exams can be marked done', code: 'rad_order_not_pending');
    inTransaction(db, () {
      db.execute("UPDATE radiology_orders SET status = 'done', done_by = ?, done_at = datetime('now') WHERE id = ?;",
          [user.username, o['id']]);
      logAdminEdit(db, user, 'imaging', '${o['id']}', 'image taken', pid: o['pid'] as String);
    });
    return Response.ok(jsonEncode(orderById(o['id'] as int)), headers: _json);
  });

  router.post('/orders/<id>/report', (Request request, String id) async {
    final denied = allow(request, _staff);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final o = findOrder(id);
    if (o == null) return notFound('Imaging order not found', code: 'rad_order_not_found');
    if (o['status'] == 'cancelled') return badRequest('This order was cancelled', code: 'rad_order_cancelled');
    final body = jsonDecode(await request.readAsString()) as Map;
    final findings = (body['findings'] as String? ?? '').trim();
    final impression = (body['impression'] as String?)?.trim();
    final abnormal = body['abnormal'] == true;
    if (findings.isEmpty || findings.length > 10000) return badRequest('Write the findings', code: 'rad_report_required');
    final version = (o['version'] as int) + 1;
    inTransaction(db, () {
      // A report straight after ordering also marks the image as taken.
      db.execute('''
        UPDATE radiology_orders SET status = 'reported', findings = ?, impression = ?, abnormal = ?, reported_by = ?,
          reported_at = datetime('now'), version = ?, done_by = COALESCE(done_by, ?),
          done_at = COALESCE(done_at, datetime('now'))
        WHERE id = ?;
      ''', [findings, impression == null || impression.isEmpty ? null : impression, abnormal ? 1 : 0, user.username,
        version, user.username, o['id']]);
      // Every version is kept; a correction never overwrites the history.
      db.execute('''
        INSERT INTO radiology_report_versions (order_id, version, findings, impression, abnormal, reported_by)
        VALUES (?, ?, ?, ?, ?, ?);
      ''', [o['id'], version, findings, impression == null || impression.isEmpty ? null : impression, abnormal ? 1 : 0,
        user.username]);
      db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);', [
        o['pid'],
        'Imaging report',
        '${o['exam_name']}${abnormal ? ' · abnormal' : ''}${version > 1 ? ' · v$version' : ''}',
        user.username
      ]);
      logAdminEdit(db, user, 'imaging', '${o['id']}', 'report v$version', pid: o['pid'] as String);
      // The patient's doctor hears about it (abnormal reports marked).
      notifyDoctor(db, 'rad_result', patientDoctor(db, o['pid'] as String),
          actor: user.username,
          pid: o['pid'] as String,
          ref: 'rad:${o['id']}:$version',
          params: {'exam': o['exam_name'], 'abnormal': abnormal, 'order': o['id'], 'version': version});
    });
    return Response.ok(jsonEncode(orderById(o['id'] as int)), headers: _json);
  });

  router.post('/orders/<id>/cancel', (Request request, String id) async {
    final denied = allow(request, [..._orderers, 'Radiology']);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final o = findOrder(id);
    if (o == null) return notFound('Imaging order not found', code: 'rad_order_not_found');
    if (o['status'] != 'ordered') {
      return badRequest('Only exams not yet done can be cancelled', code: 'rad_order_not_pending');
    }
    final raw = await request.readAsString();
    final reason = ((raw.trim().isEmpty ? const {} : jsonDecode(raw) as Map)['reason'] as String? ?? '').trim();
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');
    inTransaction(db, () {
      db.execute('''
        UPDATE radiology_orders SET status = 'cancelled', cancel_reason = ?, cancelled_by = ?, cancelled_at = datetime('now')
        WHERE id = ?;
      ''', [reason, user.username, o['id']]);
      // A cancelled exam leaves the open stay invoice.
      syncStayCharges(db, o['pid'] as String, username: user.username);
      // Whoever ordered it hears about it.
      notifyUsers(db, 'rad_cancelled', [o['ordered_by'] as String],
          actor: user.username, pid: o['pid'] as String, params: {'exam': o['exam_name'], 'reason': reason});
    });
    return Response.ok(jsonEncode(orderById(o['id'] as int)), headers: _json);
  });

  // ---------------------------------------------------------- images

  router.post('/orders/<id>/images', (Request request, String id) async {
    final denied = allow(request, _staff);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final o = findOrder(id);
    if (o == null) return notFound('Imaging order not found', code: 'rad_order_not_found');
    if (o['status'] == 'cancelled') return badRequest('This order was cancelled', code: 'rad_order_cancelled');
    final declared = int.tryParse(request.headers['content-length'] ?? '');
    if (declared != null && declared > maxImageBytes) {
      return apiError(413, 'file_too_large', 'Files must be 20 MB or smaller', {'mb': 20});
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request.read()) {
      builder.add(chunk);
      if (builder.length > maxImageBytes) {
        return apiError(413, 'file_too_large', 'Files must be 20 MB or smaller', {'mb': 20});
      }
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) return badRequest('The file is empty', code: 'file_type_invalid');
    final mime = sniffImageType(bytes);
    if (mime == null) return badRequest('Only JPG, PNG, PDF and DICOM files are accepted', code: 'rad_file_type_invalid');
    final ext = _ext[mime]!;
    final name = safeFileName(Uri.decodeComponent(request.headers['x-file-name'] ?? ''), ext);
    final stored = '${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(1 << 30)}.$ext';
    // On disk next to the database (like the Writer's scans), never inside it.
    final file = File(appDb.dataPath(['files', 'radiology', '${o['id']}', stored]));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
    try {
      db.execute('''
        INSERT INTO radiology_images (order_id, file_name, stored_name, mime, size, uploaded_by) VALUES (?, ?, ?, ?, ?, ?);
      ''', [o['id'], name, stored, mime, bytes.length, user.username]);
    } catch (_) {
      file.deleteSync();
      rethrow;
    }
    return Response(201, body: jsonEncode(orderById(o['id'] as int)), headers: _json);
  });

  router.get('/orders/<id>/images/<image>', (Request request, String id, String image) {
    final denied = allow(request, radiologyViewers);
    if (denied != null) return denied;
    final a = db.select('SELECT * FROM radiology_images WHERE id = ? AND order_id = ?;',
        [int.tryParse(image), int.tryParse(id)]).firstOrNull;
    if (a == null) return notFound('File not found', code: 'not_found');
    final file = File(appDb.dataPath(['files', 'radiology', '${a['order_id']}', a['stored_name'] as String]));
    if (!file.existsSync()) return notFound('The file is missing on the server', code: 'not_found');
    final ascii = (a['file_name'] as String).replaceAll(RegExp(r'[^\x20-\x7E]'), '_');
    return Response.ok(file.readAsBytesSync(), headers: {
      'content-type': a['mime'] as String,
      'content-disposition':
          'attachment; filename="$ascii"; filename*=UTF-8\'\'${Uri.encodeComponent(a['file_name'] as String)}',
      'x-content-type-options': 'nosniff',
      'cache-control': 'no-store',
    });
  });

  return router;
}
