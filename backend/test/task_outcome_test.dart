import 'dart:io';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';

import 'helpers.dart';

/// Medication outcomes on completion, and done + next dose saved together.
void main() {
  late TestServer s;
  late String nurse;

  setUp(() async {
    s = await TestServer.start();
    nurse = await s.makeUser('nina', 'Nurse');
    await s.addPatient('P1');
  });
  tearDown(() => s.close());

  Future<Map<String, dynamic>> addTask(String type, {int? repeat}) async {
    final r = await s.call('POST', '/api/tasks', token: s.admin, body: {
      'pid': 'P1',
      'type': type,
      'text': type == 'medication' ? 'Ceftriaxone 1g IV' : 'Check drain',
      'dueAt': DateTime.now().toUtc().toIso8601String(),
      if (repeat != null) 'repeatHours': repeat,
    });
    expect(r.statusCode, 201);
    return (await s.json(r)) as Map<String, dynamic>;
  }

  Future<dynamic> done(int id, [Map<String, Object?>? body]) async =>
      s.json(await s.call('POST', '/api/tasks/$id/done', token: nurse, body: body));

  test('each outcome is saved with its note and shows in the history', () async {
    for (final outcome in AppDatabase.medicationOutcomes) {
      final t = await addTask('medication');
      final r = await done(t['id'] as int, {'outcome': outcome, 'note': ' Patient asleep '});
      expect([r['done']['status'], r['done']['outcome'], r['done']['outcomeNote']],
          ['done', outcome, 'Patient asleep']);
    }
    final history = await s.json(await s.call('GET', '/api/tasks?pid=P1&status=all', token: nurse)) as List;
    expect(history.map((t) => t['outcome']).toSet(), AppDatabase.medicationOutcomes.toSet());
  });

  test('the next dose of a repeating medication is created even after refused / not given', () async {
    for (final outcome in ['refused', 'not_given', 'given_late']) {
      final t = await addTask('medication', repeat: 6);
      final r = await done(t['id'] as int, {'outcome': outcome});
      expect(r['next'], isNotNull, reason: outcome);
      expect([r['next']['status'], r['next']['outcome'], r['next']['repeatHours']], ['open', null, 6]);
    }
  });

  test('older apps (no body) and other task types keep a plain Done', () async {
    final med = await addTask('medication');
    final r = await s.call('POST', '/api/tasks/${med['id']}/done', token: nurse);
    expect(r.statusCode, 200);
    expect((await s.json(r))['done']['outcome'], isNull);

    final vitals = await addTask('vitals', repeat: 4);
    final v = await done(vitals['id'] as int, {});
    expect([v['done']['status'], v['done']['outcome'], v['next']['type']], ['done', null, 'vitals']);
  });

  test('bad outcomes are refused and change nothing', () async {
    final med = await addTask('medication');
    expect((await done(med['id'] as int, {'outcome': 'maybe'}))['code'], 'task_outcome_invalid');
    final note = await addTask('note');
    expect((await done(note['id'] as int, {'outcome': 'given'}))['code'], 'task_outcome_invalid');
    expect((await done(med['id'] as int, {'outcome': 'given', 'note': 'x' * 501}))['code'], 'task_text_invalid');
    expect(s.count("SELECT COUNT(*) FROM nurse_tasks WHERE status = 'open';"), 2);
    // Still only once.
    expect((await done(med['id'] as int, {'outcome': 'given'}))['done']['status'], 'done');
    expect((await done(med['id'] as int, {'outcome': 'given'}))['code'], 'task_closed');
  });

  test('done and the next occurrence are one save', () async {
    final t = await addTask('medication', repeat: 8);
    s.failNext('nurse_tasks');
    final r = await s.call('POST', '/api/tasks/${t['id']}/done', token: nurse, body: {'outcome': 'given'});
    expect(r.statusCode, 409);
    final row = s.appDb.db.select('SELECT status, outcome FROM nurse_tasks WHERE id = ?;', [t['id']]).first;
    expect([row['status'], row['outcome']], ['open', null]);
    expect(s.count('SELECT COUNT(*) FROM nurse_tasks;'), 1);
  });

  test('an existing database gets the outcome columns', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_tasks_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/old.db';
    final old = sqlite3.open(path);
    old.execute('''
      CREATE TABLE nurse_tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, pid TEXT NOT NULL,
        type TEXT NOT NULL, text TEXT NOT NULL, due_at TEXT, repeat_hours INTEGER,
        status TEXT NOT NULL DEFAULT 'open', created_by TEXT NOT NULL, created_by_role TEXT,
        created_at TEXT NOT NULL DEFAULT (datetime('now')), done_by TEXT, done_at TEXT, closed_reason TEXT);
    ''');
    old.execute("INSERT INTO nurse_tasks (pid, type, text, status, created_by) VALUES ('P1', 'medication', 'x', 'done', 'n');");
    old.dispose();
    final db = AppDatabase.open(path: path);
    final row = db.db.select('SELECT text, outcome, outcome_note FROM nurse_tasks;').single;
    expect([row['text'], row['outcome'], row['outcome_note']], ['x', null, null]);
    db.close();
  });
}
