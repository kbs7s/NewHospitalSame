import 'dart:io';

import 'package:hospital_backend/db.dart';
import 'package:hospital_backend/routes/lab_routes.dart' show labFlag;
import 'package:hospital_backend/utils/lab_catalog.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// 1.22.0: the lab keeps three departments only — Hematology, Hormones and
/// Chemistry. The catalog has the hormones; the serology tests are gone
/// from it and put away (not deleted) on an upgraded database.
void main() {
  test('the catalog has the three departments only, hormones among them', () {
    expect({for (final p in labProgramCatalog) p.category}, {'Hematology', 'Hormones', 'Chemistry'});
    final codes = [for (final p in labProgramCatalog) ...p.tests.map((t) => t.code)];
    expect(codes, containsAll(['tsh', 'ft4', 'fsh', 'prl', 'cortisol', 'hgb', 'creat', 'ferritin']));
    for (final c in labRetiredCodes) {
      expect(codes, isNot(contains(c)));
    }
    expect(codes.toSet().length, codes.length, reason: 'codes are unique');
    expect(labCatalogDept('tsh'), 'Hormones');
    expect(labCatalogDept('vitd'), 'Chemistry');
  });

  test('a number against a range given only as text is not flagged', () {
    expect(labFlag('6.1', refText: 'M 1.5–12.4 · F: Fol 3.5–12.5'), '');
    expect(labFlag('Positive', refText: 'Negative'), 'A');
    expect(labFlag('Negative', refText: 'Negative'), 'N');
    expect(labFlag('9', low: 1, high: 5), 'H');
  });

  group('server', () {
    late TestServer s;
    setUp(() async => s = await TestServer.start());
    tearDown(() => s.close());

    Future<(int, dynamic)> call(String m, String path, {Object? body}) async {
      final r = await s.call(m, path, token: s.admin, body: body);
      return (r.statusCode, await s.json(r));
    }

    test('the catalog goes in with each test\'s department; a new test starts in Chemistry', () async {
      await call('POST', '/api/lab/tests/catalog');
      final tests = (await call('GET', '/api/lab/tests')).$2 as List;
      final tsh = tests.firstWhere((t) => t['code'] == 'tsh') as Map;
      expect(tsh['dept'], 'Hormones');
      expect(tests.firstWhere((t) => t['code'] == 'wbc')['dept'], 'Hematology');
      expect(tests.where((t) => t['dept'] == null), isEmpty);

      final (c, made) = await call('POST', '/api/lab/tests', body: {'name': 'Ammonia', 'unit': 'µmol/L'});
      expect(c, 201);
      expect((made as Map)['dept'], 'Chemistry');
      final (c2, moved) = await call('PUT', '/api/lab/tests/${made['id']}', body: {'name': 'Ammonia', 'dept': 'Hormones'});
      expect(c2, 200);
      expect((moved as Map)['dept'], 'Hormones');
      expect((await call('PUT', '/api/lab/tests/${made['id']}', body: {'name': 'Ammonia', 'dept': 'Serology'})).$1, 400);
    });
  });

  test('an upgraded database puts the serology tests away and gives the rest a department', () {
    final dir = Directory.systemTemp.createTempSync('lab122');
    final path = '${dir.path}/h.db';
    try {
      var a = AppDatabase.open(path: path);
      for (final (code, name, group) in const [
        ('crp', 'C-Reactive Protein', 'Inflammation & Rheumatology (CRP, ASO, RF)'),
        ('ferritin', 'Serum Ferritin', 'Inflammation & Rheumatology (CRP, ASO, RF)'),
        ('hgb', 'Hemoglobin (HGB)', 'Complete Blood Count (CBC)'),
        (null, 'Our own test', 'Ours'),
      ]) {
        a.db.execute('INSERT INTO lab_tests (name, code, group_name) VALUES (?, ?, ?);', [name, code, group]);
      }
      a.db.execute('ALTER TABLE lab_tests DROP COLUMN dept;'); // as a 1.21 database
      a.close();

      a = AppDatabase.open(path: path);
      final rows = {
        for (final r in a.db.select('SELECT name, active, dept, group_name FROM lab_tests;')) r['name'] as String: r
      };
      expect(rows['C-Reactive Protein']!['active'], 0);
      expect(rows['Serum Ferritin']!['dept'], 'Chemistry');
      expect(rows['Serum Ferritin']!['group_name'], 'Iron Studies & Vitamins');
      expect(rows['Hemoglobin (HGB)']!['dept'], 'Hematology');
      expect(rows['Hemoglobin (HGB)']!['active'], 1);
      expect(rows['Our own test']!['dept'], 'Chemistry');
      a.close();
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
