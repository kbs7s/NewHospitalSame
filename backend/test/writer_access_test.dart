import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/utils/access_import.dart';

import 'helpers.dart';

/// 1.8.0: outgoing letters work like the hospital's old Access writer
/// program (four letter types, one plain number series, save & print in
/// one step, edits after saving with the old text kept), plus importing
/// that program's letters.
void main() {
  late TestServer s;
  late String writer;
  setUp(() async {
    s = await TestServer.start();
    writer = await s.makeUser('writer1', 'Writer');
  });
  tearDown(() => s.close());

  Future<Map<String, dynamic>> ok(dynamic r, [int status = 200]) async {
    final res = await r;
    final body = await s.json(res);
    expect(res.statusCode, status, reason: '$body');
    return (body as Map).cast<String, dynamic>();
  }

  Map<String, Object?> medicalReport({Object? number, bool? allowDuplicate}) => {
        'direction': 'outgoing',
        'issue': true,
        if (number != null) 'number': number,
        if (allowDuplicate != null) 'allowDuplicateNumber': allowDuplicate,
        'letterType': 'medical_report',
        'correspondent': 'دائرة صحة بغداد',
        'subject': 'تقرير طبي',
        'patientName': 'مريض تجريبي',
        'body': 'نص التقرير',
        'fields': {
          'patientSex': 'M',
          'operation': 'استئصال الزائدة',
          'doctor': 'د. تجريبي',
          'anaesthesia': 'التخدير العام',
          'notAField': 'dropped',
        },
      };

  group('outgoing letters', () {
    test('save & print in one step, with the next number of one plain series', () async {
      expect((await ok(s.call('GET', '/api/letters/next-number', token: writer)))['next'], 1);
      final first = await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport()), 201);
      expect([first['status'], first['number'], first['letterType'], first['writerName']],
          ['issued', '1', 'medical_report', 'writer1']);
      expect(first['letterDate'], DateTime.now().toIso8601String().substring(0, 10));
      // Only the medical report's own fields are kept.
      expect((first['fields'] as Map).containsKey('notAField'), isFalse);
      expect((first['fields'] as Map)['anaesthesia'], 'التخدير العام');
      expect((await ok(s.call('GET', '/api/letters/next-number', token: writer)))['next'], 2);

      // The writer may type another number; the series continues after it.
      final typed = await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport(number: '2989')), 201);
      expect(typed['number'], '2989');
      expect((await ok(s.call('GET', '/api/letters/next-number', token: writer)))['next'], 2990);

      // A number already used is refused unless the writer confirms it.
      final dup = await s.call('POST', '/api/letters', token: writer, body: medicalReport(number: 2989));
      expect(dup.statusCode, 409);
      expect((await s.json(dup))['code'], 'letter_number_taken');
      final forced = await ok(
          s.call('POST', '/api/letters', token: writer, body: medicalReport(number: 2989, allowDuplicate: true)), 201);
      expect(forced['number'], '2989');
      expect((await s.call('POST', '/api/letters', token: writer, body: medicalReport(number: '12a'))).statusCode, 400);

      // Admin can move the series on.
      expect((await s.call('PUT', '/api/letters/next-number', token: writer, body: {'next': 5000})).statusCode, 403);
      await ok(s.call('PUT', '/api/letters/next-number', token: s.admin, body: {'next': 5000}));
      final later = await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport()), 201);
      expect(later['number'], '5000');
    });

    test('an issued letter can be edited and printed again: the number stays, the old text is kept', () async {
      final l = await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport()), 201);
      final other = await s.makeUser('writer2', 'Writer');
      final edited = await ok(s.call('PUT', '/api/letters/${l['id']}',
          token: other, body: {'body': 'نص معدّل', 'number': '999', 'correspondent': 'جهة أخرى'}));
      expect([edited['number'], edited['body'], edited['correspondent']], ['1', 'نص معدّل', 'جهة أخرى']);
      final versions = edited['versions'] as List;
      expect(versions.single['editedBy'], 'writer2');
      expect(versions.single['oldValues'], {'body': 'نص التقرير', 'correspondent': 'دائرة صحة بغداد'});
      expect((edited['history'] as List).map((h) => h['action']), contains('edited'));
      // Required fields can't be emptied; cancelled letters can't change.
      expect((await s.call('PUT', '/api/letters/${l['id']}', token: writer, body: {'body': ''})).statusCode, 400);
      await ok(s.call('POST', '/api/letters/${l['id']}/cancel', token: writer, body: {'reason': 'خطأ'}));
      expect((await s.call('PUT', '/api/letters/${l['id']}', token: writer, body: {'body': 'x'})).statusCode, 400);
    });

    test('received letters keep IN- numbers and stay unchangeable', () async {
      final inc = await ok(
          s.call('POST', '/api/letters',
              token: writer, body: {'direction': 'incoming', 'correspondent': 'وزارة', 'subject': 'كتاب'}),
          201);
      expect(inc['number'], startsWith('IN-'));
      expect((await s.call('PUT', '/api/letters/${inc['id']}', token: writer, body: {'subject': 'x'})).statusCode, 400);
      expect((await ok(s.call('GET', '/api/letters/next-number', token: writer)))['next'], 1);
    });

    test('a confirmation finds the medical report by its number', () async {
      await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport(number: 4321)), 201);
      final found = await ok(s.call('GET', '/api/letters/by-number/4321', token: writer));
      expect([found['number'], found['patientName'], found['patientSex']], ['4321', 'مريض تجريبي', 'M']);
      expect((await s.call('GET', '/api/letters/by-number/1', token: writer)).statusCode, 404);
    });

    test('suggestions: earlier values, most used first; doctors also from the doctor list', () async {
      for (final to in ['جهة أ', 'جهة ب', 'جهة ب']) {
        await ok(s.call('POST', '/api/letters', token: writer, body: {...medicalReport(), 'correspondent': to}), 201);
      }
      await ok(s.call('POST', '/api/letters', token: writer, body: {
        'direction': 'outgoing', 'issue': true, 'letterType': 'sick_leave', 'correspondent': 'جهة ب',
        'subject': 'اجازة مرضية', 'body': 'نص', 'fields': {'job': 'معلم', 'address': 'بغداد', 'doctor': 'د. ثان'},
      }), 201);
      s.appDb.db.execute("INSERT INTO doctors (name, type) VALUES ('د. من القائمة', 'surgeon');");
      Future<List> sug(String f) async => await s.json(await s.call('GET', '/api/letters/suggestions?field=$f', token: writer)) as List;
      expect(await sug('correspondent'), ['جهة ب', 'جهة أ']);
      expect(await sug('job'), ['معلم']);
      expect(await sug('address'), ['بغداد']);
      expect(await sug('doctor'), containsAll(['د. تجريبي', 'د. ثان', 'د. من القائمة']));
      expect((await s.call('GET', '/api/letters/suggestions?field=password', token: writer)).statusCode, 400);
    });

    test('the register filters by type and searches patient, recipient, number, subject and writer', () async {
      await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport(number: 70)), 201);
      await ok(s.call('POST', '/api/letters', token: writer, body: {
        'direction': 'outgoing', 'issue': true, 'letterType': 'sick_leave', 'correspondent': 'وزارة التربية',
        'subject': 'اجازة مرضية', 'body': 'نص', 'patientName': 'مريضة ثانية',
      }), 201);
      Future<int> total(String q) async => (await ok(s.call('GET', '/api/letters?$q', token: writer)))['total'] as int;
      expect(await total('letterType=sick_leave'), 1);
      expect(await total('letterType=medical_report'), 1);
      expect(await total('q=${Uri.encodeQueryComponent('مريضة ثانية')}'), 1);
      expect(await total('q=writer1'), 2);
      expect(await total('q=70'), 1);
      expect((await s.call('GET', '/api/letters?letterType=poem', token: writer)).statusCode, 400);
    });
  });

  group('letter settings', () {
    test('signature, slogan and footer image: Writer reads, Admin changes', () async {
      final defaults = await ok(s.call('GET', '/api/settings/letters', token: writer));
      expect(defaults['signatureLines'], hasLength(3));
      expect(defaults['slogan'], isNotEmpty);
      expect(defaults['footerImageBase64'], isNull);
      expect((await s.call('PUT', '/api/settings/letters', token: writer, body: {'slogan': 'x'})).statusCode, 403);
      final changed = await ok(s.call('PUT', '/api/settings/letters',
          token: s.admin, body: {'signatureLines': ['المدير', 'اسم'], 'slogan': 'شعار'}));
      expect([changed['signatureLines'], changed['slogan']], [['المدير', 'اسم'], 'شعار']);
      expect((await s.call('PUT', '/api/settings/letters',
              token: s.admin, body: {'signatureLines': List.filled(5, 'x')}))
          .statusCode, 400);

      final png = base64Encode([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
      final img = await ok(s.call('PUT', '/api/settings/letters/footer-image',
          token: s.admin, body: {'mime': 'image/png', 'dataBase64': png}));
      expect(img['footerImageBase64'], png);
      final big = base64Encode(List.filled(400 * 1024, 1));
      expect((await s.call('PUT', '/api/settings/letters/footer-image',
              token: s.admin, body: {'mime': 'image/png', 'dataBase64': big}))
          .statusCode, 400);
      expect((await ok(s.call('DELETE', '/api/settings/letters/footer-image', token: s.admin)))['footerImageBase64'],
          isNull);
    });

    test('a Writer can change their own password; Admin sees the sign-in log', () async {
      expect((await s.call('POST', '/api/users/me/password',
              token: writer, body: {'currentPassword': 'pw12', 'newPassword': 'new-pw-1'}))
          .statusCode, 200);
      expect((await s.call('GET', '/api/audit', token: s.admin)).statusCode, 200);
      expect((await s.call('GET', '/api/audit', token: writer)).statusCode, 403);
    });
  });

  group('import from the old Access program', () {
    Map<String, dynamic> sample() => {
          'format': 'shifaa-letters-1',
          'PDATA': [
            {'ID': 1, 'IDNumber': '2980', 'IDDate': '2025-11-06T09:00:00', 'sendto': 'جهة أ', 'Subject': 'تقرير طبي',
              'pname': 'مريض أ', 'Sumall': 'نص أ', 'NUSER': 'كاتب1', 'Dname': null},
            {'ID': 2, 'IDNumber': '2981', 'IDDate': '2025-11-07T09:00:00', 'sendto': 'جهة ب', 'Subject': 'صحة صدور',
              'pname': 'مريض ب', 'Sumall': 'نص ب', 'NUSER': 'كاتب1'},
            {'ID': 3, 'IDNumber': '', 'IDDate': '2025-11-08T09:00:00', 'sendto': 'جهة ج', 'Subject': '',
              'pname': null, 'Sumall': 'نص ج', 'NUSER': 'كاتب2'},
            {'ID': 4, 'IDNumber': '2981', 'IDDate': '2025-11-09T09:00:00', 'sendto': 'جهة د', 'Subject': 'تقرير',
              'pname': 'مريض د', 'Sumall': 'نص د', 'NUSER': 'كاتب2'},
            // An outlier typed long ago, and the most recent letter (by date).
            {'ID': 5, 'IDNumber': '17282', 'IDDate': '2025-11-01T09:00:00', 'sendto': 'جهة هـ', 'Subject': 'موقع رسمي',
              'pname': 'مريض هـ', 'Sumall': 'نص هـ', 'NUSER': 'كاتب1'},
            {'ID': 6, 'IDNumber': '2983', 'IDDate': '2025-12-17T00:30:00', 'sendto': 'جهة و', 'Subject': 'تقرير طبي',
              'pname': 'مريض و', 'Sumall': 'نص و', 'NUSER': 'كاتب1'},
            {'IDNumber': 'no id'},
          ],
          'DDATA': [
            {'ID': 1, 'IDNumber': '2982', 'IDDate': '2025-11-10T08:00:00', 'sendto': 'وزارة', 'Subject': 'اجازة مرضية',
              'pname': 'مريضة ز', 'Sumall': 'تشخيص', 'NUSER': 'كاتب1', 'InTime': '2025-11-01T00:00:00',
              'OutTime': '2025-11-05T00:00:00', 'dname': 'د. ح', 'Peroid': '28 يوم / ثمانية وعشرون يوم',
              'Pworker': 'معلمة', 'Location': 'بغداد'},
          ],
        };

    test('preview first, then one import; numbers kept as they are; a second import adds nothing', () async {
      final preview = await ok(s.call('POST', '/api/letters/import', token: s.admin, body: {'data': sample()}));
      expect(preview['dryRun'], isTrue);
      expect([preview['letters'], preview['sickLeaves'], preview['invalid'], preview['toImport']], [6, 1, 1, 7]);
      expect(preview['byType'], {'medical_report': 3, 'confirmation': 1, 'free': 2, 'sick_leave': 1});
      expect([preview['blankNumbers'], preview['duplicateNumbers']], [1, 1]);
      expect(preview['outlierNumbers'], [17282]);
      expect([preview['numberMin'], preview['numberMax']], [2980, 17282]);
      expect([preview['dateFrom'], preview['dateTo']], ['2025-11-01', '2025-12-17']);
      // Not the highest number (17282, a typing mistake) but the latest letter's.
      expect(preview['nextNumber'], 2984);
      expect(s.count("SELECT COUNT(*) FROM letters;"), 0, reason: 'a preview saves nothing');

      final done = await ok(s.call('POST', '/api/letters/import', token: s.admin, body: {'data': sample(), 'dryRun': false}));
      expect(done['imported'], 7);
      expect(s.count("SELECT COUNT(*) FROM letters WHERE source LIKE 'access:%';"), 7);
      expect(s.count("SELECT COUNT(*) FROM letters WHERE number = '2981';"), 2, reason: 'duplicates kept');
      expect(s.count("SELECT COUNT(*) FROM letters WHERE number IS NULL;"), 1, reason: 'blank kept blank');
      expect((await ok(s.call('GET', '/api/letters/next-number', token: writer)))['next'], 2984);

      final list = await ok(s.call('GET', '/api/letters?letterType=sick_leave', token: writer));
      final sick = (list['items'] as List).single as Map;
      expect([sick['number'], sick['letterDate'], sick['writerName'], sick['imported'], sick['status']],
          ['2982', '2025-11-10', 'كاتب1', true, 'issued']);
      expect(sick['fields'], {
        'admissionDate': '2025-11-01', 'dischargeDate': '2025-11-05', 'job': 'معلمة', 'address': 'بغداد',
        'doctor': 'د. ح', 'periodText': '28 يوم / ثمانية وعشرون يوم', 'diagnosis': 'تشخيص',
      });
      expect(sick['body'], contains('ويحتاج الى إجازة مرضية لمدة ( 28 يوم / ثمانية وعشرون يوم )'));
      expect(sick['body'], contains('تاريخ الدخول : 1/11/2025'));
      // Just after midnight in the hospital is still that day (not the UTC day before).
      final late = (await ok(s.call('GET', '/api/letters?q=2983', token: writer)))['items'] as List;
      expect(late.single['letterDate'], '2025-12-17');
      final medical = (await ok(s.call('GET', '/api/letters?q=2980', token: writer)))['items'] as List;
      expect([medical.single['body'], medical.single['createdBy']], ['نص أ', 'admin']);

      final again = await ok(s.call('POST', '/api/letters/import', token: s.admin, body: {'data': sample(), 'dryRun': false}));
      expect([again['alreadyImported'], again['imported']], [7, 0]);
      expect(s.count("SELECT COUNT(*) FROM letters;"), 7);
    });

    test('all or nothing, and only Admin', () async {
      s.failNext('letter_history');
      final r = await s.call('POST', '/api/letters/import', token: s.admin, body: {'data': sample(), 'dryRun': false});
      expect(r.statusCode, 409);
      expect(s.count("SELECT COUNT(*) FROM letters;"), 0);
      expect((await s.call('POST', '/api/letters/import', token: writer, body: {'data': sample()})).statusCode, 403);
    });

    test("next number: the latest letter's typing mistake and old outliers are left out", () {
      final rows = [
        // 2950–2988 written over November, then the last one typed 2889 (meant 2989).
        for (var i = 0; i <= 38; i++)
          {'ID': i + 1, 'IDNumber': '${2950 + i}', 'IDDate': '2025-11-${(i ~/ 2 + 1).toString().padLeft(2, '0')}T09:${i.toString().padLeft(2, '0')}:00'},
        {'ID': 100, 'IDNumber': '2889', 'IDDate': '2025-12-17T10:00:00'},
        {'ID': 101, 'IDNumber': '255', 'IDDate': '2025-11-30T10:00:00'},
        {'ID': 102, 'IDNumber': '17282', 'IDDate': '2025-11-30T11:00:00'},
      ];
      final preview = importAccessLetters(s.appDb, {'PDATA': rows}, username: 'admin');
      expect(preview['nextNumber'], 2989);
    });

    test('the suggested number skips numbers already used', () async {
      await ok(s.call('PUT', '/api/letters/next-number', token: s.admin, body: {'next': 10}));
      await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport(number: 11)), 201);
      await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport(number: 10, allowDuplicate: true)), 201);
      // 10 and 11 are used, so 12 (the stored next moved on to 12 anyway).
      expect((await ok(s.call('GET', '/api/letters/next-number', token: writer)))['next'], 12);
      await ok(s.call('PUT', '/api/letters/next-number', token: s.admin, body: {'next': 10}));
      expect((await ok(s.call('GET', '/api/letters/next-number', token: writer)))['next'], 12);
    });

    test('letters written here keep the series past the imported ones', () async {
      await ok(s.call('POST', '/api/letters', token: writer, body: medicalReport(number: 3500)), 201);
      final preview = importAccessLetters(s.appDb, sample(), username: 'admin');
      expect(preview['nextNumber'], 3501);
    });

    test('the exporter reads only PDATA and DDATA, read-only, never the users or sign-in log', () {
      final source = File('tool/export_shifaa.ps1').readAsStringSync();
      final code = source.split('\n').where((l) => !l.trimLeft().startsWith('#')).join('\n');
      expect(code.toUpperCase(), isNot(contains('USERS')));
      expect(code.toLowerCase(), isNot(contains('loginaudit')));
      expect(source, contains('Mode=Read'));
      expect(RegExp(r"'(PDATA|DDATA)'").allMatches(code).map((m) => m.group(1)).toSet(), {'PDATA', 'DDATA'});
      expect(code, isNot(contains('INSERT')));
      expect(code, isNot(contains('UPDATE')));
      expect(code, isNot(contains('DELETE')));
    });
  });

  test('a letters table from before 1.8.0 is rebuilt without losing anything', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_letters_');
    final path = '${dir.path}/old.db';
    final first = AppDatabase.open(path: path);
    first.close();
    // Put back the 1.7.0 letters table (UNIQUE numbers, no new columns).
    final raw = sqlite3.open(path);
    raw.execute('PRAGMA foreign_keys = OFF;');
    raw.execute('DROP TABLE letters;');
    raw.execute('''
      CREATE TABLE letters (
        id INTEGER PRIMARY KEY AUTOINCREMENT, number TEXT UNIQUE,
        direction TEXT NOT NULL CHECK (direction IN ('incoming', 'outgoing')),
        status TEXT NOT NULL DEFAULT 'draft', language TEXT NOT NULL DEFAULT 'ar', subject TEXT NOT NULL DEFAULT '',
        body TEXT, correspondent TEXT, their_reference TEXT, letter_date TEXT, received_at TEXT, pid TEXT,
        reply_to_id INTEGER REFERENCES letters(id), signatory_name TEXT, signatory_title TEXT, notes TEXT,
        created_by TEXT NOT NULL, created_at TEXT NOT NULL DEFAULT (datetime('now')),
        updated_at TEXT NOT NULL DEFAULT (datetime('now')), issued_by TEXT, issued_at TEXT, cancelled_by TEXT,
        cancelled_at TEXT, cancel_reason TEXT);
    ''');
    raw.execute("INSERT INTO letters (id, number, direction, status, subject, body, created_by) "
        "VALUES (7, 'OUT-2026-0001', 'outgoing', 'issued', 'قديم', 'نص', 'w1');");
    raw.execute("INSERT INTO letter_attachments (letter_id, file_name, stored_name, mime, size, sha256, uploaded_by) "
        "VALUES (7, 'a.pdf', 's.pdf', 'application/pdf', 1, 'x', 'w1');");
    raw.dispose();

    final db = AppDatabase.open(path: path);
    final row = db.db.select('SELECT * FROM letters WHERE id = 7;').first;
    expect([row['number'], row['subject'], row['letter_type'], row['writer_name']], ['OUT-2026-0001', 'قديم', 'free', 'w1']);
    // Duplicate numbers are now possible (imported Access letters have them).
    db.db.execute("INSERT INTO letters (number, direction, created_by) VALUES ('OUT-2026-0001', 'outgoing', 'w1');");
    expect(db.db.select('PRAGMA foreign_key_check;'), isEmpty);
    expect(db.db.select('SELECT COUNT(*) AS n FROM letter_attachments WHERE letter_id = 7;').first['n'], 1);
    db.close();
    await dir.delete(recursive: true);
  });
}
