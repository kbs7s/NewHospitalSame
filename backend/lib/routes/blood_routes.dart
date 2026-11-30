import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/blood.dart';
import '../utils/money.dart';
import '../utils/notify.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// Who does the blood bank's work (add bags, daily check, crossmatch,
/// issue, discard); Admin also the settings and the import. 1.16.0: the
/// blood bank is the Lab's and Admin's only.
const bloodWorkers = ['Admin', 'Lab'];

/// Who may look at the blood bank: stock, alerts, the lists.
const bloodViewers = bloodWorkers;

/// Who asks for blood for a patient, from the patient record (1.16.0:
/// the doctors), and may see that patient's blood requests and bags.
const bloodRequesters = ['Admin', 'Doctor', 'ResidentDoctor'];

/// The patient record's blood section: the blood bank plus requesters.
const bloodPatientViewers = [...bloodViewers, 'Doctor', 'ResidentDoctor'];

/// The blood bank (مصرف الدم, 1.11.0), rebuilt from the hospital's
/// "Blood Bank Manager" with the data on the server and real patients.
///
///   GET  /api/blood/dashboard
///   GET  /api/blood/units?status=&group=&component=&q=&pid=
///   GET  /api/blood/units/by-no/:no
///   POST /api/blood/units                { unitNo, component, group, expiry, collectedOn?, receivedOn?, volume?, location?, source? }
///   POST /api/blood/units/:id/discard    { reason, note? }
///   POST /api/blood/units/:id/clear-flag
///   POST /api/blood/units/:id/issue      { pid, patientGroup?, ward?, receivedBy }  (FFP, PLT, CRYO only)
///   GET  /api/blood/checks               POST { fridge, freezer?, results: [{unitId, result}] }
///   GET  /api/blood/crossmatches?status=&pid=
///   POST /api/blood/crossmatches         { unitId, pid, patientGroup, method, result, note?, ward? }
///   POST /api/blood/crossmatches/:id/cancel
///   POST /api/blood/crossmatches/:id/issue { receivedBy, ward? }
///   GET  /api/blood/requests?status=&pid=   POST { pid, component, bags, urgency, note? }
///   POST /api/blood/requests/:id/cancel  { reason }
///   GET  /api/blood/patients/:pid        group, requests, crossmatches, bags received
///   GET  /api/blood/settings             PUT (Admin)
///   GET  /api/blood/log                  (Admin) every action
///   POST /api/blood/import               (Admin) { data, dryRun } a Blood Bank Manager backup
///   POST /api/blood/emergency            (1.18.0) { unitId, pid, patientGroup, doctor, receivedBy, ward? }
Router bloodRoutes(Database db) {
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r, List<String> roles) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!roles.contains(u.role)) return forbidden();
    return null;
  }

  Future<Map> body(Request r) async {
    final raw = await r.readAsString();
    return raw.trim().isEmpty ? const {} : jsonDecode(raw) as Map;
  }

  void log(String user, String action, {String? unitNo, String? pid, String? details}) => db.execute(
      'INSERT INTO blood_log (username, action, unit_no, pid, details) VALUES (?, ?, ?, ?, ?);',
      [user, action, unitNo, pid, details]);

  Row? patient(String pid) =>
      db.select('SELECT pid, p_name, blood_group, room_number, floor, doctor_name FROM patients WHERE pid = ? AND hidden = 0;', [pid])
          .firstOrNull;

  String? wardOf(Row p) => (p['room_number'] as String? ?? '').isEmpty ? null : '${p['room_number']} · ${p['floor'] ?? ''}';

  Map<String, dynamic> unitJson(Row u) {
    final xm = u['status'] == 'reserved'
        ? db.select('''
            SELECT x.id, x.pid, COALESCE(p.p_name, x.patient_name) AS name, x.patient_group, x.done_at FROM blood_crossmatches x
            LEFT JOIN patients p ON p.pid = x.pid WHERE x.unit_id = ? AND x.status = 'reserved' ORDER BY x.id DESC LIMIT 1;
          ''', [u['id']]).firstOrNull
        : null;
    return {
      'id': u['id'],
      'unitNo': u['unit_no'],
      'component': u['component'],
      'group': u['blood_group'],
      'collectedOn': u['collected_on'],
      'expiry': u['expiry'],
      'daysLeft': daysLeft(u['expiry'] as String),
      'volume': u['volume'],
      'location': u['location'],
      'source': u['source'],
      'status': u['status'],
      'state': unitState(u),
      'usable': usable(u),
      'flagReason': u['flag_reason'],
      'receivedBy': u['received_by'],
      'receivedAt': u['received_at'],
      'receivedOn': u['received_on'],
      'issuedPid': u['issued_pid'],
      'issuedName': u['issued_name'] ?? (u['issued_pid'] == null ? null : patient(u['issued_pid'] as String)?['p_name']),
      'issuedWard': u['issued_ward'],
      'issuedToNurse': u['issued_to_nurse'],
      'issuedBy': u['issued_by'],
      'issuedAt': u['issued_at'],
      'discardReason': u['discard_reason'],
      'discardNote': u['discard_note'],
      'discardedBy': u['discarded_by'],
      'discardedAt': u['discarded_at'],
      if (xm != null)
        'crossmatch': {'id': xm['id'], 'pid': xm['pid'], 'patientName': xm['name'], 'patientGroup': xm['patient_group'], 'at': xm['done_at']},
    };
  }

  Map<String, dynamic> xmJson(Row x) => {
        'id': x['id'],
        'unitId': x['unit_id'],
        'unitNo': x['unit_no'],
        'component': x['component'],
        'bagGroup': x['blood_group'],
        'expiry': x['expiry'],
        'pid': x['pid'],
        'patientName': x['p_name'] ?? x['patient_name'],
        'patientGroup': x['patient_group'],
        'method': x['method'],
        'result': x['result'],
        'status': x['status'],
        'note': x['note'],
        'ward': x['ward'],
        'doneBy': x['done_by'],
        'doneAt': x['done_at'],
        'validUntil': () {
          final at = DateTime.tryParse('${(x['done_at'] as String).replaceFirst(' ', 'T')}Z');
          return at == null ? null : sqliteUtc(at.add(Duration(hours: bloodSettings(db).xmValidHours)));
        }(),
        'closedBy': x['closed_by'],
        'closedAt': x['closed_at'],
      };

  const xmSelect = '''
    SELECT x.*, u.unit_no, u.component, u.blood_group, u.expiry, p.p_name FROM blood_crossmatches x
    JOIN blood_units u ON u.id = x.unit_id LEFT JOIN patients p ON p.pid = x.pid
  ''';

  Map<String, dynamic> requestJson(Row r) => {
        'id': r['id'],
        'pid': r['pid'],
        'patientName': r['p_name'],
        'room': r['room_number'],
        'floor': r['floor'],
        'patientGroup': r['blood_group'],
        'component': r['component'],
        'bags': r['bags'],
        'issued': r['issued'],
        'urgency': r['urgency'],
        'note': r['note'],
        'status': r['status'],
        'requestedBy': r['requested_by'],
        'requestedAt': r['requested_at'],
        'closedBy': r['closed_by'],
        'closedAt': r['closed_at'],
        'cancelReason': r['cancel_reason'],
      };

  const requestSelect = '''
    SELECT r.*, p.p_name, p.room_number, p.floor, p.blood_group FROM blood_requests r LEFT JOIN patients p ON p.pid = r.pid
  ''';

  Row? unitById(String id) => db.select('SELECT * FROM blood_units WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
  Map<String, dynamic> unitOut(int id) => unitJson(db.select('SELECT * FROM blood_units WHERE id = ?;', [id]).first);

  /// The patient's recorded group must match: a different group is
  /// refused, an empty one is filled by the first crossmatch or issue.
  Response? checkGroup(Row p, String group) {
    final recorded = p['blood_group'] as String?;
    if (recorded != null && recorded.isNotEmpty && recorded != group) {
      return apiError(409, 'blood_group_mismatch',
          'The patient\'s record says $recorded, not $group — check the group before going on',
          {'recorded': recorded, 'given': group});
    }
    return null;
  }

  void fillGroup(Row p, String group, AppUser user) {
    if ((p['blood_group'] as String? ?? '').isNotEmpty) return;
    db.execute('UPDATE patients SET blood_group = ?, updated_at = $patientStamp WHERE pid = ?;', [group, p['pid']]);
    db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
        [p['pid'], 'Blood group recorded', group, user.username]);
  }

  /// An issued bag counts towards the patient's open request for that
  /// component (urgent ones first); the request is done when all its
  /// bags are issued.
  void countIssue(String pid, String component, AppUser user) {
    final r = db.select('''
      SELECT * FROM blood_requests WHERE pid = ? AND component = ? AND status = 'open'
      ORDER BY CASE urgency WHEN 'emergency' THEN 0 WHEN 'urgent' THEN 1 ELSE 2 END, id LIMIT 1;
    ''', [pid, component]).firstOrNull;
    if (r == null) return;
    final issued = (r['issued'] as int) + 1;
    final done = issued >= (r['bags'] as int);
    db.execute('''
      UPDATE blood_requests SET issued = ?, status = ?, closed_by = CASE WHEN ? THEN ? ELSE closed_by END,
        closed_at = CASE WHEN ? THEN datetime('now') ELSE closed_at END WHERE id = ?;
    ''', [issued, done ? 'done' : 'open', done ? 1 : 0, user.username, done ? 1 : 0, r['id']]);
  }

  /// The bag leaves the bank for the patient: the record, the request,
  /// the stay invoice (if a price is linked) and the history.
  void issue(Row u, Row p, String group, String? ward, String receivedBy, AppUser user) {
    db.execute('''
      UPDATE blood_units SET status = 'issued', issued_pid = ?, issued_group = ?, issued_ward = ?, issued_to_nurse = ?,
        issued_by = ?, issued_at = datetime('now') WHERE id = ?;
    ''', [p['pid'], group, ward, receivedBy, user.username, u['id']]);
    fillGroup(p, group, user);
    countIssue(p['pid'] as String, u['component'] as String, user);
    db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
        [p['pid'], 'Blood issued', '${u['unit_no']} · ${u['component']} ${u['blood_group']}', user.username]);
    log(user.username, 'issue', unitNo: u['unit_no'] as String, pid: p['pid'] as String,
        details: '${u['component']} ${u['blood_group']} → ${p['p_name']} ($group)${ward == null ? '' : ', $ward'}, received by $receivedBy');
    syncStayCharges(db, p['pid'] as String, username: user.username);
  }

  // ------------------------------------------------------------ dashboard

  router.get('/dashboard', (Request request) {
    final denied = allow(request, bloodViewers);
    if (denied != null) return denied;
    final s = bloodSettings(db);
    final units = db.select("SELECT * FROM blood_units WHERE status IN ('available', 'reserved') ORDER BY expiry, id;");
    final avail = units.where(usable).toList();
    final counts = usableCounts(db);
    final check = todaysCheck(db);
    final days = [for (var i = 6; i >= 0; i--) localDay(DateTime.now().subtract(Duration(days: i)))];
    int on(String col, String day) {
      var n = 0;
      for (final r in db.select('SELECT $col AS at FROM blood_units WHERE $col IS NOT NULL AND $col >= ?;',
          [sqliteUtc(DateTime.now().subtract(const Duration(days: 8)))])) {
        final t = DateTime.tryParse('${(r['at'] as String).replaceFirst(' ', 'T')}Z');
        if (t != null && localDay(t) == day) n++;
      }
      return n;
    }

    return Response.ok(
        jsonEncode({
          'available': avail.length,
          'reserved': units.where((u) => u['status'] == 'reserved').length,
          'soon': avail.where((u) => daysLeft(u['expiry'] as String) <= (s.warnDays[u['component']] ?? 0)).length,
          'todayCheck': check == null
              ? null
              : {'fridge': check['fridge'], 'freezer': check['freezer'], 'doneBy': check['done_by'], 'doneAt': check['done_at']},
          'stock': {
            for (final c in bloodComponents)
              c: {
                for (final g in bloodGroups)
                  g: {'n': counts[c]![g], 'min': s.minFor(c, g), 'level': stockLevel(counts[c]![g]!, s.minFor(c, g))}
              }
          },
          'useFirst': [for (final u in avail.take(6)) unitJson(u)],
          'waiting': [for (final x in db.select("$xmSelect WHERE x.status = 'reserved' ORDER BY x.done_at;")) xmJson(x)],
          'openRequests': db.select("SELECT COUNT(*) AS n FROM blood_requests WHERE status = 'open';").first['n'],
          'activity': [
            for (final d in days)
              {'day': d, 'received': on('received_at', d), 'issued': on('issued_at', d), 'discarded': on('discarded_at', d)}
          ],
          'alerts': bloodAlerts(db),
        }),
        headers: _json);
  });

  // --------------------------------------------------------------- bags

  router.get('/units', (Request request) {
    final denied = allow(request, bloodViewers);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>['1 = 1'];
    final args = <Object?>[];
    if (q['group']?.isNotEmpty ?? false) {
      where.add('blood_group = ?');
      args.add(q['group']);
    }
    if (q['component']?.isNotEmpty ?? false) {
      where.add('component = ?');
      args.add(q['component']);
    }
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('issued_pid = ?');
      args.add(q['pid']);
    }
    if (q['q']?.isNotEmpty ?? false) {
      where.add('(unit_no LIKE ? OR source LIKE ? OR issued_pid LIKE ? OR issued_name LIKE ?)');
      args.addAll(List.filled(4, '%${q['q']}%'));
    }
    final status = q['status'] ?? '';
    const rank = {'expired': 0, 'flagged': 1, 'reserved': 2, 'available': 3, 'issued': 4, 'discarded': 5};
    final rows = [
      for (final u in db.select('SELECT * FROM blood_units WHERE ${where.join(' AND ')} ORDER BY expiry, id LIMIT 2000;', args))
        if (status.isEmpty || status == 'all' || unitState(u) == status) u
    ]..sort((a, b) {
        final r = rank[unitState(a)]!.compareTo(rank[unitState(b)]!);
        return r != 0 ? r : (a['expiry'] as String).compareTo(b['expiry'] as String);
      });
    return Response.ok(jsonEncode([for (final u in rows) unitJson(u)]), headers: _json);
  });

  router.get('/units/by-no/<no>', (Request request, String no) {
    final denied = allow(request, bloodViewers);
    if (denied != null) return denied;
    final u = db.select('SELECT * FROM blood_units WHERE unit_no = ?;', [Uri.decodeComponent(no).trim()]).firstOrNull;
    if (u == null) return notFound('No bag with this number', code: 'bag_not_found');
    return Response.ok(jsonEncode(unitJson(u)), headers: _json);
  });

  router.post('/units', (Request request) async {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final no = (b['unitNo'] as String? ?? '').trim();
    final component = b['component'] as String? ?? '';
    final group = b['group'] as String? ?? '';
    final expiry = (b['expiry'] as String? ?? '').trim();
    final collected = (b['collectedOn'] as String?)?.trim();
    final receivedOn = (b['receivedOn'] as String?)?.trim();
    final volume = b['volume'];
    if (no.isEmpty || no.length > 40) return badRequest('Enter the bag number', code: 'bag_number_required');
    if (!bloodComponents.contains(component) || !bloodGroups.contains(group)) {
      return badRequest('Choose the component and group', code: 'invalid_input');
    }
    if (DateTime.tryParse(expiry) == null || expiry.length != 10) return badRequest('Enter the expiry date', code: 'invalid_date');
    if (daysLeft(expiry) < 0) return badRequest('This bag has already expired', code: 'bag_expired');
    if (collected != null && collected.isNotEmpty) {
      if (DateTime.tryParse(collected) == null) return badRequest('Invalid collection date', code: 'invalid_date');
      if (expiry.compareTo(collected) <= 0) {
        return badRequest('The expiry date must be after the collection date', code: 'bag_expiry_before_collection');
      }
    }
    if (volume != null && (volume is! int || volume < 1 || volume > 1000)) {
      return badRequest('Volume must be 1–1000 mL', code: 'invalid_input');
    }
    if (db.select('SELECT 1 FROM blood_units WHERE unit_no = ?;', [no]).isNotEmpty) {
      return apiError(409, 'bag_exists', 'A bag with this number already exists', {'unitNo': no});
    }
    String? text(String k) {
      final v = (b[k] as String?)?.trim();
      return v == null || v.isEmpty ? null : (v.length > 80 ? v.substring(0, 80) : v);
    }

    final id = inTransaction(db, () {
      db.execute('''
        INSERT INTO blood_units (unit_no, component, blood_group, collected_on, expiry, volume, location, source,
          received_by, received_on) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [no, component, group, collected == null || collected.isEmpty ? null : collected, expiry, volume,
        text('location'), text('source'), user.username, receivedOn == null || receivedOn.isEmpty ? localDay() : receivedOn]);
      final id = db.lastInsertRowId;
      log(user.username, 'add', unitNo: no, details: '$component $group, exp $expiry${text('source') == null ? '' : ', from ${text('source')}'}');
      return id;
    });
    return Response(201, body: jsonEncode(unitOut(id)), headers: _json);
  });

  router.post('/units/<id>/discard', (Request request, String id) async {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final u = unitById(id);
    if (u == null) return notFound('Bag not found', code: 'bag_not_found');
    if (!inStock(u)) return badRequest('This bag is no longer in stock', code: 'bag_not_in_stock');
    if (u['status'] == 'reserved') {
      return badRequest('This bag is held for a patient — cancel the crossmatch first', code: 'bag_reserved');
    }
    final b = await body(request);
    final reason = b['reason'] as String? ?? '';
    if (!discardReasons.contains(reason)) return badRequest('Choose a reason', code: 'reason_required');
    final note = (b['note'] as String?)?.trim();
    inTransaction(db, () {
      db.execute('''
        UPDATE blood_units SET status = 'discarded', discard_reason = ?, discard_note = ?, discarded_by = ?,
          discarded_at = datetime('now') WHERE id = ?;
      ''', [reason, note == null || note.isEmpty ? null : note, user.username, u['id']]);
      log(user.username, 'discard', unitNo: u['unit_no'] as String, details: '$reason${note == null || note.isEmpty ? '' : ' · $note'}');
    });
    return Response.ok(jsonEncode(unitOut(u['id'] as int)), headers: _json);
  });

  router.post('/units/<id>/clear-flag', (Request request, String id) {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final u = unitById(id);
    if (u == null) return notFound('Bag not found', code: 'bag_not_found');
    if (u['flag_reason'] == null) return badRequest('This bag has no failed check', code: 'invalid_input');
    inTransaction(db, () {
      db.execute('UPDATE blood_units SET flag_reason = NULL, flagged_by = NULL, flagged_at = NULL WHERE id = ?;', [u['id']]);
      log(user.username, 'flag_clear', unitNo: u['unit_no'] as String, details: 'was ${u['flag_reason']}');
    });
    return Response.ok(jsonEncode(unitOut(u['id'] as int)), headers: _json);
  });

  router.post('/units/<id>/issue', (Request request, String id) async {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final u = unitById(id);
    if (u == null) return notFound('Bag not found', code: 'bag_not_found');
    if (needsCrossmatch.contains(u['component'])) {
      return badRequest('Red cells and whole blood are issued from a crossmatch', code: 'bag_needs_crossmatch');
    }
    if (!usable(u)) return badRequest('This bag is expired, failed the check or not in stock', code: 'bag_not_usable');
    final b = await body(request);
    final p = patient((b['pid'] as String? ?? '').trim());
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final group = (b['patientGroup'] as String?) ?? p['blood_group'] as String? ?? '';
    if (!bloodGroups.contains(group)) return badRequest('Enter the patient\'s blood group', code: 'blood_group_required');
    final mismatch = checkGroup(p, group);
    if (mismatch != null) return mismatch;
    if (!bloodCompatible(u['component'] as String, u['blood_group'] as String, group)) {
      return apiError(409, 'blood_incompatible', '${u['blood_group']} cannot be given to a $group patient',
          {'bag': u['blood_group'], 'patient': group});
    }
    final receivedBy = (b['receivedBy'] as String? ?? '').trim();
    if (receivedBy.isEmpty) return badRequest('Who received the bag?', code: 'received_by_required');
    final ward = (b['ward'] as String?)?.trim();
    inTransaction(db, () => issue(u, p, group, ward == null || ward.isEmpty ? wardOf(p) : ward, receivedBy, user));
    return Response.ok(jsonEncode(unitOut(u['id'] as int)), headers: _json);
  });

  // -------------------------------------------------------- daily check

  router.get('/checks', (Request request) {
    final denied = allow(request, bloodViewers);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM blood_checks ORDER BY id DESC LIMIT 60;');
    return Response.ok(
        jsonEncode([
          for (final c in rows)
            {
              'id': c['id'],
              'day': c['day'],
              'fridge': c['fridge'],
              'freezer': c['freezer'],
              'bags': c['bags'],
              'problems': c['problems'] == null ? const [] : jsonDecode(c['problems'] as String),
              'doneBy': c['done_by'],
              'doneAt': c['done_at'],
            }
        ]),
        headers: _json);
  });

  router.post('/checks', (Request request) async {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final fridge = (b['fridge'] as num?)?.toDouble();
    final freezer = (b['freezer'] as num?)?.toDouble();
    if (fridge == null || fridge < -40 || fridge > 40) return badRequest('Enter the fridge temperature', code: 'fridge_required');
    if (freezer != null && (freezer < -90 || freezer > 40)) return badRequest('Invalid freezer temperature', code: 'invalid_input');
    final results = {
      for (final r in (b['results'] as List? ?? const []))
        if (r is Map && r['unitId'] is int) r['unitId'] as int: r['result'] as String? ?? 'ok'
    };
    if (results.values.any((r) => !checkResults.contains(r))) return badRequest('Unknown check result', code: 'invalid_input');
    final bags = db.select("SELECT * FROM blood_units WHERE status IN ('available', 'reserved');");
    final problems = <Map<String, dynamic>>[];
    final s = bloodSettings(db);
    inTransaction(db, () {
      for (final u in bags) {
        final r = results[u['id']] ?? 'ok';
        if (r == 'ok') continue;
        // A problem flags the bag until it is re-checked OK or discarded.
        db.execute("UPDATE blood_units SET flag_reason = ?, flagged_by = ?, flagged_at = datetime('now') WHERE id = ?;",
            [r, user.username, u['id']]);
        problems.add({'unitNo': u['unit_no'], 'reason': r});
      }
      db.execute('INSERT INTO blood_checks (day, fridge, freezer, bags, problems, done_by) VALUES (?, ?, ?, ?, ?, ?);',
          [localDay(), fridge, freezer, bags.length, jsonEncode(problems), user.username]);
      log(user.username, 'check',
          details: 'fridge $fridge °C, freezer ${freezer ?? '-'} °C, ${bags.length} bags'
              '${problems.isEmpty ? '' : ', problems: ${problems.map((p) => '${p['unitNo']} ${p['reason']}').join(', ')}'}');
      // A temperature out of range: Lab and Admin hear about it.
      if (fridge < s.fridgeMin || fridge > s.fridgeMax || (freezer != null && freezer > s.freezerMax)) {
        notifyRoles(db, 'blood_temp', actor: user.username, params: {
          'fridge': fridge,
          'freezer': freezer,
          'fridgeMin': s.fridgeMin,
          'fridgeMax': s.fridgeMax,
          'freezerMax': s.freezerMax,
        });
      }
    });
    return Response(201, body: jsonEncode({'bags': bags.length, 'problems': problems}), headers: _json);
  });

  // -------------------------------------------------------- crossmatch

  router.get('/crossmatches', (Request request) {
    final denied = allow(request, bloodViewers);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>['1 = 1'];
    final args = <Object?>[];
    if (q['status']?.isNotEmpty ?? false) {
      where.add('x.status = ?');
      args.add(q['status']);
    }
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('x.pid = ?');
      args.add(q['pid']);
    }
    final rows = db.select('$xmSelect WHERE ${where.join(' AND ')} ORDER BY x.id DESC LIMIT 300;', args);
    return Response.ok(jsonEncode([for (final x in rows) xmJson(x)]), headers: _json);
  });

  router.post('/crossmatches', (Request request) async {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final u = db.select('SELECT * FROM blood_units WHERE id = ?;', [b['unitId']]).firstOrNull;
    if (u == null) return notFound('Bag not found', code: 'bag_not_found');
    if (!needsCrossmatch.contains(u['component'])) {
      return badRequest('Only red cells and whole blood are crossmatched', code: 'invalid_input');
    }
    if (!usable(u)) return badRequest('This bag is expired, failed the check or not in stock', code: 'bag_not_usable');
    final p = patient((b['pid'] as String? ?? '').trim());
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final group = b['patientGroup'] as String? ?? '';
    if (!bloodGroups.contains(group)) return badRequest('Enter the patient\'s blood group', code: 'blood_group_required');
    final mismatch = checkGroup(p, group);
    if (mismatch != null) return mismatch;
    if (!bloodCompatible(u['component'] as String, u['blood_group'] as String, group)) {
      return apiError(409, 'blood_incompatible', '${u['blood_group']} cannot be given to a $group patient',
          {'bag': u['blood_group'], 'patient': group});
    }
    final method = b['method'] as String? ?? 'gel';
    final result = b['result'] as String? ?? '';
    if (!crossmatchMethods.contains(method)) return badRequest('Choose the method', code: 'invalid_input');
    if (!['compatible', 'incompatible'].contains(result)) return badRequest('Choose the result', code: 'invalid_input');
    final note = (b['note'] as String?)?.trim();
    final ward = (b['ward'] as String?)?.trim();
    final id = inTransaction(db, () {
      final held = result == 'compatible';
      final request0 = db.select('''
        SELECT id, requested_by FROM blood_requests WHERE pid = ? AND component = ? AND status = 'open'
        ORDER BY CASE urgency WHEN 'emergency' THEN 0 WHEN 'urgent' THEN 1 ELSE 2 END, id LIMIT 1;
      ''', [p['pid'], u['component']]).firstOrNull;
      db.execute('''
        INSERT INTO blood_crossmatches (unit_id, pid, patient_group, method, result, status, note, ward, done_by, request_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''', [u['id'], p['pid'], group, method, result, held ? 'reserved' : 'incompatible',
        note == null || note.isEmpty ? null : note, ward == null || ward.isEmpty ? wardOf(p) : ward, user.username,
        request0?['id']]);
      final id = db.lastInsertRowId;
      fillGroup(p, group, user);
      if (held) {
        // Compatible: the bag is held for the patient until issued or cancelled.
        db.execute("UPDATE blood_units SET status = 'reserved' WHERE id = ?;", [u['id']]);
        syncStayCharges(db, p['pid'] as String, username: user.username);
        // Whoever asked for the blood hears it is ready.
        if (request0 != null) {
          notifyUsers(db, 'blood_ready', [request0['requested_by'] as String],
              actor: user.username, pid: p['pid'] as String, params: {'unitNo': u['unit_no'], 'component': u['component']});
        }
      }
      log(user.username, 'crossmatch', unitNo: u['unit_no'] as String, pid: p['pid'] as String,
          details: '${p['p_name']} ($group), $method: $result${note == null || note.isEmpty ? '' : ' — $note'}');
      return id;
    });
    return Response(201, body: jsonEncode(xmJson(db.select('$xmSelect WHERE x.id = ?;', [id]).first)), headers: _json);
  });

  Row? findXm(String id) => db.select('SELECT * FROM blood_crossmatches WHERE id = ?;', [int.tryParse(id)]).firstOrNull;

  router.post('/crossmatches/<id>/cancel', (Request request, String id) {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final x = findXm(id);
    if (x == null) return notFound('Crossmatch not found', code: 'xm_not_found');
    if (x['status'] != 'reserved') return badRequest('This crossmatch is not waiting', code: 'xm_not_waiting');
    final u = db.select('SELECT * FROM blood_units WHERE id = ?;', [x['unit_id']]).first;
    inTransaction(db, () {
      db.execute("UPDATE blood_crossmatches SET status = 'cancelled', closed_by = ?, closed_at = datetime('now') WHERE id = ?;",
          [user.username, x['id']]);
      db.execute("UPDATE blood_units SET status = 'available' WHERE id = ? AND status = 'reserved';", [u['id']]);
      log(user.username, 'crossmatch_cancel', unitNo: u['unit_no'] as String, pid: x['pid'] as String);
    });
    return Response.ok(jsonEncode(xmJson(db.select('$xmSelect WHERE x.id = ?;', [x['id']]).first)), headers: _json);
  });

  router.post('/crossmatches/<id>/issue', (Request request, String id) async {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final x = findXm(id);
    if (x == null) return notFound('Crossmatch not found', code: 'xm_not_found');
    if (x['status'] != 'reserved') return badRequest('This crossmatch is not waiting', code: 'xm_not_waiting');
    final u = db.select('SELECT * FROM blood_units WHERE id = ?;', [x['unit_id']]).first;
    // Checked again at the moment of issue.
    if (daysLeft(u['expiry'] as String) < 0 || u['flag_reason'] != null || u['status'] != 'reserved') {
      return badRequest('This bag is expired or failed the check', code: 'bag_not_usable');
    }
    final p = patient(x['pid'] as String);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final group = x['patient_group'] as String;
    final mismatch = checkGroup(p, group);
    if (mismatch != null) return mismatch;
    if (!bloodCompatible(u['component'] as String, u['blood_group'] as String, group)) {
      return apiError(409, 'blood_incompatible', '${u['blood_group']} cannot be given to a $group patient',
          {'bag': u['blood_group'], 'patient': group});
    }
    final b = await body(request);
    final receivedBy = (b['receivedBy'] as String? ?? '').trim();
    if (receivedBy.isEmpty) return badRequest('Who received the bag?', code: 'received_by_required');
    final ward = (b['ward'] as String?)?.trim();
    inTransaction(db, () {
      db.execute("UPDATE blood_crossmatches SET status = 'issued', closed_by = ?, closed_at = datetime('now') WHERE id = ?;",
          [user.username, x['id']]);
      issue(u, p, group, ward == null || ward.isEmpty ? (x['ward'] as String? ?? wardOf(p)) : ward, receivedBy, user);
    });
    return Response.ok(jsonEncode(xmJson(db.select('$xmSelect WHERE x.id = ?;', [x['id']]).first)), headers: _json);
  });

  // 1.18.0, the blood bank program's "emergency release" (صرف طارئ): a red
  // cell or whole blood bag (O- first) issued at once, without waiting for
  // the crossmatch, which follows. Logged as 'emergency' with the doctor
  // who asked. The patient must be registered (a quick ER registration).
  router.post('/emergency', (Request request) async {
    final denied = allow(request, bloodWorkers);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final u = db.select('SELECT * FROM blood_units WHERE id = ?;', [b['unitId']]).firstOrNull;
    if (u == null) return notFound('Bag not found', code: 'bag_not_found');
    if (!needsCrossmatch.contains(u['component'])) {
      return badRequest('Only red cells and whole blood are released this way', code: 'invalid_input');
    }
    if (!usable(u) || u['status'] != 'available') {
      return badRequest('This bag is expired, failed the check or not in stock', code: 'bag_not_usable');
    }
    final p = patient((b['pid'] as String? ?? '').trim());
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final group = b['patientGroup'] as String? ?? '';
    if (!bloodGroups.contains(group)) return badRequest('Enter the patient\'s blood group', code: 'blood_group_required');
    final mismatch = checkGroup(p, group);
    if (mismatch != null) return mismatch;
    if (!bloodCompatible(u['component'] as String, u['blood_group'] as String, group)) {
      return apiError(409, 'blood_incompatible', '${u['blood_group']} cannot be given to a $group patient',
          {'bag': u['blood_group'], 'patient': group});
    }
    final receivedBy = (b['receivedBy'] as String? ?? '').trim();
    if (receivedBy.isEmpty) return badRequest('Who received the bag?', code: 'received_by_required');
    final doctor = (b['doctor'] as String? ?? '').trim();
    if (doctor.isEmpty) return badRequest('Which doctor asked for it?', code: 'invalid_input');
    final ward = (b['ward'] as String?)?.trim();
    final at = ward == null || ward.isEmpty ? wardOf(p) : ward;
    inTransaction(db, () {
      issue(u, p, group, at, receivedBy, user);
      log(user.username, 'emergency', unitNo: u['unit_no'] as String, pid: p['pid'] as String,
          details: '${u['component']} ${u['blood_group']} → ${p['p_name']} ($group), Dr $doctor — crossmatch to follow');
    });
    return Response.ok(jsonEncode(unitOut(u['id'] as int)), headers: _json);
  });

  // ----------------------------------------------------------- requests

  router.get('/requests', (Request request) {
    final pidOnly = request.url.queryParameters['pid']?.isNotEmpty ?? false;
    final denied = allow(request, pidOnly ? bloodPatientViewers : bloodViewers);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>['1 = 1'];
    final args = <Object?>[];
    final status = q['status'] ?? 'open';
    if (status != 'all') {
      where.add('r.status = ?');
      args.add(status);
    }
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('r.pid = ?');
      args.add(q['pid']);
    }
    final rows = db.select('''
      $requestSelect WHERE ${where.join(' AND ')}
      ORDER BY r.status = 'open' DESC, CASE r.urgency WHEN 'emergency' THEN 0 WHEN 'urgent' THEN 1 ELSE 2 END, r.id DESC
      LIMIT 300;
    ''', args);
    return Response.ok(jsonEncode([for (final r in rows) requestJson(r)]), headers: _json);
  });

  router.post('/requests', (Request request) async {
    final denied = allow(request, bloodRequesters);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final p = patient((b['pid'] as String? ?? '').trim());
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    final component = b['component'] as String? ?? '';
    final bags = b['bags'];
    final urgency = b['urgency'] as String? ?? 'routine';
    if (!bloodComponents.contains(component)) return badRequest('Choose the component', code: 'invalid_input');
    if (bags is! int || bags < 1 || bags > 20) return badRequest('Bags: 1 to 20', code: 'invalid_input');
    if (!['routine', 'urgent', 'emergency'].contains(urgency)) return badRequest('Invalid urgency', code: 'invalid_input');
    final note = (b['note'] as String?)?.trim();
    final id = inTransaction(db, () {
      db.execute('INSERT INTO blood_requests (pid, component, bags, urgency, note, requested_by) VALUES (?, ?, ?, ?, ?, ?);',
          [p['pid'], component, bags, urgency, note == null || note.isEmpty ? null : note, user.username]);
      final id = db.lastInsertRowId;
      log(user.username, 'request', pid: p['pid'] as String, details: '$bags × $component, $urgency');
      notifyRoles(db, 'blood_request', actor: user.username, pid: p['pid'] as String,
          params: {'component': component, 'bags': bags, 'urgency': urgency});
      return id;
    });
    return Response(201, body: jsonEncode(requestJson(db.select('$requestSelect WHERE r.id = ?;', [id]).first)), headers: _json);
  });

  router.post('/requests/<id>/cancel', (Request request, String id) async {
    final denied = allow(request, [...bloodRequesters, 'Lab']);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final r = db.select('SELECT * FROM blood_requests WHERE id = ?;', [int.tryParse(id)]).firstOrNull;
    if (r == null) return notFound('Request not found', code: 'blood_request_not_found');
    if (r['status'] != 'open') return badRequest('This request is already closed', code: 'blood_request_closed');
    final reason = ((await body(request))['reason'] as String? ?? '').trim();
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');
    inTransaction(db, () {
      db.execute('''
        UPDATE blood_requests SET status = 'cancelled', cancel_reason = ?, closed_by = ?, closed_at = datetime('now')
        WHERE id = ?;
      ''', [reason, user.username, r['id']]);
      log(user.username, 'request_cancel', pid: r['pid'] as String, details: reason);
    });
    return Response.ok(jsonEncode(requestJson(db.select('$requestSelect WHERE r.id = ?;', [r['id']]).first)), headers: _json);
  });

  // ------------------------------------------------------- patient blood

  router.get('/patients/<pid>', (Request request, String pid) {
    final denied = allow(request, bloodPatientViewers);
    if (denied != null) return denied;
    final p = patient(pid);
    if (p == null) return notFound('Patient not found', code: 'patient_not_found');
    return Response.ok(
        jsonEncode({
          'pid': pid,
          'bloodGroup': p['blood_group'],
          'requests': [for (final r in db.select('$requestSelect WHERE r.pid = ? ORDER BY r.id DESC;', [pid])) requestJson(r)],
          'crossmatches': [for (final x in db.select('$xmSelect WHERE x.pid = ? ORDER BY x.id DESC;', [pid])) xmJson(x)],
          'received': [
            for (final u in db.select("SELECT * FROM blood_units WHERE issued_pid = ? AND status = 'issued' ORDER BY issued_at DESC;", [pid]))
              unitJson(u)
          ],
        }),
        headers: _json);
  });

  // ------------------------------------------------------------ settings

  router.get('/settings', (Request request) {
    final denied = allow(request, bloodViewers);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(bloodSettings(db).toJson()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final merged = {...bloodSettings(db).toJson(), ...b.cast<String, dynamic>()};
    final s = BloodSettings.fromJson(merged);
    bool bad(Map<String, int> m, int lo, int hi) => m.values.any((v) => v < lo || v > hi);
    if (bad(s.shelfDays, 1, 3650) || bad(s.warnDays, 0, 365) ||
        s.minStock.values.any((m) => m.values.any((v) => v < 0 || v > 999)) ||
        s.fridgeMin >= s.fridgeMax ||
        s.xmValidHours < 1 ||
        s.xmValidHours > 168) {
      return badRequest('Some settings are out of range', code: 'invalid_input');
    }
    inTransaction(db, () {
      saveBloodSettings(db, s);
      log(user.username, 'settings', details: jsonEncode(b));
    });
    return Response.ok(jsonEncode(s.toJson()), headers: _json);
  });

  // ----------------------------------------------------------- audit log

  router.get('/log', (Request request) {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM blood_log ORDER BY id DESC LIMIT 1000;');
    return Response.ok(
        jsonEncode([
          for (final r in rows)
            {
              'id': r['id'],
              'at': r['at'],
              'username': r['username'],
              'action': r['action'],
              'unitNo': r['unit_no'],
              'pid': r['pid'],
              'details': r['details'],
            }
        ]),
        headers: _json);
  });

  // ------------------------------------------------------------- import

  // A "Blood Bank Manager" backup (the browser app): bags, daily checks
  // and crossmatches come in; its users, password hashes and audit log
  // never do. Bags whose number already exists are skipped; patients are
  // matched by file number (the patient ID), otherwise the name is kept
  // as text. dryRun: only say what would happen.
  router.post('/import', (Request request) async {
    final denied = allow(request, ['Admin']);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final b = await body(request);
    final data = b['data'];
    final dryRun = b['dryRun'] != false;
    if (data is! Map || data['app'] != 'blood-bank-manager' || data['units'] is! List) {
      return badRequest('This file is not a Blood Bank Manager backup', code: 'blood_import_invalid');
    }
    String? s(Object? v) => v == null || '$v'.trim().isEmpty ? null : '$v'.trim();
    String? day(Object? v) {
      final t = DateTime.tryParse('${v ?? ''}');
      return t == null ? null : localDay(t);
    }

    bool known(String? pid) => pid != null && db.select('SELECT 1 FROM patients WHERE pid = ?;', [pid]).isNotEmpty;
    final units = [for (final u in data['units'] as List) if (u is Map) u];
    final checks = [for (final c in (data['checks'] as List? ?? const [])) if (c is Map) c];
    final xms = [for (final x in (data['crossmatches'] as List? ?? const [])) if (x is Map) x];
    final existing = {for (final r in db.select('SELECT LOWER(unit_no) AS n FROM blood_units;')) r['n'] as String};
    final take = <Map>[];
    var skipped = 0, invalid = 0;
    final seen = <String>{};
    for (final u in units) {
      final no = s(u['no']);
      if (no == null ||
          !bloodComponents.contains(u['component']) ||
          !bloodGroups.contains(u['group']) ||
          day(u['expiry']) == null) {
        invalid++;
        continue;
      }
      if (existing.contains(no.toLowerCase()) || !seen.add(no.toLowerCase())) {
        skipped++;
        continue;
      }
      take.add(u);
    }
    final files = {
      for (final u in take) s(u['patientFile']),
      for (final x in xms) s(x['patientFile']),
    }..remove(null);
    final matched = files.where(known).length;
    final summary = {
      'units': take.length,
      'skippedExisting': skipped,
      'invalid': invalid,
      'checks': checks.length,
      'crossmatches': xms.length,
      'patientsMatched': matched,
      'patientsAsText': files.length - matched,
      'statuses': {
        for (final st in ['available', 'reserved', 'issued', 'discarded'])
          st: take.where((u) => (u['status'] == 'quarantine' ? 'available' : u['status']) == st).length,
      },
    };
    if (dryRun) return Response.ok(jsonEncode({'dryRun': true, ...summary}), headers: _json);

    inTransaction(db, () {
      final idOf = <String, int>{}; // the backup's bag id → our id
      for (final u in take) {
        final status = u['status'] == 'quarantine' ? 'available' : (s(u['status']) ?? 'available');
        final file = s(u['patientFile']);
        final flag = u['flag'] is Map ? s((u['flag'] as Map)['reason']) : null;
        db.execute('''
          INSERT INTO blood_units (unit_no, component, blood_group, collected_on, expiry, volume, location, source, status,
            flag_reason, received_by, received_on, issued_pid, issued_name, issued_group, issued_ward, issued_to_nurse,
            issued_by, issued_at, discard_reason, discard_note, discarded_by, discarded_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        ''', [
          s(u['no']), u['component'], u['group'], day(u['collected']), day(u['expiry']),
          int.tryParse('${u['volume'] ?? ''}'), s(u['location']), s(u['source']),
          ['available', 'reserved', 'issued', 'discarded'].contains(status) ? status : 'available',
          checkResults.contains(flag) && flag != 'ok' ? flag : null,
          s(u['createdBy']) ?? 'import', day(u['received']),
          known(file) ? file : null, known(file) ? null : (s(u['patientName']) == null ? null : '${u['patientName']} ($file)'),
          bloodGroups.contains(u['patientGroup']) ? u['patientGroup'] : null, s(u['ward']), s(u['receivedBy']),
          s(u['issuedBy']), u['issuedAt'] == null ? null : sqliteUtc(DateTime.parse('${u['issuedAt']}')),
          discardReasons.contains(u['discardReason']) ? u['discardReason'] : null, s(u['discardNote']),
          s(u['discardedBy']), u['discardedAt'] == null ? null : sqliteUtc(DateTime.parse('${u['discardedAt']}')),
        ]);
        if (s(u['id']) != null) idOf[s(u['id'])!] = db.lastInsertRowId;
      }
      for (final c in checks) {
        db.execute('INSERT INTO blood_checks (day, fridge, freezer, bags, problems, done_by, done_at) VALUES (?, ?, ?, ?, ?, ?, ?);', [
          day(c['date'] ?? c['ts']) ?? localDay(),
          (c['fridge'] as num?)?.toDouble(),
          (c['freezer'] as num?)?.toDouble(),
          (c['bags'] as num?)?.toInt() ?? 0,
          jsonEncode([
            for (final p in (c['problems'] as List? ?? const []))
              if (p is Map) {'unitNo': p['no'], 'reason': p['reason']}
          ]),
          s(c['user']) ?? 'import',
          c['ts'] == null ? sqliteUtc(DateTime.now()) : sqliteUtc(DateTime.parse('${c['ts']}')),
        ]);
      }
      for (final x in xms) {
        var unitId = idOf[s(x['unitId'])];
        unitId ??= db.select('SELECT id FROM blood_units WHERE unit_no = ?;', [s(x['unitNo'])]).firstOrNull?['id'] as int?;
        if (unitId == null || !bloodGroups.contains(x['patientGroup'])) continue;
        final file = s(x['patientFile']);
        final method = crossmatchMethods.contains(x['method']) ? x['method'] : 'gel';
        final result = x['result'] == 'incompatible' ? 'incompatible' : 'compatible';
        final status = ['reserved', 'issued', 'cancelled', 'incompatible'].contains(x['status']) ? x['status'] : 'cancelled';
        db.execute('''
          INSERT INTO blood_crossmatches (unit_id, pid, patient_name, patient_group, method, result, status, note, ward, done_by, done_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        ''', [
          unitId, known(file) ? file : '', known(file) ? null : '${x['patientName'] ?? ''} (${file ?? ''})',
          x['patientGroup'], method, result, status, s(x['note']), s(x['ward']), s(x['user']) ?? 'import',
          x['ts'] == null ? sqliteUtc(DateTime.now()) : sqliteUtc(DateTime.parse('${x['ts']}')),
        ]);
      }
      log(user.username, 'import', details: jsonEncode(summary));
    });
    return Response.ok(jsonEncode({'dryRun': false, ...summary}), headers: _json);
  });

  return router;
}
