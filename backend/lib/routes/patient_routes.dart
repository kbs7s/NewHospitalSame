import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/patient.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';
import 'or_routes.dart' show finishSurgeryFor;
import 'print_routes.dart' show PendingPdf, looksLikePdf, printStationStatus, maxPrintBytes;
import '../utils/money.dart';
import '../utils/blood.dart' show bloodGroups;
import '../utils/edit_rules.dart';
import '../utils/notify.dart';

const _json = {'content-type': 'application/json'};

/// What PUT /api/patients/:pid may change: JSON field → column.
const editablePatientFields = {
  'pName': 'p_name',
  'healthNumber': 'health_number',
  'dt': 'dt',
  'pSex': 'p_sex',
  'pAge': 'p_age',
  'phone': 'phone',
  'momName': 'mom_name',
  'location': 'location',
  'doctorName': 'doctor_name',
  'drAnest': 'dr_anest',
  'surgType': 'surg_type',
  'state': 'state',
  'pWork': 'p_work',
  'summary1': 'summary1',
  'summary2': 'summary2',
  'nurseName': 'nurse_name',
  'notes': 'notes',
  'type': 'type',
  'consentSurgeryText': 'consent_surgery_text',
  'consentFamilyText': 'consent_family_text',
  'conditionDescription': 'condition_description',
  'alerts': 'alerts',
  'bloodGroup': 'blood_group',
};

/// Roles that see how much a patient still owes. Everyone else only
/// sees that something is unpaid.
const moneyRoles = ['Admin', 'Billing', 'Reception'];

/// Patients with what they still owe on open (unpaid / part-paid)
/// invoices. Use with `WHERE …` on columns of `p`.
const patientSelect = '''
  SELECT p.*,
    (SELECT COALESCE(SUM(i.total - i.paid), 0) FROM invoices i
       WHERE i.pid = p.pid AND i.status IN ('unpaid', 'partial')) AS balance_due,
    (SELECT COUNT(*) FROM charge_requests cr WHERE cr.pid = p.pid AND cr.status = 'open') AS open_charges,
    $_lastRound AS round_json,
    $_hasDocuments AS has_documents,
    $_surgeryStatus AS surgery_status,
    $_cathJson AS cath_json,
    $_insJson AS ins_json
  FROM patients p''';

/// 1.21.0: the resident doctor's latest round on the patient (the app
/// shows "examined" when its day is today).
const _lastRound = '''
    (SELECT json_object('day', w.day, 'note', w.note, 'by', w.examined_by, 'at', w.examined_at)
     FROM ward_rounds w WHERE w.pid = p.pid ORDER BY w.id DESC LIMIT 1)''';

/// 1.16.0: a cath patient's details, as one JSON value.
const _cathJson = '''
    (SELECT json_object('procedure', c.procedure, 'cardiologist', c.cardiologist, 'referrer', c.referrer,
       'weight', c.weight, 'creatinine', c.creatinine, 'contrastAllergy', c.contrast_allergy = 1, 'notes', c.notes)
     FROM patient_cath c WHERE c.pid = p.pid)''';

/// 1.16.0: the health-insurance case the patient was registered from.
const _insJson = '''
    (SELECT json_object('number', k.number, 'healthNo', k.health_no, 'total', k.total, 'dirPct', k.dir_pct,
       'dirShare', k.dir_share, 'patientShare', k.patient_share)
     FROM ins_cases k WHERE k.pid = p.pid AND k.deleted_at IS NULL ORDER BY k.id DESC LIMIT 1)''';

/// The cath procedures offered on the form; anything else is "other".
const cathProcedures = ['diagnostic', 'pci', 'other'];

/// The cath details in [v] (a JSON map from the app), cleaned.
Map<String, Object?>? cathFrom(Object? v) {
  if (v is! Map) return null;
  String? s(String k) => (v[k] as Object?)?.toString().trim().isEmpty ?? true ? null : '${v[k]}'.trim();
  return {
    'procedure': cathProcedures.contains(s('procedure')) ? s('procedure') : (s('procedure') == null ? null : 'other'),
    'cardiologist': s('cardiologist'),
    'referrer': s('referrer'),
    'weight': s('weight'),
    'creatinine': s('creatinine'),
    'contrastAllergy': v['contrastAllergy'] == true,
    'notes': s('notes'),
  };
}

/// The stored cath details of a `patientSelect` row (SQLite gives the
/// allergy as 0/1), or null.
Map<String, Object?>? storedCath(Object? json) {
  if (json is! String) return null;
  final m = (jsonDecode(json) as Map).cast<String, Object?>();
  return {...m, 'contrastAllergy': m['contrastAllergy'] == true || m['contrastAllergy'] == 1};
}

/// Saves (or replaces) [pid]'s cath details.
void saveCath(Database db, String pid, Map<String, Object?> c, String username) => db.execute('''
      INSERT INTO patient_cath (pid, procedure, cardiologist, referrer, weight, creatinine, contrast_allergy, notes, updated_by)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(pid) DO UPDATE SET procedure = excluded.procedure, cardiologist = excluded.cardiologist,
        referrer = excluded.referrer, weight = excluded.weight, creatinine = excluded.creatinine,
        contrast_allergy = excluded.contrast_allergy, notes = excluded.notes, updated_by = excluded.updated_by,
        updated_at = datetime('now');
    ''', [
      pid, c['procedure'], c['cardiologist'], c['referrer'], c['weight'], c['creatinine'],
      c['contrastAllergy'] == true ? 1 : 0, c['notes'], username,
    ]);

/// For the Floor board's surgery filter: 'done' (surgery finished),
/// 'waiting' (booked or on the Surgery board, not done yet) or 'none'.
const _surgeryStatus = '''
    (CASE
      WHEN COALESCE(p.time_out_surgery, '') != ''
        OR EXISTS (SELECT 1 FROM or_bookings b WHERE b.pid = p.pid AND b.status = 'done') THEN 'done'
      WHEN p.in_surgery = 1
        OR EXISTS (SELECT 1 FROM or_bookings b WHERE b.pid = p.pid AND b.status IN ('scheduled', 'in_progress'))
        THEN 'waiting'
      ELSE 'none' END)''';

/// The patient has a document or letter issued for them (a doctor's
/// document, or a Writer's letter about them).
const _hasDocuments = '''
    (EXISTS (SELECT 1 FROM patient_documents d WHERE d.pid = p.pid AND d.status = 'issued')
     OR EXISTS (SELECT 1 FROM letters l WHERE l.pid = p.pid AND l.status = 'issued'))''';

/// A patient as the API returns it, for [user]: the record plus
/// `unpaid` (for everyone, so all screens can mark who still has to
/// pay), `hasDocuments` (the mark for patients with a document or
/// letter issued) and `balanceDue` (only for [moneyRoles]).
Map<String, dynamic> patientJson(Row r, AppUser user) {
  final due = r['balance_due'] as int? ?? 0;
  Map? decode(String col) => r.containsKey(col) && r[col] is String ? jsonDecode(r[col] as String) as Map : null;
  final cath = r.containsKey('cath_json') ? storedCath(r['cath_json']) : null;
  final ins = decode('ins_json');
  final round = decode('round_json');
  return {
    ...Patient.fromRow(r).toJson(),
    'unpaid': due > 0,
    // 1.20.0: payment requests waiting for Billing ("عليه حساب").
    'openCharges': r['open_charges'] as int? ?? 0,
    'hasDocuments': r['has_documents'] == 1,
    'surgeryStatus': r['surgery_status'] ?? 'none',
    if (round != null) 'lastRound': round,
    if (moneyRoles.contains(user.role)) 'balanceDue': due,
    // 1.16.0: the cath details; the insurance case (its money only for
    // the roles that see money).
    if (cath != null) 'cath': cath,
    if (ins != null)
      'insCase': {
        for (final e in ins.entries)
          if (moneyRoles.contains(user.role) || user.role == 'Insurance' || e.key == 'number' || e.key == 'healthNo')
            e.key: e.value
      },
  };
}

/// 1.16.0: checks the insurance case a new patient is registered from:
/// it exists, isn't deleted or cancelled and isn't linked to someone else.
Response? checkInsCase(Database db, Object? number) {
  if (number == null) return null;
  final n = number is num ? number.toInt() : int.tryParse('$number');
  final k = n == null
      ? null
      : db.select('SELECT pid, status FROM ins_cases WHERE number = ? AND deleted_at IS NULL;', [n]).firstOrNull;
  if (k == null || k['status'] == 'ملغاة') {
    return apiError(404, 'ins_case_not_found', 'That insurance case was not found', {'number': '$number'});
  }
  if ((k['pid'] as String? ?? '').isNotEmpty) {
    return apiError(409, 'ins_case_taken', 'That insurance case is already registered to a patient',
        {'number': '$number'});
  }
  return null;
}

void linkInsCase(Database db, Object? number, String pid) {
  if (number == null) return;
  final n = number is num ? number.toInt() : int.parse('$number');
  db.execute("UPDATE ins_cases SET pid = ? WHERE number = ? AND (pid IS NULL OR pid = '');", [pid, n]);
}

/// Patients who are in the hospital now: not discharged, not removed.
const activePatientWhere = 'p.hidden = 0 AND p.discharged = 0';

/// Saves a new patient and their first history line ("Registered").
/// Run inside the caller's transaction, so both are saved or neither.
void insertPatient(Database db, Patient p, String username) {
  db.execute('''
    INSERT INTO patients (
      pid, p_name, health_number, dt, p_sex, p_age, phone, mom_name,
      location, doctor_name, dr_anest, surg_type, entered_by_user, state,
      time_in, time_in_surgery, time_out_surgery, time_out, p_work,
      summary1, summary2, nurse_name, room_number, floor, notes, hidden,
      type, stage, in_surgery, floor_entry_time, consent_surgery_text,
      consent_family_text, condition_description, alerts, created_at
    ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,
              datetime('now'));
  ''', [
    p.pid, p.pName, p.healthNumber, p.dt, p.pSex, p.pAge, p.phone,
    p.momName, p.location, p.doctorName, p.drAnest, p.surgType,
    username, p.state, DateTime.now().toIso8601String(),
    p.timeInSurgery, p.timeOutSurgery, p.timeOut, p.pWork, p.summary1,
    p.summary2, p.nurseName, p.roomNumber, p.floor, p.notes,
    p.hidden ? 1 : 0, p.type, p.stage, 1, p.floorEntryTime,
    p.consentSurgeryText, p.consentFamilyText, p.conditionDescription, p.alerts,
  ]);
  db.execute(
    'INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
    [
      p.pid,
      'Registered',
      'Surgery: ${p.surgType?.isNotEmpty == true ? p.surgType : '-'} · '
          'Doctor: ${p.doctorName?.isNotEmpty == true ? p.doctorName : '-'}',
      username,
    ],
  );
}

Router patientRoutes(AppDatabase appDb) {
  final db = appDb.db;
  final router = Router();

  Response? checkNewPatient(Patient p) {
    if (p.pid.trim().isEmpty) return badRequest('Patient ID is required', code: 'patient_id_required');
    // Patient IDs are generated on each device, so two devices can
    // (rarely) pick the same one — tell the app instead of a 500.
    if (db.select('SELECT 1 FROM patients WHERE pid = ?;', [p.pid]).isNotEmpty) {
      return apiError(409, 'patient_id_taken',
          'Patient ID ${p.pid} already exists — please save again.', {'pid': p.pid});
    }
    return null;
  }

  // GET /api/patients?inSurgery=true|false&q=searchtext
  // No inSurgery param returns everyone (used by the Floor tab and the
  // All Patients tab, since floor tracking applies regardless of
  // surgery status).
  router.get('/', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final inSurgery = request.url.queryParameters['inSurgery'];
    final q = request.url.queryParameters['q'];

    final where = <String>['hidden = 0'];
    final args = <Object?>[];

    if (inSurgery != null && inSurgery.isNotEmpty) {
      where.add('in_surgery = ?');
      args.add(inSurgery == 'true' ? 1 : 0);
      // A discharged patient is never on the live Surgery board.
      if (inSurgery == 'true') where.add('discharged = 0');
    }
    if (q != null && q.isNotEmpty) {
      where.add('(p_name LIKE ? OR pid LIKE ? OR phone LIKE ?)');
      args.addAll(['%$q%', '%$q%', '%$q%']);
    }

    final sql =
        '$patientSelect WHERE ${where.join(' AND ')} ORDER BY p.updated_at DESC;';
    final rows = db.select(sql, args);
    final patients = rows.map((r) => patientJson(r, user)).toList();

    return Response.ok(jsonEncode(patients), headers: _json);
  });

  // GET /api/patients/sync?since=<cursor>
  //
  // What the main screens show: patients in the hospital now (not
  // discharged, not removed). Without `since` (first load) it returns
  // all of them; with the `cursor` from the previous answer it returns
  // only patients that changed since then, plus the IDs of patients
  // who have left the active list since then (discharged or removed),
  // so the 10-second refresh moves a few rows instead of everyone.
  //
  //   { "cursor": 1234, "full": true|false,
  //     "patients": [ ...changed or all active patients... ],
  //     "removed": [ "pid", ... ] }
  //
  // A cursor the server doesn't know (e.g. after a database restore)
  // gets a full answer, and the app starts over from it.
  router.get('/sync', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    final cursor = db.select('SELECT COALESCE(MAX(change_seq), 0) AS c FROM patients;').first['c'] as int;
    final since = int.tryParse(request.url.queryParameters['since'] ?? '');
    final full = since == null || since > cursor;

    final patients = <Map<String, dynamic>>[];
    final removed = <String>[];
    if (full) {
      for (final r in db.select('$patientSelect WHERE $activePatientWhere ORDER BY p.updated_at DESC;')) {
        patients.add(patientJson(r, user));
      }
    } else {
      final rows = db.select(
          '$patientSelect WHERE p.change_seq > ? AND p.change_seq <= ? ORDER BY p.updated_at DESC;',
          [since, cursor]);
      for (final r in rows) {
        if (r['hidden'] == 0 && r['discharged'] == 0) {
          patients.add(patientJson(r, user));
        } else {
          removed.add(r['pid'] as String);
        }
      }
    }
    return Response.ok(
        jsonEncode({'cursor': cursor, 'full': full, 'patients': patients, 'removed': removed}),
        headers: _json);
  });

  // GET /api/patients/search?q=&stay=&surgery=&room=&sex=&doctor=&type=&sort=&limit=&offset=
  //
  // All Patients: the whole register (including discharged patients),
  // filtered and paged on the server, 50 at a time by default. `q`
  // matches name, patient ID, phone or doctor.
  //   stay     active (default) | discharged | all
  //   surgery  all | inSurgery | finished
  //   room     all | assigned | unassigned
  //   sort     newest (default) | oldest | nameAsc | nameDesc
  // Paging headers: see utils/paging.dart.
  router.get('/search', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    final q = request.url.queryParameters;
    final page = Paging.of(request, defaultLimit: 50, maxLimit: 1000);

    final where = <String>['p.hidden = 0'];
    final args = <Object?>[];
    switch (q['stay'] ?? 'active') {
      case 'active':
        where.add('p.discharged = 0');
      case 'discharged':
        where.add('p.discharged = 1');
    }
    switch (q['surgery']) {
      case 'inSurgery':
        where.add('p.in_surgery = 1');
      case 'finished':
        where.add('p.in_surgery = 0');
    }
    const hasRoom = "(COALESCE(p.room_number, '') != '' OR COALESCE(p.floor, '') != '')";
    switch (q['room']) {
      case 'assigned':
        where.add(hasRoom);
      case 'unassigned':
        where.add('NOT $hasRoom');
    }
    for (final (param, column) in [('sex', 'p_sex'), ('doctor', 'doctor_name'), ('type', 'type')]) {
      final v = q[param];
      if (v != null && v.isNotEmpty && v != 'all') {
        where.add('p.$column = ?');
        args.add(v);
      }
    }
    final text = q['q']?.trim() ?? '';
    if (text.isNotEmpty) {
      where.add('(p.p_name LIKE ? OR p.pid LIKE ? OR p.phone LIKE ? OR p.doctor_name LIKE ?)');
      args.addAll(List.filled(4, '%$text%'));
    }
    final order = switch (q['sort']) {
      'oldest' => 'p.pid ASC',
      'nameAsc' => 'p.p_name COLLATE NOCASE ASC, p.pid DESC',
      'nameDesc' => 'p.p_name COLLATE NOCASE DESC, p.pid DESC',
      _ => 'p.pid DESC', // IDs are time-based: newest first
    };
    final filter = where.join(' AND ');
    final total = db.select('SELECT COUNT(*) AS n FROM patients p WHERE $filter;', args).first['n'] as int;
    final rows = db.select('$patientSelect WHERE $filter ORDER BY $order ${page.sql};', [...args, ...page.args]);
    return page.respond([for (final r in rows) patientJson(r, user)], total);
  });

  // GET /api/patients/doctor-names — every doctor named on a patient,
  // for the All Patients doctor filter.
  router.get('/doctor-names', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    final rows = db.select('''
      SELECT DISTINCT doctor_name FROM patients
      WHERE hidden = 0 AND COALESCE(doctor_name, '') != '' ORDER BY doctor_name;
    ''');
    return Response.ok(jsonEncode([for (final r in rows) r['doctor_name']]), headers: _json);
  });

  // GET /api/patients/lookup?q=  — just enough to pick a patient and put
  // them on a letter (name, ID, age, sex, room, admission/discharge
  // dates) and nothing medical or financial. The Writer role uses this
  // instead of the patient list. At most 50, newest first.
  router.get('/lookup', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    final q = request.url.queryParameters['q']?.trim() ?? '';
    final rows = db.select('''
      SELECT p.pid, p.p_name, p.p_age, p.p_sex, p.doctor_name, p.room_number, p.floor, p.time_in, p.time_out,
        p.discharged, p.p_work, p.location, $_hasDocuments AS has_documents
      FROM patients p
      WHERE p.hidden = 0 AND (? = '' OR p.p_name LIKE ? OR p.pid LIKE ?)
      ORDER BY p.updated_at DESC LIMIT 50;
    ''', [q, '%$q%', '%$q%']);
    return Response.ok(
        jsonEncode([
          for (final r in rows)
            {
              'pid': r['pid'],
              'pName': r['p_name'],
              'pAge': r['p_age'],
              'pSex': r['p_sex'],
              'doctorName': r['doctor_name'],
              'roomNumber': r['room_number'],
              'floor': r['floor'],
              'timeIn': r['time_in'],
              'timeOut': r['time_out'],
              'discharged': r['discharged'] == 1,
              'hasDocuments': r['has_documents'] == 1,
              // 1.13.0: the job and address go on a sick-leave letter.
              'pWork': r['p_work'],
              'location': r['location'],
            }
        ]),
        headers: _json);
  });

  // GET /api/patients/:pid
  router.get('/<pid>', (Request request, String pid) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final rows = db.select('$patientSelect WHERE p.pid = ?;', [pid]);
    if (rows.isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    return Response.ok(jsonEncode(patientJson(rows.first, user)),
        headers: _json);
  });

  /// A new patient: the nurses and room managers, and their doctor.
  void notifyAdmitted(Patient p, String actor) {
    notifyRoles(db, 'patient_admitted', actor: actor, pid: p.pid, params: {'name': p.pName});
    notifyDoctor(db, 'patient_assigned', p.doctorName, actor: actor, pid: p.pid, params: {'name': p.pName});
  }

  // POST /api/patients  (create new patient — appears immediately in
  // both the Surgery tab (in_surgery=1) and the Floor tab (everyone
  // shows there so a room can be assigned whenever ready), matching
  // the parallel-tracking workflow rather than a single-file queue.)
  router.post('/', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!['Admin', 'Reception'].contains(user.role)) return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    final p = Patient.fromJson(body.cast<String, dynamic>());
    final problem = checkNewPatient(p) ?? checkInsCase(db, body['insCaseNumber']);
    if (problem != null) return problem;
    final cath = cathFrom(body['cath']);

    // The patient and their "Registered" history line, together.
    inTransaction(db, () {
      insertPatient(db, p, user.username);
      if (cath != null) saveCath(db, p.pid, cath, user.username);
      linkInsCase(db, body['insCaseNumber'], p.pid);
      logAdminEdit(db, user, 'patient', p.pid, 'registered', pid: p.pid);
      notifyAdmitted(p, user.username);
    });
    final rows = db.select('$patientSelect WHERE p.pid = ?;', [p.pid]);
    return Response(201,
        body: jsonEncode(patientJson(rows.first, user)), headers: _json);
  });

  // POST /api/patients/register
  //   { "patient": {...},
  //     "paper": { "pdf": "<base64>", "print": true }?,
  //     "whatsapp": [ { "recipientNumber": "...", "message": "..." } ]? }
  //
  // A new registration as ONE save: the patient, their first history
  // line, the registration paper's archive copy and print job (as
  // Admin's Printing & PDFs switches say), and any WhatsApp log lines.
  // If any part fails, nothing is kept, not even the PDF file.
  //
  //   201 { "patient": {...}, "paper": { "archived", "jobId", "station" } | null }
  router.post('/register', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!['Admin', 'Reception'].contains(user.role)) return forbidden();

    final body = (jsonDecode(await request.readAsString()) as Map).cast<String, dynamic>();
    final patientBody = body['patient'];
    if (patientBody is! Map) return badRequest('patient is required', code: 'invalid_input');
    final p = Patient.fromJson(patientBody.cast<String, dynamic>());
    final problem = checkNewPatient(p) ?? checkInsCase(db, patientBody['insCaseNumber']);
    if (problem != null) return problem;
    final cath = cathFrom(patientBody['cath']);

    List<int>? pdf;
    var wantPrint = false;
    final paper = body['paper'];
    if (paper is Map && paper['pdf'] is String) {
      try {
        pdf = base64.decode(paper['pdf'] as String);
      } on FormatException {
        return badRequest('paper.pdf must be base64', code: 'invalid_input');
      }
      if (pdf.length > maxPrintBytes) {
        return apiError(413, 'file_too_large', 'Files must be 20 MB or smaller', {'mb': 20});
      }
      if (!looksLikePdf(pdf)) return badRequest('Only PDF files can be printed or saved', code: 'file_type_invalid');
      wantPrint = paper['print'] == true;
    }
    final whatsapp = [
      for (final w in (body['whatsapp'] as List?) ?? const [])
        if (w is Map && (w['recipientNumber'] as String?)?.isNotEmpty == true)
          (w['recipientNumber'] as String, (w['message'] as String?) ?? ''),
    ];

    final stored = pdf == null
        ? null
        : PendingPdf.write(appDb, bytes: pdf, kind: 'registration', pid: p.pid, ref: p.pid, wantPrint: wantPrint);
    try {
      inTransaction(db, () {
        insertPatient(db, p, user.username);
        if (cath != null) saveCath(db, p.pid, cath, user.username);
        linkInsCase(db, patientBody['insCaseNumber'], p.pid);
        logAdminEdit(db, user, 'patient', p.pid, 'registered', pid: p.pid);
        notifyAdmitted(p, user.username);
        stored?.record(db, user.username);
        for (final (number, message) in whatsapp) {
          db.execute('INSERT INTO whatsapp_log (pid, recipient_number, message, sent_by) VALUES (?, ?, ?, ?);',
              [p.pid, number, message, user.username]);
        }
      });
    } catch (_) {
      stored?.discard();
      rethrow;
    }
    final rows = db.select('$patientSelect WHERE p.pid = ?;', [p.pid]);
    return Response(201,
        body: jsonEncode({
          'patient': patientJson(rows.first, user),
          'paper': stored == null ? null : {...stored.toJson(), 'station': printStationStatus(appDb)},
        }),
        headers: _json);
  });

  // PUT /api/patients/:pid  (edit fields — only the fields present in
  // the body change. Does not touch in_surgery, room/floor,
  // floor_entry_time or hidden; those change only through the
  // dedicated endpoints below.)
  //
  // If the body carries the patient's `updatedAt` as the app loaded it
  // and someone else has saved the patient since, nothing is changed
  // and the answer is 409 patient_changed, so the app can reload
  // instead of silently overwriting the other person's edit. Older
  // apps that don't send `updatedAt` keep working as before.
  //
  // 1.10.0: who may change which field (utils/edit_rules.dart) — patient
  // information: Reception; the registration's clinical text: Doctor and
  // Reception. Only fields whose value changes count, so a form that
  // sends everything back still saves its own part. Admin may change
  // anything; that is logged.
  router.put('/<pid>', (Request request, String pid) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!['Admin', 'Reception', 'Doctor', ...roomAssigners, 'Billing', 'Lab', 'Writer', 'Member', 'Radiology'].contains(user.role)) {
      return forbidden();
    }

    final current = db.select('SELECT * FROM patients WHERE pid = ?;', [pid]);
    if (current.isEmpty) return notFound('Patient not found', code: 'patient_not_found');

    final body = (jsonDecode(await request.readAsString()) as Map).cast<String, dynamic>();
    final seen = body['updatedAt'];
    // Read again after the await: another save may have landed meanwhile.
    final latest = db.select('SELECT updated_at FROM patients WHERE pid = ?;', [pid]).first['updated_at'];
    if (seen is String && seen != latest) {
      return apiError(409, 'patient_changed',
          'Someone else changed this patient — reload and try again', {'pid': pid});
    }

    String? norm(Object? v) => (v as String?)?.trim().isEmpty ?? true ? null : (v as String).trim();
    final changed = [
      for (final MapEntry(key: field, value: column) in editablePatientFields.entries)
        if (body.containsKey(field) && norm(body[field]) != norm(current.first[column])) field
    ];
    // 1.16.0: a cath patient's details are clinical text (Doctor and
    // Reception, and Admin).
    final cath = cathFrom(body['cath']);
    final oldCath = storedCath(db.select('$patientSelect WHERE p.pid = ?;', [pid]).first['cath_json']);
    final cathChanged = cath != null && jsonEncode(cath) != jsonEncode(oldCath);
    if (cathChanged) changed.add('cath');
    final locked = lockedPatientFields(user, changed);
    if (locked.isNotEmpty) return fieldLocked(locked);
    changed.remove('cath');
    if (changed.contains('bloodGroup') && norm(body['bloodGroup']) != null && !bloodGroups.contains(norm(body['bloodGroup']))) {
      return badRequest('Unknown blood group', code: 'invalid_input');
    }

    final sets = <String>[];
    final args = <Object?>[];
    for (final MapEntry(key: field, value: column) in editablePatientFields.entries) {
      if (!changed.contains(field)) continue;
      sets.add('$column = ?');
      args.add(body[field] as String?);
    }
    if (cathChanged) {
      inTransaction(db, () {
        saveCath(db, pid, cath, user.username);
        logAdminEdit(db, user, 'patient', pid, 'cath', pid: pid);
      });
    }
    if (sets.isNotEmpty) {
      inTransaction(db, () {
        db.execute('UPDATE patients SET ${sets.join(', ')}, updated_at = $patientStamp WHERE pid = ?;',
            [...args, pid]);
        logAdminEdit(db, user, 'patient', pid, changed.join(', '), pid: pid);
        // A new treating doctor hears about their patient.
        if (changed.contains('doctorName')) {
          notifyDoctor(db, 'patient_assigned', body['doctorName'] as String?, actor: user.username, pid: pid);
        }
      });
    }

    final rows = db.select('$patientSelect WHERE p.pid = ?;', [pid]);
    return Response.ok(jsonEncode(patientJson(rows.first, user)),
        headers: _json);
  });

  // POST /api/patients/:pid/finish-surgery
  // Marks a patient as no longer actively in surgery — hides them from
  // the Surgery tab and stamps the surgery end time. Does not affect
  // their floor/room tracking at all.
  router.post('/<pid>/finish-surgery', (Request request, String pid) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!['Admin', 'Doctor'].contains(user.role)) return forbidden();

    if (db.select('SELECT 1 FROM patients WHERE pid = ?;', [pid]).isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    // Also completes the patient's in-progress operating-room booking.
    inTransaction(db, () {
      finishSurgeryFor(db, pid, user.username);
      logAdminEdit(db, user, 'surgery', pid, 'surgery finished', pid: pid);
    });
    final rows = db.select('$patientSelect WHERE p.pid = ?;', [pid]);
    return Response.ok(jsonEncode(patientJson(rows.first, user)),
        headers: _json);
  });

  // POST /api/patients/:pid/assign-floor   { "roomNumber": "12", "floor": "3rd" }
  // Saves the room/floor and automatically stamps the time it was
  // entered — used from the Floor tab's inline assignment form.
  router.post('/<pid>/assign-floor', (Request request, String pid) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    // Room and bed assignment and transfers: Nurse and Room manager.
    if (user.role != 'Admin' && !roomAssigners.contains(user.role)) return fieldLocked(const ['roomNumber', 'floor']);

    final body = jsonDecode(await request.readAsString()) as Map;
    final roomNumber = body['roomNumber'] as String?;
    final floor = body['floor'] as String?;

    if (db.select('SELECT 1 FROM patients WHERE pid = ?;', [pid]).isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    final before = db.select('SELECT room_number, floor FROM patients WHERE pid = ?;', [pid]).first;
    final hadRoom = (before['room_number'] as String? ?? '').isNotEmpty;
    // The room, its history line and the stay's room charges are saved together.
    inTransaction(db, () {
      db.execute('''
        UPDATE patients
        SET room_number = ?, floor = ?, floor_entry_time = datetime('now'),
            updated_at = $patientStamp
        WHERE pid = ?;
      ''', [roomNumber, floor, pid]);
      db.execute(
        'INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
        [pid, 'Room assigned', 'Room ${roomNumber ?? '-'} · Floor ${floor ?? '-'}', user.username],
      );
      logAdminEdit(db, user, 'room', pid, 'Room ${roomNumber ?? '-'} · Floor ${floor ?? '-'}', pid: pid);
      notifyRoles(db, hadRoom ? 'transfer' : 'room_assigned', actor: user.username, pid: pid, params: {
        'room': roomNumber,
        'floor': floor,
        if (hadRoom) 'fromRoom': before['room_number'],
        if (hadRoom) 'fromFloor': before['floor'],
      });
      syncStayCharges(db, pid, username: user.username);
    });
    final rows = db.select('$patientSelect WHERE p.pid = ?;', [pid]);
    return Response.ok(jsonEncode(patientJson(rows.first, user)),
        headers: _json);
  });

  // POST /api/patients/:pid/discharge  (Nurse or Admin only)
  // Marks the patient's treatment as finished and sends them home.
  // This does NOT hide the record — unlike DELETE below, a discharged
  // patient stays fully visible and searchable in All Patients
  // forever, just filtered out of the active Floor/Surgery boards.
  router.post('/<pid>/discharge', (Request request, String pid) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!['Admin', 'Nurse'].contains(user.role)) return forbidden();

    if (db.select('SELECT 1 FROM patients WHERE pid = ?;', [pid]).isEmpty) {
      return notFound('Patient not found', code: 'patient_not_found');
    }
    // Discharge clearance (براءة ذمة): with Admin's setting on, a patient
    // whose own share is still unpaid (after deposits) leaves only with
    // Billing's or Admin's approval and reason. Insurers' balances don't
    // block. Admin may approve here, with a reason.
    final raw = await request.readAsString();
    final body = raw.trim().isEmpty ? const {} : jsonDecode(raw) as Map;
    syncStayCharges(db, pid, username: user.username);
    final owed = patientMoney(db, pid).net;
    final blocked = blockDischarge(db) && owed > 0;
    final approval = blocked
        ? db.select('SELECT id FROM discharge_approvals WHERE pid = ? AND used_at IS NULL ORDER BY id DESC LIMIT 1;', [pid])
        : const <Row>[];
    final adminReason = user.role == 'Admin' ? (body['approvalReason'] as String?)?.trim() : null;
    if (blocked && approval.isEmpty && (adminReason == null || adminReason.isEmpty)) {
      // Billing can settle or allow it; Admin can override.
      final day = DateTime.now().toIso8601String().substring(0, 10);
      notifyRoles(db, 'discharge_blocked', actor: user.username, pid: pid, ref: 'blocked:$pid:$day', params: {'owed': owed});
      notifyRoles(db, 'discharge_override', actor: user.username, pid: pid, ref: 'blocked:$pid:$day', params: {'owed': owed});
      return apiError(409, 'discharge_blocked', 'The patient still owes $owed — Billing or Admin must approve',
          {'owed': owed});
    }
    // Discharge, the final stay invoice, the approval used, the history
    // line and closing their tasks happen together.
    inTransaction(db, () {
      if (blocked) {
        if (approval.isNotEmpty) {
          db.execute("UPDATE discharge_approvals SET used_at = datetime('now') WHERE id = ?;", [approval.first['id']]);
        } else {
          db.execute(
              "INSERT INTO discharge_approvals (pid, owed, reason, approved_by, used_at) VALUES (?, ?, ?, ?, datetime('now'));",
              [pid, owed, adminReason, user.username]);
          billingAudit(db, null, 'Discharge approved with balance', '$pid · $owed · $adminReason', user.username);
        }
      }
      // 1.24.3: the room is cleared at discharge; it stays in the history.
      final room = db.select('SELECT room_number, floor FROM patients WHERE pid = ?;', [pid]).first;
      final hadRoom = (room['room_number'] as String? ?? '').isNotEmpty;
      db.execute('''
        UPDATE patients
        SET discharged = 1, in_surgery = 0, room_number = NULL, floor = NULL,
            time_out_surgery = COALESCE(time_out_surgery, CASE WHEN in_surgery = 1 THEN datetime('now') END),
            time_out = datetime('now'), updated_at = $patientStamp
        WHERE pid = ?;
      ''', [pid]);
      db.execute(
        'INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
        [pid, 'Discharged', hadRoom ? 'Room ${room['room_number']} · Floor ${room['floor'] ?? '-'}' : null, user.username],
      );
      logAdminEdit(db, user, 'discharge', pid, 'discharged', pid: pid);
      if (hadRoom) {
        notifyRoles(db, 'bed_to_clean', actor: user.username, pid: pid,
            params: {'room': room['room_number'], 'floor': room['floor']});
      }
      // Nothing left for the nurses to do for someone who went home.
      db.execute('''
        UPDATE nurse_tasks SET status = 'closed', closed_reason = 'discharged',
          done_by = ?, done_at = datetime('now')
        WHERE pid = ? AND status = 'open';
      ''', [user.username, pid]);
      // The stay's charges up to today become a final invoice.
      final finalId = finalizeStay(db, pid, user.username);
      if (finalId != null) {
        final number = db.select('SELECT number FROM invoices WHERE id = ?;', [finalId]).first['number'];
        notifyRoles(db, 'stay_invoice_final', actor: user.username, pid: pid,
            ref: 'invoice:$finalId', params: {'invoice': finalId, 'number': number});
      }
    });
    final rows = db.select('$patientSelect WHERE p.pid = ?;', [pid]);
    return Response.ok(jsonEncode(patientJson(rows.first, user)),
        headers: _json);
  });
  router.delete('/<pid>', (Request request, String pid) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final exists = db.select('SELECT 1 FROM patients WHERE pid = ?;', [pid]);
    if (exists.isEmpty) return notFound('Patient not found', code: 'patient_not_found');

    // Hiding and its history line are saved together.
    inTransaction(db, () {
      db.execute('UPDATE patients SET hidden = 1, updated_at = $patientStamp WHERE pid = ?;', [pid]);
      db.execute(
        'INSERT INTO patient_movements (pid, action, username) VALUES (?, ?, ?);',
        [pid, 'Removed', user.username],
      );
    });
    return Response.ok('{"ok":true}', headers: _json);
  });

  // GET /api/patients/:pid/movements — the full timestamped history
  // for one patient (registered, room assigned, surgery finished, etc).
  router.get('/<pid>/movements', (Request request, String pid) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();

    final rows = db.select(
      'SELECT * FROM patient_movements WHERE pid = ? ORDER BY timestamp DESC;',
      [pid],
    );
    final movements = rows
        .map((r) => {
              'id': r['id'],
              'pid': r['pid'],
              'action': r['action'],
              'details': r['details'],
              'username': r['username'],
              'timestamp': r['timestamp'],
            })
        .toList();
    return Response.ok(jsonEncode(movements), headers: _json);
  });

  return router;
}
