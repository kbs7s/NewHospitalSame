import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';
import '../utils/notify.dart';

const _json = {'content-type': 'application/json'};

const taskTypes = ['note', 'medication', 'vitals'];

/// Who can see and add tasks/notes, and who can tick them off.
const _taskViewers = ['Admin', 'Nurse', 'Doctor', 'ResidentDoctor'];
const _taskDoers = ['Admin', 'Nurse'];

/// "Due soon" window used for the highlight and the badge count.
const dueSoonWindow = Duration(minutes: 30);

/// Nurse task list: notes, medication and vitals reminders per patient.
///
///   GET    /api/tasks?pid=&status=open|all   open tasks (default) for
///                                            patients still in hospital
///   POST   /api/tasks          { pid, type, text, dueAt?, repeatHours? }
///   POST   /api/tasks/:id/done  { outcome?, note? } marks done; a
///                               repeating task gets its next occurrence
///                               scheduled (whatever the outcome)
///   DELETE /api/tasks/:id       cancel (whoever wrote it, or Admin)
///
/// Reminders are in-app only (the hospital network is offline LAN):
/// each task carries `overdue` / `dueSoon` flags computed here, and the
/// app's 10-second refresh picks them up.
Router taskRoutes(Database db) {
  final router = Router();

  DateTime? parseDb(Object? v) => v == null ? null : DateTime.tryParse('${v}Z');

  Map<String, dynamic> toJson(Row r, DateTime now) {
    final due = parseDb(r['due_at']);
    final open = r['status'] == 'open';
    return {
      'id': r['id'],
      'pid': r['pid'],
      'patientName': r['p_name'],
      'roomNumber': r['room_number'],
      'floor': r['floor'],
      'type': r['type'],
      'text': r['text'],
      'dueAt': r['due_at'],
      'repeatHours': r['repeat_hours'],
      'status': r['status'],
      'createdBy': r['created_by'],
      'createdByRole': r['created_by_role'],
      'createdAt': r['created_at'],
      'doneBy': r['done_by'],
      'doneAt': r['done_at'],
      'closedReason': r['closed_reason'],
      'outcome': r['outcome'],
      'outcomeNote': r['outcome_note'],
      'overdue': open && due != null && due.isBefore(now),
      'dueSoon': open && due != null && !due.isBefore(now) && due.isBefore(now.add(dueSoonWindow)),
    };
  }

  const select = '''
    SELECT t.*, p.p_name, p.room_number, p.floor FROM nurse_tasks t
    JOIN patients p ON p.pid = t.pid
  ''';

  Map<String, dynamic>? byId(int id) {
    final rows = db.select('$select WHERE t.id = ?;', [id]);
    return rows.isEmpty ? null : toJson(rows.first, DateTime.now().toUtc());
  }

  router.get('/', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!_taskViewers.contains(user.role)) return forbidden();

    final pid = request.url.queryParameters['pid'];
    final all = request.url.queryParameters['status'] == 'all';
    final where = <String>['p.hidden = 0'];
    final args = <Object?>[];
    if (pid != null && pid.isNotEmpty) {
      where.add('t.pid = ?');
      args.add(pid);
    }
    if (!all) where.addAll(["t.status = 'open'", 'p.discharged = 0']);

    // Open first, then the most urgent: earliest due time, undated last.
    // Paged (was a silent cap of 500).
    final page = Paging.of(request, defaultLimit: 500);
    final total = db.select('SELECT COUNT(*) AS n FROM ($select WHERE ${where.join(' AND ')});', args).first['n'] as int;
    final rows = db.select('''
      $select WHERE ${where.join(' AND ')}
      ORDER BY t.status = 'open' DESC, t.due_at IS NULL, t.due_at, t.created_at DESC
      ${page.sql};
    ''', [...args, ...page.args]);
    final now = DateTime.now().toUtc();
    return page.respond(rows.map((r) => toJson(r, now)).toList(), total);
  });

  router.post('/', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!_taskViewers.contains(user.role)) return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    final pid = (body['pid'] as String? ?? '').trim();
    final type = body['type'] as String? ?? '';
    final text = (body['text'] as String? ?? '').trim();
    final dueRaw = body['dueAt'] as String?;
    final repeat = body['repeatHours'] as int?;

    if (!taskTypes.contains(type)) return badRequest('type must be one of: ${taskTypes.join(', ')}');
    if (text.isEmpty || text.length > 1000) return badRequest('Text must be 1–1000 characters', code: 'task_text_invalid');
    if (repeat != null) {
      if (type == 'note') return badRequest('Notes cannot repeat');
      if (repeat < 1 || repeat > 168) return badRequest('repeatHours must be 1–168');
    }
    DateTime? due;
    if (dueRaw != null && dueRaw.isNotEmpty) {
      due = DateTime.tryParse(dueRaw)?.toUtc();
      if (due == null) return badRequest('dueAt is not a valid date/time', code: 'invalid_date');
    }

    final patient =
        db.select('SELECT discharged FROM patients WHERE pid = ? AND hidden = 0;', [pid]);
    if (patient.isEmpty) return notFound('Patient not found', code: 'patient_not_found');
    if (patient.first['discharged'] == 1) {
      return badRequest('This patient has been discharged', code: 'patient_discharged');
    }

    db.execute('''
      INSERT INTO nurse_tasks (pid, type, text, due_at, repeat_hours, created_by, created_by_role)
      VALUES (?, ?, ?, ?, ?, ?, ?);
    ''', [pid, type, text, due == null ? null : sqliteUtc(due), repeat, user.username, user.role]);
    final taskId = db.lastInsertRowId;
    // A doctor's order: the nurses (and room managers) hear about it.
    if (user.role == 'Doctor' || user.role == 'ResidentDoctor') {
      notifyRoles(db, 'doctor_order', actor: user.username, pid: pid, params: {'task': text, 'kind': type});
    }
    return Response(201, body: jsonEncode(byId(taskId)), headers: _json);
  });

  // Body (optional): { outcome?, note? } — for medication only: given,
  // given_late, refused or not_given, plus a short note. Older apps send
  // no body; their medication tasks are simply "done" as before.
  router.post('/<id>/done', (Request request, String id) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!_taskDoers.contains(user.role)) return forbidden();

    final rows = db.select('SELECT * FROM nurse_tasks WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Task not found', code: 'task_not_found');
    final task = rows.first;

    final raw = await request.readAsString();
    final body = raw.trim().isEmpty ? const {} : jsonDecode(raw) as Map;
    final outcome = body['outcome'] as String?;
    final note = (body['note'] as String?)?.trim();
    if (outcome != null) {
      if (task['type'] != 'medication' || !AppDatabase.medicationOutcomes.contains(outcome)) {
        return badRequest('outcome must be one of ${AppDatabase.medicationOutcomes.join(', ')} '
            '(medication tasks only)', code: 'task_outcome_invalid');
      }
    }
    if (note != null && note.length > 500) {
      return badRequest('Note must be up to 500 characters', code: 'task_text_invalid');
    }
    // Re-check after the await: another nurse may have ticked it off.
    final status = db.select('SELECT status FROM nurse_tasks WHERE id = ?;', [task['id']]).first['status'];
    if (status != 'open') return badRequest('This task is already closed', code: 'task_closed');

    final now = DateTime.now().toUtc();
    // Ticking it off and scheduling the next dose happen together, so a
    // repeating task can never end up done with no next one.
    final next = inTransaction(db, () {
      db.execute(
          "UPDATE nurse_tasks SET status = 'done', done_by = ?, done_at = ?, outcome = ?, outcome_note = ? "
          'WHERE id = ?;',
          [user.username, sqliteUtc(now), outcome, note?.isEmpty ?? true ? null : note, task['id']]);

      // Repeating medication/vitals: schedule the next one on the same
      // rhythm (skipping any slots already missed), or N hours from now
      // if it had no time set. Also after "refused" / "not given": the
      // next dose is still due.
      final repeat = task['repeat_hours'] as int?;
      if (repeat == null) return null;
      final step = Duration(hours: repeat);
      var nextDue = parseDb(task['due_at']) ?? now;
      do {
        nextDue = nextDue.add(step);
      } while (!nextDue.isAfter(now));
      db.execute('''
        INSERT INTO nurse_tasks (pid, type, text, due_at, repeat_hours, created_by, created_by_role)
        VALUES (?, ?, ?, ?, ?, ?, ?);
      ''', [
        task['pid'], task['type'], task['text'], sqliteUtc(nextDue), repeat,
        task['created_by'], task['created_by_role'],
      ]);
      return byId(db.lastInsertRowId);
    });
    return Response.ok(jsonEncode({'done': byId(task['id'] as int), 'next': next}),
        headers: _json);
  });

  router.delete('/<id>', (Request request, String id) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!_taskViewers.contains(user.role)) return forbidden();

    final rows = db.select('SELECT * FROM nurse_tasks WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Task not found', code: 'task_not_found');
    final task = rows.first;
    if (user.role != 'Admin' && task['created_by'] != user.username) return forbidden();
    if (task['status'] != 'open') return badRequest('This task is already closed', code: 'task_closed');

    db.execute('''
      UPDATE nurse_tasks SET status = 'cancelled', done_by = ?, done_at = datetime('now')
      WHERE id = ?;
    ''', [user.username, task['id']]);
    return Response.ok(jsonEncode(byId(task['id'] as int)), headers: _json);
  });

  return router;
}
