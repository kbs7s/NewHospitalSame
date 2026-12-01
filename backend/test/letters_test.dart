import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// The Writer role: incoming/outgoing letters, scans, the limited
/// patient lookup, the "has documents" mark and the letter footer.
void main() {
  late TestServer s;
  late String writer, writer2;
  final year = DateTime.now().year;

  setUp(() async {
    s = await TestServer.start();
    writer = await s.makeUser('kateb', 'Writer');
    writer2 = await s.makeUser('kateb2', 'Writer');
    await s.addPatient('P1', extra: {'pName': 'علي حسن', 'pAge': '42', 'pSex': 'M', 'notes': 'secret notes', 'phone': '0770'});
  });
  tearDown(() => s.close());

  Future<Map<String, dynamic>> ok(Response r, [int status = 200]) async {
    final body = await r.readAsString();
    expect(r.statusCode, status, reason: body);
    return (jsonDecode(body) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> incoming({String? token, Map<String, Object?> extra = const {}}) async => ok(
      await s.call('POST', '/api/letters', token: token ?? writer, body: {
        'direction': 'incoming',
        'correspondent': 'Ministry of Health',
        'subject': 'Staff training',
        'theirReference': 'MOH/77',
        'letterDate': '2026-10-01',
        ...extra,
      }),
      201);

  Future<Map<String, dynamic>> draft({String? token, Map<String, Object?> extra = const {}}) async => ok(
      await s.call('POST', '/api/letters', token: token ?? writer, body: {
        'direction': 'outgoing',
        'language': 'ar',
        'correspondent': 'Health Directorate',
        'subject': 'Request',
        'body': 'نرجو الموافقة',
        ...extra,
      }),
      201);

  Future<Response> upload(int id, List<int> bytes, {String name = 'scan.pdf', String? token}) async =>
      s.handler(Request('POST', Uri.parse('http://localhost/api/letters/$id/attachments'),
          headers: {
            'authorization': 'Bearer ${token ?? writer}',
            'content-type': 'application/octet-stream',
            'x-file-name': Uri.encodeComponent(name),
          },
          body: bytes));

  final pdf = utf8.encode('%PDF-1.4\n% test\n');
  final png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13];

  group('letters', () {
    test('an incoming letter is registered at once with its number', () async {
      final l = await incoming();
      expect([l['status'], l['number'], l['direction'], l['theirReference']],
          ['issued', 'IN-$year-0001', 'incoming', 'MOH/77']);
      expect(l['receivedAt'], isNotNull);
      expect((await incoming())['number'], 'IN-$year-0002');
      final bad = await s.json(await s.call('POST', '/api/letters',
          token: writer, body: {'direction': 'incoming', 'subject': 'x'}));
      expect([bad['code'], bad['params']['field']], ['letter_field_required', 'correspondent']);
    });

    test('an outgoing letter is drafted, edited, then issued; later edits keep the number and old text', () async {
      final d = await draft(extra: {'body': null});
      expect([d['status'], d['number']], ['draft', null]);
      final missing = await s.json(await s.call('POST', '/api/letters/${d['id']}/issue', token: writer));
      expect([missing['code'], missing['params']['field']], ['letter_field_required', 'body']);

      await ok(await s.call('PUT', '/api/letters/${d['id']}', token: writer, body: {'body': 'النص', 'pid': 'P1'}));
      expect((await s.call('PUT', '/api/letters/${d['id']}', token: writer2, body: {'body': 'x'})).statusCode, 403);
      final issued = await ok(await s.call('POST', '/api/letters/${d['id']}/issue', token: writer));
      // 1.8.0: outgoing letters use one plain number series (like the old
      // Access program) and can be edited after saving; the number stays
      // and the old text is kept.
      expect([issued['status'], issued['number'], issued['patientName']], ['issued', '1', 'علي حسن']);
      final edited = await ok(await s.call('PUT', '/api/letters/${d['id']}', token: writer2, body: {'body': 'y'}));
      expect([edited['number'], edited['body']], ['1', 'y']);
      expect((edited['versions'] as List).single['oldValues'], {'body': 'النص'});
      expect((await s.json(await s.call('DELETE', '/api/letters/${d['id']}', token: s.admin)))['code'],
          'letter_not_draft');
      final moves = await s.json(await s.call('GET', '/api/patients/P1/movements', token: s.admin)) as List;
      expect(moves.map((m) => m['action']), contains('Letter issued'));
    });

    test('a reply answers an incoming letter', () async {
      final inc = await incoming();
      final reply = await draft(extra: {'replyToId': inc['id']});
      expect(reply['replyTo']['number'], inc['number']);
      await ok(await s.call('POST', '/api/letters/${reply['id']}/issue', token: writer));
      final after = await ok(await s.call('GET', '/api/letters/${inc['id']}', token: writer));
      expect([after['replied'], (after['replies'] as List).single['number']], [true, '1']);
      expect((after['history'] as List).map((h) => h['action']), contains('answered'));
      final unanswered = await ok(await s.call('GET', '/api/letters?unanswered=true', token: writer));
      expect(unanswered['total'], 0);
      // Only an issued incoming letter can be answered.
      expect((await s.json(await s.call('POST', '/api/letters',
          token: writer, body: {'direction': 'outgoing', 'replyToId': reply['id']})))['code'], 'letter_not_found');
    });

    test('cancel needs a reason, keeps the number; numbers are never reused; drafts can be deleted', () async {
      final a = await incoming();
      expect((await s.json(await s.call('POST', '/api/letters/${a['id']}/cancel', token: writer, body: {'reason': ''})))['code'],
          'reason_required');
      expect((await s.call('POST', '/api/letters/${a['id']}/cancel', token: writer2, body: {'reason': 'x'})).statusCode, 403);
      final c = await ok(await s.call('POST', '/api/letters/${a['id']}/cancel', token: writer, body: {'reason': 'Duplicate'}));
      expect([c['status'], c['number'], c['cancelReason']], ['cancelled', 'IN-$year-0001', 'Duplicate']);
      expect((await incoming())['number'], 'IN-$year-0002');

      final d = await draft();
      expect((await s.call('DELETE', '/api/letters/${d['id']}', token: writer2)).statusCode, 403);
      expect((await s.call('DELETE', '/api/letters/${d['id']}', token: writer)).statusCode, 200);
      expect((await s.call('GET', '/api/letters/${d['id']}', token: writer)).statusCode, 404);
    });

    test('register: filters, search and paging', () async {
      await incoming();
      await incoming(extra: {'subject': 'Medicine shortage', 'pid': 'P1'});
      final d = await draft();
      await s.call('POST', '/api/letters/${d['id']}/issue', token: writer);
      await draft(extra: {'subject': 'Still a draft'});
      Future<Map> list(String q) async => ok(await s.call('GET', '/api/letters?$q', token: writer));
      expect((await list(''))['total'], 4);
      expect((await list('direction=incoming'))['total'], 2);
      expect((await list('status=draft'))['total'], 1);
      expect((await list('q=shortage'))['total'], 1);
      expect((await list('q=علي'))['total'], 1);
      expect((await list('direction=outgoing&status=issued'))['total'], 1);
      expect((await list('pageSize=3&page=2'))['items'], hasLength(1));
      expect((await list('unanswered=true'))['total'], 2);
      expect((await s.call('GET', '/api/letters?direction=sideways', token: writer)).statusCode, 400);
    });
  });

  group('attachments', () {
    test('PDF, JPG and PNG are accepted by their content, stored on disk, and downloadable', () async {
      final l = await incoming();
      final r = await ok(await upload(l['id'] as int, pdf, name: 'كتاب الوزارة.pdf'), 201);
      final a = (r['attachments'] as List).single;
      expect([a['mime'], a['size'], a['fileName']], ['application/pdf', pdf.length, 'كتاب الوزارة.pdf']);
      // Named .pdf but actually a PNG: stored as what it really is.
      final r2 = await ok(await upload(l['id'] as int, png, name: 'photo.pdf'), 201);
      expect((r2['attachments'] as List).last['mime'], 'image/png');

      final stored = Directory('${s.appDb.dataDir}/files/letters/${l['id']}').listSync();
      expect(stored, hasLength(2));
      final row = s.appDb.db.select('SELECT sha256 FROM letter_attachments WHERE id = ?;', [a['id']]).first;
      expect(row['sha256'], hasLength(64));

      final dl = await s.call('GET', '/api/letters/${l['id']}/attachments/${a['id']}', token: writer);
      expect(dl.statusCode, 200);
      expect(dl.headers['content-type'], 'application/pdf');
      expect(dl.headers['content-disposition'], contains('attachment'));
      expect(await dl.read().expand((c) => c).toList(), pdf);
      final hist = (await ok(await s.call('GET', '/api/letters/${l['id']}', token: writer)))['history'] as List;
      expect(hist.map((h) => h['action']), containsAll(['attached', 'downloaded']));
    });

    test('other files, empty files and files over 10 MB are refused', () async {
      final l = await incoming();
      expect((await s.json(await upload(l['id'] as int, utf8.encode('MZ executable'), name: 'x.pdf')))['code'],
          'file_type_invalid');
      expect((await s.json(await upload(l['id'] as int, [], name: 'x.pdf')))['code'], 'file_type_invalid');
      final big = List<int>.filled(10 * 1024 * 1024 + 1, 0)..setRange(0, pdf.length, pdf);
      final r = await upload(l['id'] as int, big);
      expect(r.statusCode, 413);
      expect((jsonDecode(await r.readAsString()) as Map)['code'], 'file_too_large');
      expect(s.count('SELECT COUNT(*) FROM letter_attachments;'), 0);
    });

    test('only on received letters or outgoing drafts; only letter roles can download', () async {
      final d = await draft();
      await ok(await upload(d['id'] as int, pdf), 201);
      await s.call('POST', '/api/letters/${d['id']}/issue', token: writer);
      expect((await s.json(await upload(d['id'] as int, pdf)))['code'], 'letter_not_draft');

      final att = s.appDb.db.select('SELECT id FROM letter_attachments;').first['id'];
      for (final role in ['Doctor', 'Reception', 'Nurse', 'Billing']) {
        final t = await s.makeUser('x$role', role);
        expect((await s.call('GET', '/api/letters/${d['id']}/attachments/$att', token: t)).statusCode, 403, reason: role);
      }
      expect((await s.call('GET', '/api/letters/${d['id']}/attachments/$att', token: s.admin)).statusCode, 200);
    });

    test('backups keep the scans, and a restore puts missing ones back', () async {
      final dir = await Directory.systemTemp.createTemp('hospital_letter_backup_');
      addTearDown(() => dir.delete(recursive: true));
      s.appDb.setBackupDir(dir.path);
      final l = await incoming();
      await ok(await upload(l['id'] as int, pdf), 201);
      final backup = await s.appDb.createBackup();
      final copies = Directory('${dir.path}/files/letters/${l['id']}').listSync();
      expect(copies, hasLength(1));

      // The scan is lost on the server PC; restoring brings it back.
      Directory('${s.appDb.dataDir}/files').deleteSync(recursive: true);
      await s.appDb.restoreBackup(File(backup).uri.pathSegments.last);
      expect(Directory('${s.appDb.dataDir}/files/letters/${l['id']}').listSync(), hasLength(1));
      // A second backup doesn't copy the same file again.
      await s.appDb.createBackup();
      expect(Directory('${dir.path}/files/letters/${l['id']}').listSync(), hasLength(1));
    });
  });

  group('the Writer role', () {
    test('reaches letters, the patient lookup and its own account — nothing else', () async {
      for (final path in ['/api/me', '/api/letters', '/api/patients/lookup?q=علي', '/api/settings/branding', '/api/health']) {
        expect((await s.call('GET', path, token: writer)).statusCode, 200, reason: path);
      }
      for (final path in [
        '/api/patients',
        '/api/patients/P1',
        '/api/patients/P1/movements',
        '/api/billing/invoices',
        '/api/billing/statement?pid=P1',
        '/api/tasks',
        '/api/lab/orders',
        '/api/documents',
        '/api/dashboard/summary',
        '/api/reports/summary',
        '/api/or/bookings',
        '/api/appointments',
        '/api/users',
        '/api/whatsapp/log',
      ]) {
        expect((await s.call('GET', path, token: writer)).statusCode, 403, reason: path);
      }
      expect((await s.call('POST', '/api/patients', token: writer, body: {'pid': 'X'})).statusCode, 403);
    });

    test('the lookup shows only what a letter needs', () async {
      final list = await s.json(await s.call('GET', '/api/patients/lookup?q=علي', token: writer)) as List;
      final p = list.single as Map;
      expect(p.keys.toSet(),
          // 1.10.0: the patient's doctor is shown wherever a patient is.
          {'pid', 'pName', 'pAge', 'pSex', 'doctorName', 'roomNumber', 'floor', 'timeIn', 'timeOut', 'discharged',
            'hasDocuments',
            // 1.13.0: the job and address go on a sick-leave letter.
            'pWork', 'location'});
      expect(jsonEncode(p), isNot(contains('secret notes')));
      expect(jsonEncode(p), isNot(contains('0770')));
      expect(await s.json(await s.call('GET', '/api/patients/lookup?q=nobody', token: writer)), isEmpty);
    });

    test('other roles have no access to letters', () async {
      for (final role in ['Doctor', 'Reception', 'Nurse', 'Billing', 'Lab', 'Member']) {
        final t = await s.makeUser('y$role', role);
        expect((await s.call('GET', '/api/letters', token: t)).statusCode, 403, reason: role);
        expect((await s.call('POST', '/api/letters', token: t, body: {'direction': 'incoming'})).statusCode, 403,
            reason: role);
      }
      // Admin sees everything, including Writers' drafts.
      final d = await draft();
      expect((await s.call('GET', '/api/letters/${d['id']}', token: s.admin)).statusCode, 200);
    });
  });

  test('patients with an issued letter or document carry the "has documents" mark', () async {
    Future<bool> mark(String token) async =>
        (await s.json(await s.call('GET', '/api/patients/P1', token: token)))['hasDocuments'] as bool;
    expect(await mark(s.admin), false);
    final d = await draft(extra: {'pid': 'P1'});
    expect(await mark(s.admin), false, reason: 'a draft does not count');
    await s.call('POST', '/api/letters/${d['id']}/issue', token: writer);
    expect(await mark(s.admin), true);
    final nurse = await s.makeUser('nina', 'Nurse');
    expect(await mark(nurse), true, reason: 'every role sees the mark');
    final lookup = await s.json(await s.call('GET', '/api/patients/lookup', token: writer)) as List;
    expect(lookup.single['hasDocuments'], true);

    // A doctor's issued document counts too.
    await s.addPatient('P2');
    final doc = await s.makeUser('karim', 'Doctor');
    final created = await s.json(await s.call('POST', '/api/documents',
        token: doc, body: {'pid': 'P2', 'type': 'referral', 'content': {'referredTo': 'X', 'reason': 'Y'}}));
    await s.call('POST', '/api/documents/${created['id']}/issue', token: doc);
    expect((await s.json(await s.call('GET', '/api/patients/P2', token: nurse)))['hasDocuments'], true);
  });

  test('Admin sets the footer printed on letters and documents', () async {
    expect((await s.json(await s.call('GET', '/api/settings/branding')))['footerText'], '');
    final r = await ok(await s.call('PUT', '/api/settings/branding',
        token: s.admin, body: {'footerText': 'Baghdad, Al-Mansour · 0770 000 0000 · info@hospital.iq'}));
    expect(r['footerText'], contains('Al-Mansour'));
    expect((await s.call('PUT', '/api/settings/branding', token: writer, body: {'footerText': 'x'})).statusCode, 403);
    expect((await s.json(await s.call('PUT', '/api/settings/branding',
        token: s.admin, body: {'footerText': 'x' * 501})))['code'], 'footer_invalid');
  });
}
