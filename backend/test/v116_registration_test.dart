import 'package:test/test.dart';

import 'helpers.dart';

/// 1.16.0: registration as a health-insurance, new or cath patient.
void main() {
  late TestServer s;
  late String desk, ins, doctor, nurse;

  setUp(() async {
    s = await TestServer.start();
    desk = await s.makeUser('desk', 'Reception');
    ins = await s.makeUser('daman', 'Insurance');
    doctor = await s.makeUser('dr', 'Doctor');
    nurse = await s.makeUser('nina', 'Nurse');
  });
  tearDown(() => s.close());

  Future<(int, dynamic)> call(String token, String method, String path, [Object? body]) async {
    final r = await s.call(method, path, token: token, body: body);
    final text = await r.readAsString();
    return (r.statusCode, text.isEmpty ? null : await s.json(r.change(body: text)));
  }

  String today() {
    final d = DateTime.now();
    return '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
  }

  Future<int> newCase(String name, {String healthNo = '473259'}) async {
    final (code, k) = await call(ins, 'POST', '/api/insurance/cases', {
      'date': today(),
      'healthNo': healthNo,
      'name': name,
      'insured': 'نفسه',
      'phone': '07701234567',
      'doctor': 'لميعة',
      'operation': 'قيصرية ثالثة',
      'status': 'تم الرفع',
      'total': 1000,
      'labFee': 200,
    });
    expect(code, 201, reason: '$k');
    return (k as Map)['number'] as int;
  }

  test('insurance: Reception finds cases not registered yet; registering links the case', () async {
    final a = await newCase('سجى علي', healthNo: '111');
    final b = await newCase('مريم حسن', healthNo: '222');
    var (code, list) = await call(desk, 'GET', '/api/insurance/unregistered?q=سجى');
    expect(code, 200);
    expect([for (final k in list as List) k['number']], [a]);
    expect((list.single as Map).keys, containsAll(['name', 'phone', 'healthNo', 'doctor', 'operation', 'dirShare']));
    (_, list) = await call(desk, 'GET', '/api/insurance/unregistered?q=222');
    expect([for (final k in list as List) k['number']], [b]);
    expect((await call(nurse, 'GET', '/api/insurance/unregistered')).$1, 403);

    final (rc, made) = await call(desk, 'POST', '/api/patients/register', {
      'patient': {'pid': 'P1', 'pName': 'سجى علي', 'healthNumber': '111', 'type': 'Insurance', 'insCaseNumber': a},
    });
    expect(rc, 201, reason: '$made');
    final patient = (made as Map)['patient'] as Map;
    expect((patient['insCase'] as Map)['number'], a);
    expect((patient['insCase'] as Map)['dirShare'], isNotNull); // Reception sees money
    expect(s.appDb.db.select('SELECT pid FROM ins_cases WHERE number = ?;', [a]).single['pid'], 'P1');
    // Gone from the unregistered list; can't be used twice.
    (_, list) = await call(desk, 'GET', '/api/insurance/unregistered');
    expect([for (final k in list as List) k['number']], [b]);
    final (c2, e2) = await call(desk, 'POST', '/api/patients', {'pid': 'P2', 'pName': 'X', 'type': 'Insurance', 'insCaseNumber': a});
    expect([c2, (e2 as Map)['code']], [409, 'ins_case_taken']);
    final (c3, e3) = await call(desk, 'POST', '/api/patients', {'pid': 'P3', 'pName': 'Y', 'insCaseNumber': 99999});
    expect([c3, (e3 as Map)['code']], [404, 'ins_case_not_found']);
    // Nothing half-saved.
    expect(s.appDb.db.select("SELECT 1 FROM patients WHERE pid IN ('P2', 'P3');"), isEmpty);
    // A nurse sees the case number but not its money.
    final (_, seen) = await call(nurse, 'GET', '/api/patients/P1');
    expect((seen as Map)['insCase'], {'number': a, 'healthNo': '111'});
  });

  test('cath: the extra details are saved, shown and edited by Doctor or Reception only', () async {
    final (code, p) = await call(desk, 'POST', '/api/patients', {
      'pid': 'C1',
      'pName': 'Hassan Kareem',
      'type': 'Catheterization',
      'cath': {
        'procedure': 'pci',
        'cardiologist': 'Dr Laith',
        'referrer': 'Ibn Al-Bitar Hospital',
        'weight': '82',
        'creatinine': '1.1',
        'contrastAllergy': true,
        'notes': 'Metformin stopped',
      },
    });
    expect(code, 201, reason: '$p');
    expect((p as Map)['cath'], {
      'procedure': 'pci',
      'cardiologist': 'Dr Laith',
      'referrer': 'Ibn Al-Bitar Hospital',
      'weight': '82',
      'creatinine': '1.1',
      'contrastAllergy': true,
      'notes': 'Metformin stopped',
    });
    // Board lists carry it too.
    final (_, all) = await call(doctor, 'GET', '/api/patients');
    final row = (all is Map ? all['patients'] ?? all['items'] : all) as List;
    expect(((row.firstWhere((x) => x['pid'] == 'C1') as Map)['cath'] as Map)['procedure'], 'pci');

    final edit = {...(p['cath'] as Map), 'creatinine': '1.4', 'procedure': 'something'};
    expect((await call(nurse, 'PUT', '/api/patients/C1', {'cath': edit})).$1, 403);
    final (ec, e) = await call(doctor, 'PUT', '/api/patients/C1', {'cath': edit});
    expect(ec, 200, reason: '$e');
    expect([((e as Map)['cath'] as Map)['creatinine'], (e['cath'] as Map)['procedure']], ['1.4', 'other']);
    // Sending the same details back changes nothing (and isn't locked).
    expect((await call(nurse, 'PUT', '/api/patients/C1', {'cath': e['cath']})).$1, 200);
  });

  test('a new (regular) patient has neither', () async {
    final (code, p) = await call(desk, 'POST', '/api/patients', {'pid': 'N1', 'pName': 'Ali', 'type': 'Regular'});
    expect(code, 201);
    expect((p as Map).containsKey('cath'), isFalse);
    expect(p.containsKey('insCase'), isFalse);
  });
}
