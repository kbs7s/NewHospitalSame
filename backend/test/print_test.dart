import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';

import 'helpers.dart';

/// The PDF archive on the server PC and the print-station queue. No real
/// printer is involved: the "station" here is just API calls.
void main() {
  late TestServer s;
  late String rec, station;
  final pdf = utf8.encode('%PDF-1.4\n% registration paper\n');

  setUp(() async {
    s = await TestServer.start();
    rec = await s.makeUser('rec', 'Reception');
    station = await s.makeUser('mainpc', 'Reception');
  });
  tearDown(() => s.close());

  Future<Response> send(List<int> bytes,
          {String kind = 'registration', String? pid = 'P1', String? ref, bool print = true, String? token}) =>
      Future.value(s.handler(Request('POST', Uri.parse('http://localhost/api/print/jobs'),
          headers: {
            'authorization': 'Bearer ${token ?? rec}',
            'content-type': 'application/pdf',
            'x-kind': kind,
            if (pid != null) 'x-pid': pid,
            if (ref != null) 'x-ref': ref,
            'x-print': print ? '1' : '0',
          },
          body: bytes)));

  Future<Map<String, dynamic>> ok(Response r, [int status = 200]) async {
    final body = await r.readAsString();
    expect(r.statusCode, status, reason: body);
    return (jsonDecode(body) as Map).cast<String, dynamic>();
  }

  Future<Map?> next() async => (await ok(await s.call('POST', '/api/print/station/next', token: station)))['job'] as Map?;

  group('settings', () {
    test('all on by default; only Admin changes them', () async {
      expect(await ok(await s.call('GET', '/api/print/settings', token: rec)),
          {'printOnRegister': true, 'savePdfs': true, 'whatsappOnRegister': true});
      expect((await s.call('PUT', '/api/print/settings', token: rec, body: {'savePdfs': false})).statusCode, 403);
      final changed = await ok(await s.call('PUT', '/api/print/settings',
          token: s.admin, body: {'printOnRegister': false, 'whatsappOnRegister': false}));
      expect(changed, {'printOnRegister': false, 'savePdfs': true, 'whatsappOnRegister': false});
      expect((await s.call('PUT', '/api/print/settings', token: s.admin, body: {'savePdfs': 'yes'})).statusCode, 400);
    });
  });

  group('archive', () {
    test('a PDF is saved under pdfs/YYYY/MM with a safe name and recorded', () async {
      final r = await ok(await send(pdf, pid: 'P1/../../evil', ref: 'DIS-2026-0001', print: false), 201);
      final rel = r['archived'] as String;
      final now = DateTime.now();
      expect(rel, startsWith('pdfs/${now.year}/${now.month.toString().padLeft(2, '0')}/P1evil_registration_DIS-2026-0001_'));
      expect(rel, isNot(contains('..')));
      expect(File('${s.appDb.dataDir}/$rel').readAsBytesSync(), pdf);
      final row = s.appDb.db.select('SELECT * FROM pdf_archive;').single;
      expect([row['kind'], row['pid'], row['size'], (row['sha256'] as String).length], ['registration', 'P1/../../evil', pdf.length, 64]);
      expect(r['jobId'], isNull);
    });

    test('only PDFs, up to 20 MB, of a known kind', () async {
      expect((await s.json(await send(utf8.encode('<html>'))))['code'], 'file_type_invalid');
      expect((await s.json(await send(pdf, kind: 'virus')))['code'], 'invalid_input');
      final big = List<int>.filled(20 * 1024 * 1024 + 1, 32)..setRange(0, 5, utf8.encode('%PDF-'));
      expect((await send(big)).statusCode, 413);
      expect(s.count('SELECT COUNT(*) FROM pdf_archive;'), 0);
    });

    test('with saving off, a print-only copy is kept just until printed', () async {
      await s.call('PUT', '/api/print/settings', token: s.admin, body: {'savePdfs': false});
      final r = await ok(await send(pdf), 201);
      expect(r['archived'], isNull);
      final job = await next();
      final path = s.appDb.db.select('SELECT file_path FROM print_jobs WHERE id = ?;', [job!['id']]).first['file_path'] as String;
      expect(path, startsWith('print_queue/'));
      expect(File('${s.appDb.dataDir}/$path').existsSync(), isTrue);
      await ok(await s.call('POST', '/api/print/jobs/${job['id']}/result', token: station, body: {'ok': true}));
      expect(File('${s.appDb.dataDir}/$path').existsSync(), isFalse);
      // Nothing to do at all when both are off.
      await s.call('PUT', '/api/print/settings', token: s.admin, body: {'printOnRegister': false});
      expect(await ok(await send(pdf)), {'archived': null, 'jobId': null});
    });

    test('archived PDFs are part of the backups', () async {
      final dir = await Directory.systemTemp.createTemp('hospital_pdf_backup_');
      addTearDown(() => dir.delete(recursive: true));
      s.appDb.setBackupDir(dir.path);
      final rel = (await ok(await send(pdf, print: false), 201))['archived'] as String;
      await s.appDb.createBackup();
      expect(File('${dir.path}/$rel').readAsBytesSync(), pdf);
      expect(AppDatabase.fileFolders, contains('pdfs'));
    });
  });

  group('print station', () {
    test('jobs wait in the queue until the station takes them, in order', () async {
      final a = (await ok(await send(pdf, ref: 'A'), 201))['jobId'];
      final b = (await ok(await send(pdf, kind: 'receipt', ref: 'B'), 201))['jobId'];
      expect((await ok(await s.call('GET', '/api/print/station', token: rec)))['queued'], 2);

      final first = await next();
      expect([first!['id'], first['status'], first['attempts']], [a, 'printing', 1]);
      final file = await s.call('GET', '/api/print/jobs/$a/file', token: station);
      expect(file.headers['content-type'], 'application/pdf');
      expect(await file.read().expand((c) => c).toList(), pdf);
      final done = await ok(await s.call('POST', '/api/print/jobs/$a/result', token: station, body: {'ok': true}));
      expect(done['status'], 'printed');

      final second = await next();
      expect(second!['id'], b);
      final failed = await ok(await s.call('POST', '/api/print/jobs/$b/result',
          token: station, body: {'ok': false, 'error': 'Out of paper'}));
      expect([failed['status'], failed['error']], ['failed', 'Out of paper']);
      expect(await next(), isNull);

      // Admin sees it and can send it again.
      final jobs = await s.json(await s.call('GET', '/api/print/jobs?status=failed', token: s.admin)) as List;
      expect(jobs.single['id'], b);
      expect((await s.call('GET', '/api/print/jobs', token: rec)).statusCode, 403);
      await ok(await s.call('POST', '/api/print/jobs/$b/retry', token: s.admin));
      expect((await next())!['attempts'], 2);
    });

    test('registration papers are not queued when "print on register" is off; others still are', () async {
      await s.call('PUT', '/api/print/settings', token: s.admin, body: {'printOnRegister': false});
      expect((await ok(await send(pdf), 201))['jobId'], isNull);
      expect((await ok(await send(pdf, kind: 'receipt'), 201))['jobId'], isNotNull);
    });

    test('a job the station never finished goes back to the queue', () async {
      final id = (await ok(await send(pdf), 201))['jobId'];
      await next();
      expect(await next(), isNull);
      s.appDb.db.execute("UPDATE print_jobs SET claimed_at = datetime('now', '-10 minutes') WHERE id = ?;", [id]);
      expect((await next())!['id'], id);
    });

    test('status shows online, the station and its printer', () async {
      var st = await ok(await s.call('GET', '/api/print/station', token: s.admin));
      expect([st['online'], st['printerName']], [false, null]);
      st = await ok(await s.call('POST', '/api/print/station/heartbeat',
          token: station, body: {'stationName': 'RECEPTION-PC', 'printerName': 'HP LaserJet'}));
      expect([st['online'], st['stationName'], st['printerName']], [true, 'RECEPTION-PC', 'HP LaserJet']);
      s.appDb.putSetting('station_seen_at', DateTime.now().toUtc().subtract(const Duration(minutes: 5)).toIso8601String());
      expect((await ok(await s.call('GET', '/api/print/station', token: s.admin)))['online'], false);
    });

    test('the Writer can send letters to print but cannot be the station', () async {
      final writer = await s.makeUser('kateb', 'Writer');
      expect((await send(pdf, kind: 'letter', ref: 'OUT-2026-0001', token: writer)).statusCode, 201);
      expect((await s.call('GET', '/api/print/settings', token: writer)).statusCode, 200);
      expect((await s.call('POST', '/api/print/station/next', token: writer)).statusCode, 403);
      expect((await s.call('POST', '/api/print/station/heartbeat', token: writer, body: {})).statusCode, 403);
      expect((await s.call('GET', '/api/print/jobs/1/file', token: writer)).statusCode, 403);
    });

    test('signed-out devices get nothing', () async {
      expect((await s.call('GET', '/api/print/settings')).statusCode, 401);
      expect((await s.call('POST', '/api/print/station/next')).statusCode, 401);
    });
  });
}
