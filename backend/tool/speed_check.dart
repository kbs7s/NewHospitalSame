// Rough speed check of the patient refresh, on a throw-away TEST
// database (never a real hospital.db):
//
//   dart run tool/speed_check.dart [discharged] [active]
//
// Seeds a temporary database with many discharged and some active
// patients (with invoices for some), then times, in-process (no
// network), what each app version asks for every 10 seconds:
//   1.6 app: GET /api/patients?inSurgery=true + GET /api/patients
//   1.7 app: GET /api/patients/sync (first load), then ?since=<cursor>
import 'dart:io';

import 'package:shelf/shelf.dart';

import 'package:hospital_backend/app.dart';
import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/passwords.dart';
import 'package:hospital_backend/utils/sessions.dart';

Future<void> main(List<String> args) async {
  final discharged = args.isNotEmpty ? int.parse(args[0]) : 20000;
  final active = args.length > 1 ? int.parse(args[1]) : 150;

  final dir = Directory.systemTemp.createTempSync('pf_speed_');
  final appDb = AppDatabase.open(path: '${dir.path}${Platform.pathSeparator}speed_test.db');
  try {
    Passwords.iterations = 1000;
    final db = appDb.db;
    db.execute("UPDATE users SET password_hash = ?, must_change_password = 0 WHERE username = 'maintenance';",
        [Passwords.hash('pw')]);

    stdout.writeln('Seeding $discharged discharged + $active active patients…');
    db.execute('BEGIN;');
    final insert = db.prepare('''
      INSERT INTO patients (pid, p_name, p_age, p_sex, phone, doctor_name, surg_type, dt, time_in,
        room_number, floor, in_surgery, discharged, time_out, notes, consent_surgery_text, alerts)
      VALUES (?, ?, '45', 'M', '0770123456', 'Dr Karim', 'Appendectomy', '2025-01-01', '2025-01-01T08:00:00',
        ?, ?, ?, ?, ?, 'Some notes about the stay', ?, 'diabetes');
    ''');
    final consent = 'I agree to the operation described above. ' * 10;
    for (var i = 0; i < discharged + active; i++) {
      final isActive = i >= discharged;
      insert.execute([
        'P${100000 + i}',
        'Patient number $i',
        isActive ? '${i % 40}' : null,
        isActive ? '${i % 5}' : null,
        isActive && i % 3 == 0 ? 1 : 0,
        isActive ? 0 : 1,
        isActive ? null : '2025-02-01 10:00:00',
        consent,
      ]);
    }
    insert.close();
    db.execute('''
      INSERT INTO invoices (number, pid, subtotal, total, paid, status, created_by)
      SELECT 'INV-' || pid, pid, 100000, 100000, 0, 'unpaid', 'admin' FROM patients WHERE rowid % 4 = 0;
    ''');
    db.execute('COMMIT;');

    final handler = buildHandler(appDb, SessionStore(db), logging: false);
    final login = await handler(Request('POST', Uri.parse('http://localhost/api/login'),
        body: '{"username":"maintenance","password":"pw"}'));
    final token = RegExp(r'"token":"([^"]+)"').firstMatch(await login.readAsString())!.group(1)!;

    Future<(int, double)> measure(List<String> paths, {int runs = 5}) async {
      var bytes = 0;
      final sw = Stopwatch()..start();
      for (var run = 0; run < runs; run++) {
        bytes = 0;
        for (final p in paths) {
          final r = await handler(Request('GET', Uri.parse('http://localhost$p'),
              headers: {'authorization': 'Bearer $token'}));
          bytes += (await r.readAsString()).length;
        }
      }
      return (bytes, sw.elapsedMicroseconds / 1000 / runs);
    }

    String kb(int b) => '${(b / 1024).toStringAsFixed(1)} KB';
    String row(String label, (int, double) m) =>
        '${label.padRight(44)} ${kb(m.$1).padLeft(12)}  ${m.$2.toStringAsFixed(1).padLeft(8)} ms';

    final before = await measure(['/api/patients?inSurgery=true', '/api/patients']);
    final full = await measure(['/api/patients/sync']);
    final cursor = RegExp(r'"cursor":(\d+)').firstMatch(await (await handler(Request(
            'GET', Uri.parse('http://localhost/api/patients/sync'),
            headers: {'authorization': 'Bearer $token'})))
        .readAsString())!.group(1)!;
    final quiet = await measure(['/api/patients/sync?since=$cursor'], runs: 20);
    // One patient changes (a room assigned) between two refreshes.
    db.execute("UPDATE patients SET room_number = '99' WHERE pid = 'P${100000 + discharged}';");
    final oneChange = await measure(['/api/patients/sync?since=$cursor'], runs: 20);

    stdout.writeln('');
    stdout.writeln('Refresh, $discharged discharged + $active active patients (in-process, average):');
    stdout.writeln(row('1.6 app every 10 s (two full lists)', before));
    stdout.writeln(row('1.7 app first load (active only)', full));
    stdout.writeln(row('1.7 app every 10 s, nothing changed', quiet));
    stdout.writeln(row('1.7 app every 10 s, one patient changed', oneChange));
  } finally {
    appDb.close();
    dir.deleteSync(recursive: true);
  }
}
