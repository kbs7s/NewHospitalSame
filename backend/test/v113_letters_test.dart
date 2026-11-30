import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';

import 'helpers.dart';

/// 1.13.0, stage A: the Writer's letters like the hospital's "official
/// letters" program — the birth statement, CC lines, the archive's counts
/// and search, the duplicate-number warning, the letterhead settings and
/// the import of that program's backup.
void main() {
  late TestServer s;
  late String writer;
  setUp(() async {
    s = await TestServer.start();
    writer = await s.makeUser('kateb', 'Writer');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String? token, String m, String path, [Object? body]) async {
    final Response r = await s.call(m, path, token: token, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : jsonDecode(text));
  }

  Future<Map> issue(Map<String, Object?> body) async {
    final (c, l) = await call(writer, 'POST', '/api/letters', {
      'direction': 'outgoing',
      'issue': true,
      'correspondent': 'مديرية الصحة',
      'subject': 'م',
      'body': 'نص',
      ...body,
    });
    expect(c, 201, reason: '$l');
    return l as Map;
  }

  test('a birth statement with its fields; CC on every type; other fields dropped', () async {
    final b = await issue({
      'letterType': 'birth',
      'patientName': 'زينب علي',
      'fields': {
        'husband': 'حسن',
        'birthDate': '2026-10-20',
        'birthTime': '08:30',
        'birthType': 'قيصرية',
        'babySex': 'twins',
        'weight': '3.1',
        'doctor': 'هدى',
        'doctorSex': 'F',
        'cc': 'دائرة الأحوال المدنية',
        'operation': 'not a birth field',
      },
    });
    expect(b['letterType'], 'birth');
    expect((b['fields'] as Map)['babySex'], 'twins');
    expect((b['fields'] as Map)['cc'], 'دائرة الأحوال المدنية');
    expect((b['fields'] as Map).containsKey('operation'), isFalse);
    final f = await issue({'letterType': 'free', 'fields': {'cc': 'أ\nب'}});
    expect((f['fields'] as Map)['cc'], 'أ\nب');
    final r = await issue({'letterType': 'medical_report', 'fields': {'extra': 'سطر', 'patientSex': 'F'}});
    expect((r['fields'] as Map)['extra'], 'سطر');
    final c = await issue({'letterType': 'confirmation', 'fields': {'docKind': 'قائمة الحساب'}});
    expect((c['fields'] as Map)['docKind'], 'قائمة الحساب');
    final l = await issue({'letterType': 'sick_leave', 'fields': {'leaveFrom': '2026-10-21', 'doctorSex': 'F', 'periodDays': 'أسبوعين'}});
    expect((l['fields'] as Map)['leaveFrom'], '2026-10-21');
  });

  test('a used number: the warning names the earlier letter\'s type and patient', () async {
    final a = await issue({'letterType': 'medical_report', 'patientName': 'علي حسن'});
    final (c, e) = await call(writer, 'POST', '/api/letters', {
      'direction': 'outgoing',
      'issue': true,
      'number': a['number'],
      'correspondent': 'x',
      'subject': 'y',
      'body': 'z',
    });
    expect(c, 409);
    expect((e as Map)['code'], 'letter_number_taken');
    expect(e['params'], containsPair('type', 'medical_report'));
    expect(e['params'], containsPair('who', 'علي حسن'));
  });

  test('the archive: counts per type, and one search over the text and every field', () async {
    await issue({'letterType': 'medical_report', 'body': 'أجريت له عملية فتق'});
    await issue({'letterType': 'birth', 'fields': {'husband': 'جاسم محمد'}});
    await issue({'letterType': 'birth'});
    final (_, st) = await call(writer, 'GET', '/api/letters/stats');
    expect((st as Map)['all'], 3);
    expect(st['today'], 3);
    expect(st['month'], 3);
    expect((st['byType'] as Map)['birth'], 2);
    expect((st['byType'] as Map)['medical_report'], 1);
    Future<int> found(String q) async =>
        ((await call(writer, 'GET', '/api/letters?q=${Uri.encodeQueryComponent(q)}')).$2 as Map)['total'] as int;
    expect(await found('فتق'), 1); // the text
    expect(await found('جاسم'), 1); // a field
    expect(await found('kateb'), 3); // the writer
    for (final role in ['Doctor', 'Reception', 'Nurse', 'Billing']) {
      final t = await s.makeUser('u$role', role);
      expect((await call(t, 'GET', '/api/letters/stats')).$1, 403, reason: role);
      expect((await call(t, 'POST', '/api/letters/import-html', {'data': {'docs': []}})).$1, 403, reason: role);
    }
    expect((await call(writer, 'POST', '/api/letters/import-html', {'data': {'docs': []}})).$1, 403);
  });

  test('letterhead settings: Admin all of it, the Writer only the print options', () async {
    final (_, d) = await call(writer, 'GET', '/api/settings/letters');
    expect((d as Map)['topLine'], 'جمهورية العراق');
    expect(d['dept'], 'الشؤون الإدارية / الأرشيف');
    expect([d['fontSize'], d['plainTop'], d['printWriter']], [16, 45, true]);
    expect((await call(writer, 'PUT', '/api/settings/letters', {'org': 'x'})).$1, 403);
    final (c, w) = await call(writer, 'PUT', '/api/settings/letters', {'fontSize': 14, 'plainTop': 50, 'printWriter': false});
    expect([c, (w as Map)['fontSize'], w['plainTop'], w['printWriter']], [200, 14, 50, false]);
    expect((await call(writer, 'PUT', '/api/settings/letters', {'fontSize': 40})).$1, 400);
    final (c2, a) = await call(s.admin, 'PUT', '/api/settings/letters',
        {'topLine': 'جمهورية العراق', 'org': 'مستشفى الاختبار', 'dept': 'الأرشيف', 'contact': 'بغداد\n0770', 'closing': 'مع الاحترام'});
    expect([c2, (a as Map)['org'], a['contact'], a['closing']], [200, 'مستشفى الاختبار', 'بغداد\n0770', 'مع الاحترام']);
    const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
    final (c3, h) = await call(s.admin, 'PUT', '/api/settings/letters/header-image', {'mime': 'image/png', 'dataBase64': png});
    expect([c3, (h as Map)['headerImageMime']], [200, 'image/png']);
    expect((await call(writer, 'PUT', '/api/settings/letters/header-image', {'mime': 'image/png', 'dataBase64': png})).$1, 403);
    final (_, gone) = await call(s.admin, 'DELETE', '/api/settings/letters/header-image');
    expect((gone as Map)['headerImageBase64'], isNull);
  });

  test('import the official letters program\'s backup: types, fields, clashes, settings only when ticked', () async {
    final mine = await issue({'letterType': 'free', 'number': '3000'});
    expect(mine['number'], '3000');
    final data = {
      'app': 'official-letters',
      'v': 1,
      'settings': {'org': 'مستشفى قديم', 'sigTitle': 'الدكتور', 'sigName': 'س', 'sigPos': 'المدير', 'size': 15},
      'docs': [
        {
          'id': 'd1', 'type': 'report', 'number': '2990', 'date': '2026-09-01', 'sendto': 'وزارة الصحة', 'subject': 'تقرير طبي', //
          'body': 'نص التقرير', 'cc': 'جهة', 'user': 'kateb-old',
          'f': {'pname': 'مريم', 'gender': 'أنثى', 'inDate': '2026-08-01', 'drGender': 'أنثى', 'doctor': 'هدى', 'anesth': 'التخدير العام', 'opClass': 'كبرى'},
          'created': '2026-09-01T09:00:00.000Z',
        },
        {'id': 'd2', 'type': 'leave', 'number': '2991', 'date': '2026-09-02', 'sendto': 'دائرة', 'subject': 'إجازة مرضية', 'body': 'ولادة قيصرية', 'f': {'pname': 'علي', 'gender': 'ذكر', 'days': '7', 'job': 'معلم'}},
        {'id': 'd3', 'type': 'birth', 'number': '3000', 'date': '2026-09-03', 'sendto': 'الأحوال', 'subject': 'تأييد ولادة', 'body': 'x', 'f': {'pname': 'زينب', 'father': 'حسن', 'babySex': 'توأم'}},
        {'id': 'd4', 'type': 'unknown'},
      ],
    };
    final (c, p) = await call(s.admin, 'POST', '/api/letters/import-html', {'data': data, 'dryRun': true});
    expect(c, 200);
    expect([(p as Map)['toImport'], p['invalid'], p['duplicateNumbers'], p['hasSettings']], [3, 1, ['3000'], true]);
    expect((p['byType'] as Map)['birth'], 1);
    expect(p['nextNumber'], 3001);
    final (c2, done) = await call(s.admin, 'POST', '/api/letters/import-html', {'data': data, 'dryRun': false});
    expect([c2, (done as Map)['imported']], [200, 3]);
    final list = ((await call(s.admin, 'GET', '/api/letters?q=مريم')).$2 as Map)['items'] as List;
    final m = list.single as Map;
    expect([m['letterType'], m['patientName'], m['correspondent'], m['writerName'], m['letterDate']],
        ['medical_report', 'مريم', 'وزارة الصحة', 'kateb-old', '2026-09-01']);
    expect(m['fields'], containsPair('patientSex', 'F'));
    expect(m['fields'], containsPair('doctorSex', 'F'));
    expect(m['fields'], containsPair('admissionDate', '2026-08-01'));
    expect(m['fields'], containsPair('cc', 'جهة'));
    final leave = (((await call(s.admin, 'GET', '/api/letters?letterType=sick_leave')).$2 as Map)['items'] as List).single as Map;
    expect(leave['fields'], containsPair('diagnosis', 'ولادة قيصرية'));
    expect(leave['fields'], containsPair('periodDays', '7'));
    final birth = (((await call(s.admin, 'GET', '/api/letters?letterType=birth')).$2 as Map)['items'] as List).single as Map;
    expect(birth['fields'], containsPair('babySex', 'twins'));
    expect(birth['fields'], containsPair('husband', 'حسن'));
    // Settings were not ticked: unchanged.
    expect(((await call(s.admin, 'GET', '/api/settings/letters')).$2 as Map)['org'], '');
    // Again: nothing new; with settings ticked they come in.
    final (_, again) = await call(s.admin, 'POST', '/api/letters/import-html', {'data': data, 'dryRun': false, 'settings': true});
    expect([(again as Map)['imported'], again['alreadyImported']], [0, 3]);
    final st = (await call(s.admin, 'GET', '/api/settings/letters')).$2 as Map;
    expect([st['org'], st['signatureLines'], st['fontSize']], ['مستشفى قديم', ['الدكتور', 'س', 'المدير'], 15]);
    expect(((await call(writer, 'GET', '/api/letters/next-number')).$2 as Map)['next'], 3001);
    expect((await call(s.admin, 'POST', '/api/letters/import-html', {'data': {'nothing': 1}})).$2['code'], 'letters_import_invalid');
  });

  test('an old letters table learns the birth statement', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_letters_');
    final path = '${dir.path}/old.db';
    AppDatabase.open(path: path).close();
    final raw = sqlite3.open(path);
    final sql = raw.select("SELECT sql FROM sqlite_master WHERE name = 'letters';").first['sql'] as String;
    raw.execute('PRAGMA foreign_keys = OFF;');
    raw.execute(sql.replaceFirst('CREATE TABLE letters', 'CREATE TABLE letters_old').replaceFirst(", 'birth'", ''));
    raw.execute('DROP TABLE letters;');
    raw.execute('ALTER TABLE letters_old RENAME TO letters;');
    raw.execute("INSERT INTO letters (direction, status, number, subject, created_by, letter_type) VALUES ('outgoing', 'issued', '7', 's', 'k', 'free');");
    expect(() => raw.execute("INSERT INTO letters (direction, subject, created_by, letter_type) VALUES ('outgoing', 's', 'k', 'birth');"),
        throwsA(isA<SqliteException>()));
    raw.dispose();
    final db = AppDatabase.open(path: path);
    db.db.execute("INSERT INTO letters (direction, subject, created_by, letter_type) VALUES ('outgoing', 's', 'k', 'birth');");
    expect([for (final r in db.db.select('SELECT letter_type, number FROM letters ORDER BY id;')) '${r['letter_type']}:${r['number']}'],
        ['free:7', 'birth:null']);
    db.close();
    await dir.delete(recursive: true);
  });
}
