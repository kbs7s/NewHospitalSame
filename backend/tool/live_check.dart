// Full live check of a running server, through the network like the app.
//
//   dart run tool/live_check.dart http://127.0.0.1:8095 [patients=200] [adminPassword]
//
// ONLY for a demo/test server started on an EMPTY test database, e.g.
//   dart run bin/server.dart --port 8095 --db demo\hospital_demo.db --backup-hours 0
// It refuses to run against a database that already has patients.
//
// It sets the hospital up (staff for every role, rooms, doctors, prices,
// insurers, lab tests, imaging exams, blood bags, drugs, OR rooms), then
// walks about 200 patients (Regular, Insurance and Catheterization)
// through every department, each step done by the role that does it in
// the hospital. Every answer is checked; anything unexpected (above all
// any 500) is listed at the end and written to live_check_report.json.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

late String base;
final rnd = Random(2026);
final issues = <Map<String, Object?>>[];
final counts = <String, int>{};
var calls = 0;
final http = HttpClient();

const demoPw = 'Demo@2026';

class Res {
  final int code;
  final dynamic body;
  Res(this.code, this.body);
  Map get m => body is Map ? body as Map : const {};
  List get l => body is List ? body as List : (body is Map && body['items'] is List ? body['items'] as List : const []);
}

/// One request; [ok] = the answers that are fine. Anything else is an issue.
Future<Res> req(String? token, String method, String path,
    {Object? body, List<int> ok = const [200, 201], String? step, bool quiet = false}) async {
  calls++;
  final rq = await http.openUrl(method, Uri.parse('$base$path'));
  rq.headers.set('content-type', 'application/json; charset=utf-8');
  rq.headers.set('x-app-version', '1.24.1');
  if (token != null) rq.headers.set('authorization', 'Bearer $token');
  if (body != null) rq.add(utf8.encode(jsonEncode(body)));
  final rs = await rq.close();
  final bytes = await rs.fold<List<int>>([], (a, b) => a..addAll(b));
  dynamic j;
  final ct = rs.headers.contentType?.mimeType ?? '';
  if (ct.contains('json')) {
    try {
      j = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      j = utf8.decode(bytes, allowMalformed: true);
    }
  } else {
    j = bytes;
  }
  final key = '$method ${path.split('?').first.replaceAll(RegExp(r'/\d+(?=/|$)'), '/:id')}';
  counts[key] = (counts[key] ?? 0) + 1;
  if (!ok.contains(rs.statusCode) && !quiet) {
    issues.add({
      'step': step ?? key,
      'request': '$method $path',
      if (body != null) 'body': body,
      'status': rs.statusCode,
      'answer': j is List<int> ? '<${j.length} bytes>' : j,
    });
  }
  return Res(rs.statusCode, j);
}

T pick<T>(List<T> l) => l[rnd.nextInt(l.length)];
bool chance(double p) => rnd.nextDouble() < p;
String two(int n) => n.toString().padLeft(2, '0');
String day(DateTime d) => '${d.year}-${two(d.month)}-${two(d.day)}';

// ------------------------------------------------------------- the people

const maleFirst = [
  'علي',
  'محمد',
  'حسين',
  'حسن',
  'أحمد',
  'عباس',
  'مصطفى',
  'كرار',
  'حيدر',
  'مرتضى',
  'سجاد',
  'عمر',
  'يوسف',
  'زيد',
  'عبدالله',
  'جعفر',
  'قاسم',
  'منتظر',
  'باقر',
  'صادق',
  'رضا',
  'ليث',
  'سيف',
  'ياسر',
  'فاضل',
  'ماجد',
];
const femaleFirst = [
  'فاطمة',
  'زينب',
  'مريم',
  'نور',
  'سارة',
  'زهراء',
  'رقية',
  'هدى',
  'آيات',
  'دعاء',
  'شهد',
  'رسل',
  'بنين',
  'سجى',
  'ضحى',
  'حوراء',
  'إسراء',
  'غدير',
  'تبارك',
  'ملاك',
  'أمل',
  'سلمى',
  'لمياء',
  'نادية',
];
const fathers = [
  'جاسم',
  'كاظم',
  'عبدالحسين',
  'هادي',
  'صالح',
  'جبار',
  'ناصر',
  'كريم',
  'عادل',
  'خالد',
  'رحيم',
  'سعد',
  'طالب',
  'مهدي',
  'حميد',
  'عبدالأمير',
  'فلاح',
  'نعمة',
  'شاكر',
  'ستار',
  'عدنان',
  'رزاق',
];
const tribes = [
  'الربيعي',
  'الساعدي',
  'الجبوري',
  'التميمي',
  'الكعبي',
  'العبيدي',
  'الدليمي',
  'الخفاجي',
  'الموسوي',
  'الحسيني',
  'الزبيدي',
  'الشمري',
  'العزاوي',
  'البياتي',
  'الجنابي',
  'العامري',
  'الحلفي',
  'المالكي',
];
const places = [
  'بغداد - الكرادة',
  'بغداد - المنصور',
  'بغداد - الأعظمية',
  'بغداد - مدينة الصدر',
  'بغداد - الدورة',
  'بغداد - الشعلة',
  'بغداد - زيونة',
  'بغداد - الحرية',
  'بغداد - البياع',
  'بغداد - الكاظمية',
  'بابل - الحلة',
  'ديالى - بعقوبة',
  'واسط - الكوت',
  'كربلاء',
  'النجف',
];
const jobs = ['موظف', 'معلم', 'كاسب', 'طالب', 'ربة بيت', 'متقاعد', 'مهندس', 'سائق', 'عسكري', 'ممرض'];
const surgeries = [
  'استئصال المرارة بالناظور',
  'استئصال الزائدة الدودية',
  'فتق إربي',
  'عملية قيصرية',
  'استئصال اللوزتين',
  'تبديل مفصل الركبة',
  'تثبيت كسر عظم الفخذ',
  'استئصال الغدة الدرقية',
  'ناظور مفصل الركبة',
  'بواسير',
  'إزالة حصاة الحالب بالناظور',
  'استئصال الرحم',
  'عملية الساد (الماء الأبيض)',
  'ترقيع الحاجز الأنفي',
];
const alertsPool = ['diabetes', 'hypertension', 'penicillin_allergy', 'asthma', 'anticoagulant', 'pregnancy'];
const groups = ['O+', 'O+', 'A+', 'A+', 'B+', 'B+', 'AB+', 'O-', 'A-', 'B-'];

const surgeonNames = ['د. ليث سامي العبيدي', 'د. حيدر عبدالكريم', 'د. نادية الربيعي', 'د. مصطفى الخفاجي', 'د. سرى الجبوري'];
const anaesNames = ['د. عمار الدليمي', 'د. هبة التميمي', 'د. أحمد الكعبي'];
const cardioNames = ['د. علاء الموسوي', 'د. رنا الحسيني'];

class Staff {
  final Map<String, String> t = {};
  String operator [](String u) => t[u]!;
}

final staff = Staff();

final staffList = <(String, String)>[
  ('reception1', 'Reception'),
  ('reception2', 'Reception'),
  ('dr.laith', 'Doctor'),
  ('dr.nadia', 'Doctor'),
  ('dr.cardio', 'Doctor'),
  ('resident1', 'ResidentDoctor'),
  ('nurse1', 'Nurse'),
  ('nurse2', 'Nurse'),
  ('rooms1', 'RoomManager'),
  ('radiology1', 'Radiology'),
  ('cashier1', 'Billing'),
  ('cashier2', 'Billing'),
  ('lab1', 'Lab'),
  ('writer1', 'Writer'),
  ('accountant1', 'Accountant'),
  ('insurance1', 'Insurance'),
  ('theatre1', 'Theatre'),
  ('pharmacy1', 'Pharmacist'),
];

Future<String> login(String u, String p) async {
  final r = await req(null, 'POST', '/api/login', body: {'username': u, 'password': p}, step: 'login $u');
  return r.m['token'] as String;
}

/// Approves every waiting money change as Admin (1.17 approvals).
Future<int> approveAll(String reason) async {
  final r = await req(staff['admin'], 'GET', '/api/changes?status=pending', step: 'list changes');
  var n = 0;
  for (final c in r.l) {
    if (c is! Map || (c['status'] ?? 'pending') != 'pending') continue;
    final d = await req(staff['admin'], 'POST', '/api/changes/${c['id']}/decide',
        body: {'decision': 'approve', 'note': reason}, step: 'approve change ${c['kind']}');
    if (d.code < 300) n++;
  }
  return n;
}

Future<void> main(List<String> args) async {
  base = args.isNotEmpty ? args[0] : 'http://127.0.0.1:8095';
  final nPatients = args.length > 1 ? int.parse(args[1]) : 200;
  final started = DateTime.now();

  // ---------------------------------------------------------- 1. Admin
  var r = await req(null, 'POST', '/api/login', body: {'username': 'maintenance', 'password': demoPw}, quiet: true);
  String admin;
  if (r.code == 200) {
    admin = r.m['token'] as String;
  } else {
    admin = await login('maintenance', args.length > 2 ? args[2] : 'admin123');
    await req(admin, 'POST', '/api/users/me/password',
        body: {'currentPassword': args.length > 2 ? args[2] : 'admin123', 'newPassword': demoPw}, step: 'admin new password');
    admin = await login('maintenance', demoPw);
  }
  staff.t['admin'] = admin;
  final existing = await req(admin, 'GET', '/api/patients');
  if (existing.l.isNotEmpty) {
    stderr.writeln('This database already has patients. live_check only runs on an EMPTY demo database.');
    exit(2);
  }

  stdout.writeln('1/9 Hospital set-up');
  await req(admin, 'PUT', '/api/settings/branding', body: {
    'nameEn': 'Al-Shifaa Demo Hospital',
    'nameAr': 'مستشفى الشفاء التجريبي',
    'brandColor': 'teal',
    'currency': 'IQD',
  });
  await req(admin, 'PUT', '/api/money/settings', body: {'usdRate': 1310, 'discountLimitPct': 10, 'blockDischarge': true});

  for (final (u, role) in staffList) {
    await req(admin, 'POST', '/api/users', body: {'username': u, 'password': demoPw, 'role': role}, step: 'create $u');
  }
  for (final (u, _) in staffList) {
    staff.t[u] = await login(u, demoPw);
  }

  final surgeonIds = <int>[];
  for (final n in surgeonNames) {
    final d = await req(admin, 'POST', '/api/doctors', body: {'name': n, 'type': 'surgeon'});
    surgeonIds.add(d.m['id'] as int);
  }
  for (final n in [...anaesNames]) {
    await req(admin, 'POST', '/api/doctors', body: {'name': n, 'type': 'anesthesia'});
  }
  for (final n in cardioNames) {
    await req(admin, 'POST', '/api/doctors', body: {'name': n, 'type': 'surgeon'});
  }
  // The doctors' sign-ins, so "my patients" works.
  await req(admin, 'PUT', '/api/doctors/${surgeonIds[0]}', body: {'username': 'dr.laith'});
  await req(admin, 'PUT', '/api/doctors/${surgeonIds[2]}', body: {'username': 'dr.nadia'});

  final rooms = <(String, String, int)>[]; // number, floor, beds
  for (var f = 1; f <= 3; f++) {
    for (var i = 1; i <= 8; i++) {
      final no = '$f${two(i)}';
      final beds = i <= 2 ? 1 : (i <= 6 ? 2 : 4);
      final rate = beds == 1 ? 150000 : (beds == 2 ? 100000 : 60000);
      await req(admin, 'POST', '/api/rooms', body: {'roomNumber': no, 'floor': 'Floor $f', 'bedCount': beds, 'dailyRate': rate});
      rooms.add((no, 'Floor $f', beds));
    }
  }

  // Price list: the cashier asks, Admin approves (1.17).
  const services = [
    ('كشفية طبيب استشاري', 25000),
    ('أجور عملية صغرى', 350000),
    ('أجور عملية كبرى', 1200000),
    ('أجور عملية فوق الكبرى', 2500000),
    ('أجور تخدير', 250000),
    ('أجور صالة العمليات', 400000),
    ('قسطرة تشخيصية', 900000),
    ('قسطرة علاجية مع دعامة', 3500000),
    ('تحاليل مختبرية', 15000),
    ('أشعة سينية', 20000),
    ('سونار', 30000),
    ('مفراس', 120000),
    ('رنين مغناطيسي', 250000),
    ('وحدة دم', 75000),
    ('أجور تمريض يومية', 25000),
    ('أدوية ومستلزمات', 50000),
  ];
  for (final (n, p) in services) {
    await req(staff['cashier1'], 'POST', '/api/billing/services', body: {'name': n, 'price': p}, ok: [201, 202]);
  }
  await approveAll('price list for the demo');
  final svc = (await req(admin, 'GET', '/api/billing/services')).l.cast<Map>();
  if (svc.length < services.length) {
    issues.add({'step': 'price list', 'status': 0, 'answer': 'only ${svc.length} of ${services.length} services after approval'});
  }

  final insurerIds = <int>[];
  for (final n in ['شركة التأمين الوطنية', 'شركة الحمراء للتأمين', 'تأمين دار السلام']) {
    final i = await req(admin, 'POST', '/api/billing/insurers', body: {'name': n}, ok: [201, 202]);
    if (i.m['id'] is int) insurerIds.add(i.m['id'] as int);
  }

  await req(staff['lab1'], 'POST', '/api/lab/tests/catalog', body: {});
  final labTests = (await req(staff['lab1'], 'GET', '/api/lab/tests')).l.cast<Map>();

  const exams = [
    ('Chest X-ray', 'أشعة صدر', 'xray', 'Chest'),
    ('Abdominal ultrasound', 'سونار البطن', 'us', 'Abdomen'),
    ('CT brain', 'مفراس الدماغ', 'ct', 'Head'),
    ('CT abdomen', 'مفراس البطن', 'ct', 'Abdomen'),
    ('MRI knee', 'رنين الركبة', 'mri', 'Knee'),
    ('Pelvic ultrasound', 'سونار الحوض', 'us', 'Pelvis'),
    ('X-ray femur', 'أشعة عظم الفخذ', 'xray', 'Femur'),
    ('Echocardiography', 'إيكو القلب', 'us', 'Heart'),
  ];
  for (final (n, ar, mod, part) in exams) {
    await req(admin, 'POST', '/api/radiology/exams', body: {'name': n, 'nameAr': ar, 'modality': mod, 'bodyPart': part});
  }
  final examList = (await req(staff['radiology1'], 'GET', '/api/radiology/exams')).l.cast<Map>();

  final now = DateTime.now();
  var bagNo = 1000;
  for (var i = 0; i < 60; i++) {
    final comp = i < 34 ? 'RBC' : pick(['FFP', 'PLT', 'CRYO', 'WB']);
    await req(staff['lab1'], 'POST', '/api/blood/units', body: {
      'unitNo': 'NBTC-${bagNo++}',
      'component': comp,
      'group': pick(groups),
      'expiry': day(now.add(Duration(days: i < 3 ? 2 : 10 + rnd.nextInt(30)))),
      'collectedOn': day(now.subtract(Duration(days: rnd.nextInt(5) + 1))),
      'volume': comp == 'RBC' ? 350 : 250,
    });
  }
  await req(staff['lab1'], 'POST', '/api/blood/checks', body: {'fridge': 4, 'freezer': -30, 'results': []});

  const drugs = [
    ('Ceftriaxone', '1 g', 'vial', '1 x 2', 3500),
    ('Paracetamol', '500 mg', 'tab', '1 x 3', 250),
    ('Metronidazole', '500 mg', 'tab', '1 x 3', 400),
    ('Omeprazole', '20 mg', 'cap', '1 x 1', 500),
    ('Tramadol', '50 mg', 'cap', '1 x 2', 750),
    ('Enoxaparin', '40 mg', 'syringe', '1 x 1', 9000),
    ('Amoxiclav', '1 g', 'tab', '1 x 2', 1500),
    ('Diclofenac', '75 mg', 'amp', '1 x 2', 1000),
    ('Normal saline', '500 ml', 'bottle', '', 2000),
    ('Aspirin', '100 mg', 'tab', '1 x 1', 150),
    ('Clopidogrel', '75 mg', 'tab', '1 x 1', 800),
    ('Atorvastatin', '40 mg', 'tab', '1 x 1', 600),
    ('Insulin glargine', '100 IU/ml', 'pen', '20 IU', 18000),
    ('Ondansetron', '4 mg', 'amp', '1 x 3', 1250),
  ];
  for (final (n, s, f, d, p) in drugs) {
    await req(staff['pharmacy1'], 'POST', '/api/pharmacy/drugs',
        body: {'name': n, 'strength': s, 'form': f, 'dosage': d, 'unitPrice': p}, ok: [201, 202]);
  }
  await approveAll('drug prices');

  final orRooms = <int>[];
  for (final n in ['صالة 1', 'صالة 2', 'صالة القسطرة']) {
    final o = await req(admin, 'POST', '/api/or/rooms', body: {'name': n});
    if (o.m['id'] is int) orRooms.add(o.m['id'] as int);
  }
  await req(admin, 'POST', '/api/theatre/supplies/defaults', body: {});
  for (final n in [('مديرية صحة بغداد الرصافة', '07701112233'), ('مدير المستشفى', '07801234567')]) {
    await req(admin, 'POST', '/api/whatsapp/recipients', body: {'label': n.$1, 'phoneNumber': n.$2});
  }
  await req(staff['insurance1'], 'PUT', '/api/insurance/catalog',
      body: {'name': 'عملية قيصرية', 'labFee': 200, 'total': 1106}, ok: [200, 202]);
  await req(staff['insurance1'], 'PUT', '/api/insurance/catalog',
      body: {'name': 'استئصال المرارة بالناظور', 'labFee': 250, 'total': 1500}, ok: [200, 202]);
  await approveAll('insurance prices');

  // ---------------------------------------------------------- 2. Patients
  stdout.writeln('2/9 Registering $nPatients patients');
  final patients = <Map<String, Object?>>[];
  final basePid = 1763600000000;
  for (var i = 0; i < nPatients; i++) {
    final male = chance(0.5);
    final first = male ? pick(maleFirst) : pick(femaleFirst);
    final name = '$first ${pick(fathers)} ${pick(maleFirst)} ${pick(tribes)}';
    final type = i % 20 < 11 ? 'Regular' : (i % 20 < 17 ? 'Insurance' : 'Catheterization');
    final pid = '${basePid + i * 7919}';
    final surgery = type == 'Catheterization'
        ? (chance(0.6) ? 'قسطرة تشخيصية' : 'قسطرة علاجية مع دعامة')
        : (male ? pick(surgeries.where((s) => !s.contains('قيصرية') && !s.contains('الرحم')).toList()) : pick(surgeries));
    final doctor = type == 'Catheterization' ? pick(cardioNames) : pick(surgeonNames);
    final age = type == 'Catheterization' ? 45 + rnd.nextInt(35) : 5 + rnd.nextInt(75);
    final p = <String, Object?>{
      'pid': pid,
      'pName': name,
      'pSex': male ? 'M' : 'F',
      'pAge': '$age',
      'phone': '07${pick(['70', '71', '72', '80', '81', '50'])}${1000000 + rnd.nextInt(8999999)}',
      'momName': '${pick(femaleFirst)} ${pick(fathers)}',
      'location': pick(places),
      'pWork': pick(jobs),
      'doctorName': doctor,
      'drAnest': type == 'Catheterization' ? null : pick(anaesNames),
      'surgType': surgery,
      'type': type,
      'bloodGroup': pick(groups),
      'notes': chance(0.3) ? 'المريض صائم منذ منتصف الليل' : null,
      if (chance(0.3)) 'alerts': [pick(alertsPool)].join(','),
      'consentSurgeryText': 'أوافق على إجراء العملية الموضحة أعلاه بعد شرح المخاطر والبدائل.',
    };
    if (type == 'Insurance') {
      final c = await req(staff['insurance1'], 'POST', '/api/insurance/cases',
          body: {
            'date': day(now),
            'healthNo': '${400000 + rnd.nextInt(99999)}',
            'name': name,
            'insured': pick(['نفسه', 'زوجته', 'ابنه', 'ابنته']),
            'phone': p['phone'],
            'doctor': doctor,
            'operation': surgery,
            'status': 'تم الرفع',
            'total': pick([1106, 1500, 2200, 850]),
            'labFee': 200,
          },
          step: 'insurance case for patient $i');
      p['healthNumber'] = '${c.m['healthNo'] ?? ''}';
      p['insCaseNumber'] = c.m['number'];
    }
    if (type == 'Catheterization') {
      p['cath'] = {
        'procedure': surgery.contains('علاجية') ? 'pci' : 'diagnostic',
        'cardiologist': doctor,
        'referrer': pick(surgeonNames),
        'weight': '${60 + rnd.nextInt(40)}',
        'creatinine': (0.7 + rnd.nextDouble()).toStringAsFixed(1),
        'contrastAllergy': chance(0.1),
      };
    }
    final desk = i.isEven ? 'reception1' : 'reception2';
    final reg = await req(staff[desk], 'POST', '/api/patients/register', body: {'patient': p}, step: 'register patient $i ($type)');
    if (reg.code == 201) patients.add({...p, 'i': i});
  }
  stdout.writeln('   registered ${patients.length}');

  // ---------------------------------------------------------- 3. Wards
  stdout.writeln('3/9 Rooms, theatre, rounds and nursing');
  final beds = <String, int>{for (final r in rooms) r.$1: r.$3};
  final inpatients = <Map<String, Object?>>[];
  for (final p in patients) {
    if (!chance(0.8)) continue;
    final free = beds.entries.where((e) => e.value > 0).toList();
    if (free.isEmpty) break;
    final room = pick(free).key;
    final floor = rooms.firstWhere((r) => r.$1 == room).$2;
    final who = chance(0.5) ? 'nurse1' : 'rooms1';
    final a = await req(staff[who], 'POST', '/api/patients/${p['pid']}/assign-floor',
        body: {'roomNumber': room, 'floor': floor}, step: 'assign room ${p['pid']}');
    if (a.code == 200) {
      beds[room] = beds[room]! - 1;
      p['room'] = room;
      inpatients.add(p);
    }
  }

  // Theatre: open the record, items, start, end (most surgical patients).
  for (final p in patients.where((p) => p['type'] != 'Catheterization' && chance(0.7))) {
    final rec = await req(staff['theatre1'], 'POST', '/api/theatre/records',
        body: {'pid': p['pid'], 'waiting': false}, step: 'theatre record ${p['pid']}');
    final id = rec.m['id'];
    if (id == null) continue;
    for (final it in ['كفوف', 'شاش', 'خيط فايكريل 2/0', 'سرنجة 10 مل']) {
      await req(staff['theatre1'], 'POST', '/api/theatre/records/$id/items', body: {'name': it, 'count': 1 + rnd.nextInt(3)});
    }
    await req(staff['theatre1'], 'POST', '/api/theatre/records/$id/start', body: {}, ok: [200, 201, 409]);
    if (chance(0.85)) {
      await req(staff['theatre1'], 'POST', '/api/theatre/records/$id/end', body: {});
      p['operated'] = true;
    }
  }
  // Doctors finish the rest of the surgeries from the board.
  for (final p in patients.where((p) => p['operated'] != true && chance(0.5))) {
    final f = await req(staff['dr.laith'], 'POST', '/api/patients/${p['pid']}/finish-surgery', body: {}, ok: [200, 409]);
    if (f.code == 200) p['operated'] = true;
  }

  // OR bookings for tomorrow.
  final tomorrow = DateTime(now.year, now.month, now.day + 1, 8);
  var slot = 0;
  for (final p in patients.where((p) => p['operated'] != true).take(10)) {
    final start = tomorrow.add(Duration(minutes: 90 * slot));
    await req(admin, 'POST', '/api/or/bookings',
        body: {
          'roomId': orRooms[slot % orRooms.length],
          'pid': p['pid'],
          'surgeon': p['doctorName'],
          'anaesthetist': p['drAnest'],
          'surgeryType': p['surgType'],
          'startAt': start.toUtc().toIso8601String(),
          'endAt': start.add(const Duration(minutes: 80)).toUtc().toIso8601String(),
        },
        step: 'OR booking');
    slot++;
  }

  // Rounds, tasks, done by the nurses.
  final taskIds = <int>[];
  for (final p in inpatients) {
    await req(staff['resident1'], 'POST', '/api/rounds', body: {
      'pid': p['pid'],
      'note': pick(['حالة المريض مستقرة', 'العلامات الحيوية طبيعية', 'يسمح بالسوائل عن طريق الفم', 'متابعة الجرح - نظيف'])
    });
    final t1 = await req(staff['dr.laith'], 'POST', '/api/tasks', body: {
      'pid': p['pid'],
      'type': 'medication',
      'text': 'Ceftriaxone 1 g IV',
      'dueAt': now.add(const Duration(hours: 1)).toUtc().toIso8601String(),
      'repeatHours': 12,
    });
    final t2 = await req(staff['resident1'], 'POST', '/api/tasks', body: {
      'pid': p['pid'],
      'type': 'vitals',
      'text': 'BP, pulse, temperature',
      'dueAt': now.subtract(const Duration(minutes: 30)).toUtc().toIso8601String(),
      'repeatHours': 6,
    });
    for (final t in [t1, t2]) {
      if (t.m['id'] is int) taskIds.add(t.m['id'] as int);
    }
  }
  // 1.24.3: specialist doctors take rounds too.
  await req(staff['dr.laith'], 'POST', '/api/rounds', body: {'pid': patients.first['pid'], 'note': 'مستقر'}, step: 'doctor round');
  for (final id in taskIds.where((_) => chance(0.6))) {
    await req(staff[chance(0.5) ? 'nurse1' : 'nurse2'], 'POST', '/api/tasks/$id/done', body: {
      'outcome': pick(['given', 'given', 'refused', 'held']),
      'note': 'تم'
    }, ok: [
      200,
      400
    ]);
  }

  // ---------------------------------------------------------- 4. Lab
  stdout.writeln('4/9 Lab, imaging and blood bank');
  final labIds = labTests.map((t) => t['id'] as int).toList();
  for (final p in patients.where((_) => chance(0.45))) {
    final ids = {for (var k = 0; k < 1 + rnd.nextInt(4); k++) pick(labIds)}.toList();
    await req(staff[chance(0.5) ? 'resident1' : 'lab1'], 'POST', '/api/lab/orders',
        body: {'pid': p['pid'], 'testIds': ids, 'priority': chance(0.2) ? 'urgent' : 'routine', 'notes': 'قبل العملية'}, step: 'lab order');
  }
  // 1.24.3: specialist doctors order lab tests too.
  await req(staff['dr.laith'], 'POST', '/api/lab/orders', body: {
    'pid': patients.first['pid'],
    'testIds': [labIds.first]
  }, step: 'doctor orders lab');
  final orders = (await req(staff['lab1'], 'GET', '/api/lab/orders?limit=1000')).l.cast<Map>();
  var resulted = 0;
  for (final o in orders) {
    if (chance(0.1)) {
      await req(staff['lab1'], 'POST', '/api/lab/orders/${o['id']}/cancel', body: {'reason': 'عينة متخثرة'}, ok: [200, 400, 409]);
      continue;
    }
    if (!chance(0.85)) continue;
    final lo = o['refLow'], hi = o['refHigh'];
    String value;
    if (lo is num && hi is num) {
      final v = lo + (hi - lo) * (chance(0.25) ? 1.3 : rnd.nextDouble());
      value = v.toStringAsFixed(1);
    } else {
      value = pick(['Negative', 'Positive', 'Normal', 'Nil']);
    }
    final rr = await req(staff['lab1'], 'POST', '/api/lab/orders/${o['id']}/result',
        body: {'value': value, 'notes': ''}, ok: [200, 201, 400], step: 'lab result ${o['testName'] ?? o['name']}');
    if (rr.code < 300) resulted++;
  }
  stdout.writeln('   lab orders ${orders.length}, results $resulted');
  // Walk-in lab reports (the lab program).
  for (var k = 0; k < 12; k++) {
    await req(staff['lab1'], 'POST', '/api/lab/reports',
        body: {
          'sampleId': 'LAB-${day(now).replaceAll('-', '').substring(2)}-${1000 + k}',
          if (k < 6) 'pid': patients[k]['pid'],
          'patientName': k < 6 ? patients[k]['pName'] : '${pick(maleFirst)} ${pick(fathers)} ${pick(tribes)}',
          'age': '${20 + rnd.nextInt(50)}',
          'ageUnit': 'Years',
          'gender': pick(['Male', 'Female']),
          'doctor': pick(surgeonNames),
          'phone': '0770${1000000 + rnd.nextInt(8999999)}',
          'day': day(now),
          'panels': ['Hematology'],
          'results': {'1': (11 + rnd.nextDouble() * 4).toStringAsFixed(1)},
          'notes': 'Verified',
        },
        step: 'lab report $k');
  }

  // Imaging.
  final examIds = examList.map((e) => e['id'] as int).toList();
  for (final p in patients.where((_) => chance(0.3))) {
    await req(staff[pick(['dr.laith', 'dr.nadia', 'resident1'])], 'POST', '/api/radiology/orders',
        body: {
          'pid': p['pid'],
          'examIds': [pick(examIds)],
          'priority': chance(0.15) ? 'urgent' : 'routine',
          'notes': 'للتقييم'
        },
        step: 'imaging order');
  }
  final rad = (await req(staff['radiology1'], 'GET', '/api/radiology/orders?limit=1000')).l.cast<Map>();
  for (final o in rad) {
    if (chance(0.08)) {
      await req(staff['radiology1'], 'POST', '/api/radiology/orders/${o['id']}/cancel', body: {'reason': 'المريض رفض'});
      continue;
    }
    await req(staff['radiology1'], 'POST', '/api/radiology/orders/${o['id']}/done', body: {});
    if (chance(0.85)) {
      await req(staff['radiology1'], 'POST', '/api/radiology/orders/${o['id']}/report', body: {
        'findings': 'No acute abnormality seen. Normal size and echotexture.',
        'impression': chance(0.2) ? 'Mild abnormality, clinical correlation advised.' : 'Normal study.',
        'abnormal': chance(0.2),
      });
    }
  }
  stdout.writeln('   imaging orders ${rad.length}');

  // Blood bank: requests by doctors, crossmatch and issue by the lab.
  final units = (await req(staff['lab1'], 'GET', '/api/blood/units?limit=1000')).l.cast<Map>();
  final available = units.where((u) => u['component'] == 'RBC').toList();
  var issued = 0;
  for (final p in inpatients.where((_) => chance(0.12))) {
    await req(staff['dr.laith'], 'POST', '/api/blood/requests',
        body: {
          'pid': p['pid'],
          'component': 'RBC',
          'bags': 1 + rnd.nextInt(2),
          'urgency': chance(0.2) ? 'urgent' : 'routine',
          'note': 'Hb 7.8'
        },
        step: 'blood request');
    final match = available.where((u) => u['group'] == p['bloodGroup']).toList();
    if (match.isEmpty) continue;
    final u = match.first;
    available.remove(u);
    final x = await req(staff['lab1'], 'POST', '/api/blood/crossmatches',
        body: {
          'unitId': u['id'],
          'pid': p['pid'],
          'patientGroup': p['bloodGroup'],
          'method': 'gel',
          'result': 'compatible',
          'ward': p['room'],
        },
        step: 'crossmatch');
    if (x.m['id'] != null && chance(0.8)) {
      final iss = await req(staff['lab1'], 'POST', '/api/blood/crossmatches/${x.m['id']}/issue',
          body: {'receivedBy': 'الممرضة زينب', 'ward': p['room']}, step: 'issue blood');
      if (iss.code < 300) issued++;
    }
  }
  // An emergency (uncrossmatched O-) and a FFP issue and a discard.
  final oneg = units.where((u) => u['group'] == 'O-' && u['component'] == 'RBC').toList();
  if (oneg.isNotEmpty && inpatients.isNotEmpty) {
    await req(staff['lab1'], 'POST', '/api/blood/emergency',
        body: {
          'unitId': oneg.first['id'],
          'pid': inpatients.first['pid'],
          'patientGroup': inpatients.first['bloodGroup'],
          'receivedBy': 'د. حيدر',
          'doctor': surgeonNames[1],
          'ward': inpatients.first['room'],
        },
        step: 'emergency blood');
  }
  final ffp = units.where((u) => u['component'] == 'FFP').toList();
  if (ffp.length > 1 && inpatients.length > 3) {
    await req(staff['lab1'], 'POST', '/api/blood/units/${ffp[0]['id']}/issue',
        body: {
          'pid': inpatients[3]['pid'],
          'patientGroup': inpatients[3]['bloodGroup'],
          'receivedBy': 'ممرض',
          'ward': inpatients[3]['room']
        },
        step: 'issue FFP');
    await req(staff['lab1'], 'POST', '/api/blood/units/${ffp[1]['id']}/discard', body: {'reason': 'damaged', 'note': 'كيس مثقوب'});
  }
  stdout.writeln('   blood issued $issued');

  // ---------------------------------------------------------- 5. Pharmacy
  stdout.writeln('5/9 Pharmacy, charges, documents');
  final drugList = (await req(staff['pharmacy1'], 'GET', '/api/pharmacy/drugs')).l.cast<Map>();
  final rxIds = <int>[];
  for (final p in patients.where((_) => chance(0.35))) {
    final inpatient = p['room'] != null;
    final lines = [
      for (var k = 0; k < 1 + rnd.nextInt(4); k++)
        () {
          final d = pick(drugList);
          return {
            'name': d['name'],
            'strength': d['strength'],
            'count': 1 + rnd.nextInt(10),
            'dosage': d['dosage'],
            'unitPrice': d['unitPrice']
          };
        }(),
    ];
    final x = await req(staff['pharmacy1'], 'POST', '/api/pharmacy/rx',
        body: {
          'patient': p['pName'],
          'pid': p['pid'],
          'status': inpatient && chance(0.6) ? 'account' : (chance(0.85) ? 'cash' : 'rx'),
          'discount': 0,
          'doctor': p['doctorName'],
          'lines': lines,
        },
        step: 'prescription');
    if (x.m['id'] is int) rxIds.add(x.m['id'] as int);
  }
  for (var k = 0; k < 10; k++) {
    await req(staff['pharmacy1'], 'POST', '/api/pharmacy/rx',
        body: {
          'patient': '${pick(maleFirst)} ${pick(fathers)}',
          'status': 'cash',
          'discount': 0,
          'doctor': 'عيادة خارجية',
          'lines': [
            {'name': 'Paracetamol', 'strength': '500 mg', 'count': 20, 'dosage': '1 x 3', 'unitPrice': 250}
          ],
        },
        step: 'walk-in prescription');
  }
  if (rxIds.isNotEmpty) {
    await req(staff['pharmacy1'], 'POST', '/api/pharmacy/rx/${rxIds.first}/cancel', body: {'reason': 'خطأ في الاسم'}, ok: [200, 202]);
    await approveAll('pharmacy cancel');
  }

  // Department charges (lab/imaging extras) settled by the cashier.
  for (final p in inpatients.where((_) => chance(0.15))) {
    await req(staff[pick(['lab1', 'radiology1', 'nurse1'])], 'POST', '/api/charges',
        body: {
          'pid': p['pid'],
          'items': [
            {
              'description': pick(['قنينة مغذي إضافية', 'فحص مستعجل خارج الدوام', 'جبيرة', 'ضماد خاص']),
              'amount': pick([5000, 10000, 15000, 25000])
            }
          ],
          'note': 'إضافة على الحساب',
        },
        ok: [201, 403],
        step: 'charge request');
  }

  // Doctors' documents.
  final docIds = <int>[];
  for (final p in patients.where((_) => chance(0.35))) {
    final type = pick(['discharge_summary', 'medical_report', 'sick_leave', 'referral']);
    final content = switch (type) {
      'discharge_summary' => {
          'admissionDate': day(now.subtract(const Duration(days: 3))),
          'dischargeDate': day(now),
          'admissionDiagnosis': p['surgType'],
          'finalDiagnosis': 'حالة مستقرة بعد ${p['surgType']}',
          'procedures': p['surgType'],
          'hospitalCourse': 'تمت العملية بدون مضاعفات.',
          'conditionAtDischarge': 'جيدة',
          'dischargeMedications': 'Paracetamol 500 mg 1x3',
          'followUpInstructions': 'مراجعة العيادة بعد أسبوع',
          'followUpDate': day(now.add(const Duration(days: 7))),
          'signatoryName': p['doctorName'],
          'signatoryTitle': 'اختصاص جراحة عامة',
        },
      'medical_report' => {
          'addressedTo': 'إلى من يهمه الأمر',
          'diagnosis': p['surgType'],
          'reportText': 'أجريت للمريض العملية المذكورة وحالته مستقرة.',
          'recommendations': 'راحة لمدة أسبوعين',
          'signatoryName': p['doctorName'],
          'signatoryTitle': 'اختصاص',
        },
      'sick_leave' => {
          'addressedTo': 'دائرة المريض',
          'fromDate': day(now),
          'toDate': day(now.add(const Duration(days: 14))),
          'diagnosis': p['surgType'],
          'showDiagnosis': chance(0.5),
          'signatoryName': p['doctorName'],
          'signatoryTitle': 'اختصاص',
        },
      _ => {
          'referredTo': 'مستشفى ابن البيطار',
          'urgency': 'routine',
          'reason': 'تقييم قلبي قبل العملية',
          'clinicalSummary': 'مريض ارتفاع ضغط',
          'currentMedications': 'Amlodipine 5 mg',
          'signatoryName': p['doctorName'],
          'signatoryTitle': 'اختصاص',
        },
    };
    final d = await req(staff['dr.laith'], 'POST', '/api/documents',
        body: {'pid': p['pid'], 'type': type, 'language': chance(0.7) ? 'ar' : 'en', 'content': content}, step: 'document $type');
    if (d.m['id'] is int) {
      docIds.add(d.m['id'] as int);
      if (chance(0.8)) await req(staff['dr.laith'], 'POST', '/api/documents/${d.m['id']}/issue', body: {}, step: 'issue $type');
    }
  }

  // ---------------------------------------------------------- 6. Money
  stdout.writeln('6/9 Invoices, deposits, payments, discharge');
  var invoices = 0;
  final paidInvoices = <int>[];
  for (final p in patients.where((p) => p['room'] == null && chance(0.7))) {
    // Day cases / outpatients: a normal invoice.
    final items = [
      {'description': 'كشفية طبيب استشاري', 'qty': 1, 'unitPrice': 25000},
      if (chance(0.5)) {'description': 'تحاليل مختبرية', 'qty': 1 + rnd.nextInt(3), 'unitPrice': 15000},
      if (p['type'] == 'Catheterization')
        {'description': p['surgType'], 'qty': 1, 'unitPrice': p['surgType'] == 'قسطرة تشخيصية' ? 900000 : 3500000},
    ];
    final inv = await req(staff[chance(0.5) ? 'cashier1' : 'cashier2'], 'POST', '/api/billing/invoices',
        body: {'pid': p['pid'], 'items': items, 'notes': ''}, step: 'invoice');
    if (inv.m['id'] is! int) continue;
    invoices++;
    final total = inv.m['total'] as int;
    if (chance(0.75)) {
      final amount = chance(0.7) ? total : total ~/ 2;
      final pay = await req(staff['cashier1'], 'POST', '/api/billing/invoices/${inv.m['id']}/payments',
          body: {'amount': amount, 'method': chance(0.8) ? 'cash' : 'card'}, step: 'payment');
      if (pay.code == 201) paidInvoices.add(inv.m['id'] as int);
    }
  }
  // USD payment and reversal; a discount over the limit waits for Admin; a cancel.
  if (paidInvoices.length > 3) {
    final inv = (await req(admin, 'GET', '/api/billing/invoices/${paidInvoices[0]}')).m;
    final payId = (inv['payments'] as List?)?.firstOrNull?['id'];
    if (payId != null) {
      // 1.24.3: a cashier's reversal waits for Admin (approved below with the rest); a nurse is refused.
      await req(staff['nurse1'], 'POST', '/api/billing/payments/$payId/reverse', body: {'reason': 'x'}, ok: [403]);
      await req(staff['cashier2'], 'POST', '/api/billing/payments/$payId/reverse',
          body: {'reason': 'دفعة على المريض الخطأ'}, ok: [202], step: 'cashier asks to reverse a payment');
    }
  }
  final outside = await req(staff['cashier2'], 'POST', '/api/billing/invoices',
      body: {
        'outside': {'name': 'مراجع خارجي - حسن كريم', 'phone': '07709998877'},
        'items': [
          {'description': 'سونار', 'qty': 1, 'unitPrice': 30000}
        ],
      },
      step: 'outside-patient invoice');
  if (outside.m['id'] is int) {
    await req(staff['cashier2'], 'POST', '/api/billing/invoices/${outside.m['id']}/payments',
        body: {'amount': 20, 'currency': 'USD', 'method': 'cash'}, ok: [201], step: 'USD payment');
  }
  final toCancel = await req(staff['cashier1'], 'POST', '/api/billing/invoices', body: {
    'pid': patients.last['pid'],
    'items': [
      {'description': 'أشعة سينية', 'qty': 1, 'unitPrice': 20000}
    ]
  });
  if (toCancel.m['id'] is int) {
    await req(staff['cashier1'], 'POST', '/api/billing/invoices/${toCancel.m['id']}/cancel',
        body: {'reason': 'أدخلت مرتين'}, ok: [200, 202]);
    final disc = await req(staff['cashier1'], 'POST', '/api/billing/invoices',
        body: {
          'pid': patients[patients.length - 2]['pid'],
          'items': [
            {'description': 'مفراس', 'qty': 1, 'unitPrice': 120000}
          ],
          'discount': 60000,
          'discountReason': 'حالة إنسانية'
        },
        ok: [201, 202],
        step: 'invoice with a big discount');
    if (disc.code == 201 && disc.m['id'] is int) {
      await req(admin, 'POST', '/api/billing/invoices/${disc.m['id']}/discount',
          body: {'decision': 'approve', 'note': 'موافق'}, ok: [200, 400]);
    }
  }
  await approveAll('cashier changes');

  // Inpatients: deposits at admission, then discharge with the stay invoice.
  var discharged = 0, blocked = 0;
  for (final p in inpatients) {
    final pid = p['pid'];
    if (chance(0.6)) {
      await req(staff['reception1'], 'POST', '/api/money/patients/$pid/deposits',
          body: {
            'amount': pick([250000, 500000, 1000000]),
            'method': 'cash',
            'note': 'تأمينات دخول'
          },
          step: 'deposit');
      p['deposit'] = true;
    }
    if (!chance(0.55)) continue;
    // Discharge path: cashier finalizes, applies the deposit, takes the rest.
    var acc = (await req(staff['cashier1'], 'GET', '/api/money/patients/$pid/account', step: 'patient account')).m;
    final fin = await req(staff['cashier1'], 'POST', '/api/money/patients/$pid/finalize', body: {}, ok: [200, 400]);
    if (fin.code == 200) acc = fin.m;
    final invs = (acc['invoices'] as List? ?? const []).cast<Map>();
    int due(Map i) => (i['total'] as int? ?? 0) - (i['paid'] as int? ?? 0);
    final open = invs.where((i) => due(i) > 0 && i['status'] != 'cancelled').toList();
    final settle = chance(0.85);
    for (final inv in open) {
      final dep = acc['depositBalance'] ?? 0;
      if (dep is int && dep > 0) {
        await req(staff['cashier1'], 'POST', '/api/money/patients/$pid/apply-deposit',
            body: {'invoiceId': inv['id'], 'amount': min(dep, due(inv))}, ok: [200, 201], step: 'apply deposit');
        acc = (await req(staff['cashier1'], 'GET', '/api/money/patients/$pid/account')).m;
      }
      if (!settle) continue;
      final fresh = (await req(staff['cashier1'], 'GET', '/api/billing/invoices/${inv['id']}')).m;
      final bal = due(fresh);
      if (bal > 0) {
        await req(staff['cashier1'], 'POST', '/api/billing/invoices/${inv['id']}/payments',
            body: {'amount': bal, 'method': 'cash'}, step: 'pay balance');
      }
    }
    final clear = await req(staff['nurse1'], 'GET', '/api/money/patients/$pid/clearance', ok: [200, 403], step: 'clearance');
    final d = await req(staff[chance(0.5) ? 'nurse1' : 'nurse2'], 'POST', '/api/patients/$pid/discharge',
        body: {}, ok: [200, 409], step: 'discharge');
    if (d.code == 409) {
      blocked++;
      await req(staff['cashier2'], 'POST', '/api/money/patients/$pid/discharge-approval',
          body: {'reason': 'يسدد المبلغ عند المراجعة'}, step: 'discharge approval');
      final d2 = await req(staff['nurse2'], 'POST', '/api/patients/$pid/discharge', body: {}, step: 'discharge after approval');
      if (d2.code == 200) discharged++;
    } else if (d.code == 200) {
      discharged++;
    }
    p['discharged'] = true;
    clear.code; // read
    // Leftover deposit: refund it.
    final after = (await req(staff['cashier1'], 'GET', '/api/money/patients/$pid/account')).m;
    final net = after['net'] as int? ?? 0;
    final left = net < 0 ? min(-net, after['depositBalance'] as int? ?? 0) : 0;
    // The whole deposit while owing must be refused (1.24.2).
    if ((after['depositBalance'] as int? ?? 0) > left && (after['owed'] as int? ?? 0) > 0) {
      await req(staff['cashier1'], 'POST', '/api/money/patients/$pid/refunds',
          body: {'amount': after['depositBalance'], 'method': 'cash', 'reason': 'x'}, ok: [400], step: 'refund while owing');
    }
    if (left > 0) {
      await req(staff['cashier1'], 'POST', '/api/money/patients/$pid/refunds',
          body: {'amount': left, 'method': 'cash', 'reason': 'إرجاع المتبقي من التأمينات'}, ok: [201, 202], step: 'refund');
    }
  }
  // Two patients who cannot pay yet: the ward's discharge is refused
  // until the cashier approves it with a reason (blockDischarge is on).
  for (final p in inpatients.where((p) => p['discharged'] != true && p['deposit'] != true).take(2)) {
    final pid = p['pid'];
    await req(staff['cashier1'], 'POST', '/api/money/patients/$pid/finalize', body: {}, ok: [200, 400]);
    final d = await req(staff['nurse1'], 'POST', '/api/patients/$pid/discharge',
        body: {}, ok: [409], step: 'discharge while owing must be refused');
    if (d.code == 409) {
      blocked++;
      await req(staff['cashier2'], 'POST', '/api/money/patients/$pid/discharge-approval',
          body: {'reason': 'يسدد المبلغ عند المراجعة'}, step: 'discharge approval');
      final d2 = await req(staff['nurse2'], 'POST', '/api/patients/$pid/discharge', body: {}, step: 'discharge after approval');
      if (d2.code == 200) {
        discharged++;
        p['discharged'] = true;
      }
    }
  }
  await approveAll('refunds');
  stdout.writeln('   invoices $invoices, discharged $discharged (blocked then approved $blocked)');

  // Cashier shifts.
  for (final c in ['cashier1', 'cashier2', 'reception1', 'reception2']) {
    final cur = (await req(staff[c], 'GET', '/api/money/shifts/current', step: 'current shift $c')).m;
    final sh = cur['shift'];
    if (sh is! Map) continue;
    // One cashier is 5,000 short, to show the difference on the shift report.
    final expected = (sh['expectedIqd'] as int? ?? 0) - (c == 'cashier2' ? 5000 : 0);
    await req(staff[c], 'POST', '/api/money/shifts/close',
        body: {
          'countedIqd': expected < 0 ? 0 : expected,
          'countedUsd': (sh['expectedUsdCents'] as int? ?? 0) / 100,
          'note': 'تسليم الوجبة'
        },
        step: 'close shift $c');
  }

  // ---------------------------------------------------------- 7. Office
  stdout.writeln('7/9 Letters, accounts, insurance, appointments');
  for (var k = 0; k < 25; k++) {
    final out = k.isEven;
    final l = await req(staff['writer1'], 'POST', '/api/letters',
        body: {
          'direction': out ? 'outgoing' : 'incoming',
          'language': 'ar',
          'correspondent': pick(
              ['دائرة صحة بغداد الرصافة', 'وزارة الصحة - دائرة الأمور الفنية', 'مستشفى الكندي', 'نقابة الأطباء', 'مديرية الدفاع المدني']),
          'subject': pick(['طلب تزويد بمستلزمات طبية', 'تقرير طبي', 'إجازة مرضية', 'دورة تدريبية للكوادر', 'إحصائية شهرية']),
          'body': 'نرجو تفضلكم بالاطلاع واتخاذ ما يلزم مع التقدير.',
          if (!out) 'theirReference': 'ص.ب/${1000 + k}',
          'letterDate': day(now.subtract(Duration(days: rnd.nextInt(20)))),
          if (out && k % 4 == 0) 'patientName': patients[k]['pName'],
        },
        step: 'letter $k');
    if (out && l.m['id'] is int && chance(0.8)) {
      await req(staff['writer1'], 'POST', '/api/letters/${l.m['id']}/issue', body: {}, step: 'issue letter');
    }
  }
  for (final p in patients.where((p) => p['discharged'] == true).take(30)) {
    final cath = p['type'] == 'Catheterization';
    final kind = cath ? 'cath' : 'ops';
    final pre = (await req(staff['accountant1'], 'GET', '/api/accounts/prefill/${p['pid']}', ok: [200, 404])).m;
    await req(staff['accountant1'], 'POST', '/api/accounts/sheets/$kind',
        body: cath
            ? {
                'date': day(now),
                'patient': p['pName'],
                'diag': 'IHD',
                'doc': p['doctorName'],
                'pid': p['pid'],
                'amounts': [300000, 100000, 50000, 25000, 15000, 15000, 400000, 200000, 0],
              }
            : {
                ...pre.cast<String, Object?>(),
                'date': day(now),
                'patient': p['pName'],
                'job': p['pWork'],
                'opName': p['surgType'],
                'surgeon': p['doctorName'],
                'anesth': p['drAnest'] ?? '',
                'din': day(now.subtract(const Duration(days: 2))),
                'dout': day(now),
                'days': 2,
                'pid': p['pid'],
                'amounts': {
                  'AA': 500000,
                  'B': 100000,
                  'C': 200000,
                  'D': 50000,
                  'E': 25000,
                  'H': 75000,
                  'J': 30000,
                  'K': 150000,
                  'L': 40000
                },
                'perc': 10,
              },
        step: 'accounts sheet $kind');
  }
  await req(staff['accountant1'], 'POST', '/api/accounts/sheets/endo',
      body: {'patient': 'مراجع ناظور', 'doc': surgeonNames[3], 'date': day(now)}, step: 'endo sheet');
  final cases = (await req(staff['insurance1'], 'GET', '/api/insurance/cases?limit=500')).l.cast<Map>();
  for (final c in cases.take(cases.length ~/ 2)) {
    await req(staff['insurance1'], 'POST', '/api/insurance/cases/${c['number']}/status', body: {'status': 'تم الموافقة'});
  }
  if (cases.length > 3) {
    await req(staff['insurance1'], 'POST', '/api/insurance/cases/${cases.last['number']}/status', body: {'status': 'ملغاة'});
    await req(staff['insurance1'], 'POST', '/api/insurance/cases/${cases[1]['number']}/printed', body: {});
  }

  final docs = (await req(staff['reception1'], 'GET', '/api/doctors')).l.cast<Map>();
  final docIdsForAppt = docs.where((d) => d['type'] == 'surgeon').map((d) => d['id']).toList();
  final apptDay = DateTime(now.year, now.month, now.day + 1, 9);
  final appts = <int>[];
  for (var k = 0; k < 30; k++) {
    final a = await req(staff[k.isEven ? 'reception1' : 'reception2'], 'POST', '/api/appointments',
        body: {
          'doctorId': docIdsForAppt[k % docIdsForAppt.length],
          'patientName': '${pick([...maleFirst, ...femaleFirst])} ${pick(fathers)} ${pick(tribes)}',
          'phone': '0780${1000000 + rnd.nextInt(8999999)}',
          'startAt': apptDay.add(Duration(minutes: 15 * (k ~/ docIdsForAppt.length))).toUtc().toIso8601String(),
          'durationMin': 15,
        },
        step: 'appointment');
    if (a.m['id'] is int) appts.add(a.m['id'] as int);
  }
  for (final id in appts.take(5)) {
    await req(staff['reception1'], 'POST', '/api/appointments/$id/status', body: {'status': 'checked_in'});
  }
  if (appts.length > 6) {
    await req(staff['reception1'], 'POST', '/api/appointments/${appts[6]}/status', body: {'status': 'no_show'}, ok: [200, 400]);
  }

  // ---------------------------------------------------------- 8. Reading
  stdout.writeln('8/9 Every screen for every role');
  final reads = [
    '/api/me',
    '/api/patients',
    '/api/patients/sync',
    '/api/patients/search?q=علي',
    '/api/patients/lookup?q=محمد',
    '/api/patients/${patients.first['pid']}',
    '/api/patients/${patients.first['pid']}/movements',
    '/api/dashboard/summary',
    '/api/reports/summary',
    '/api/reports/missed-doses',
    '/api/tasks',
    '/api/rooms',
    '/api/doctors',
    '/api/suggestions?field=surgType',
    '/api/notifications',
    '/api/billing/invoices',
    '/api/billing/services',
    '/api/billing/report',
    '/api/billing/statement?pid=${patients.first['pid']}',
    '/api/billing/approvals',
    '/api/billing/audit',
    '/api/billing/insurers',
    '/api/lab/tests',
    '/api/lab/orders',
    '/api/lab/reports',
    '/api/radiology/exams',
    '/api/radiology/orders',
    '/api/blood/dashboard',
    '/api/blood/units',
    '/api/blood/requests',
    '/api/blood/crossmatches',
    '/api/blood/patients/${patients.first['pid']}',
    '/api/pharmacy/drugs',
    '/api/pharmacy/rx',
    '/api/pharmacy/patients',
    '/api/insurance/cases',
    '/api/insurance/home',
    '/api/insurance/report',
    '/api/insurance/patient/${patients[11]['pid']}',
    '/api/money/patients/${patients.first['pid']}/account',
    '/api/money/shifts',
    '/api/money/reports/daily-cash',
    '/api/money/reports/income',
    '/api/money/reports/aging',
    '/api/money/reports/insurers',
    '/api/money/reports/adjustments',
    '/api/money/dashboard',
    '/api/charges',
    '/api/rounds?pid=${patients.first['pid']}',
    '/api/documents',
    '/api/letters',
    '/api/letters/stats',
    '/api/accounts/home',
    '/api/accounts/sheets/ops',
    '/api/accounts/invoices',
    '/api/appointments',
    '/api/or/rooms',
    '/api/or/bookings',
    '/api/theatre/records',
    '/api/theatre/patients',
    '/api/audit',
    '/api/audit/edits',
    '/api/changes',
    '/api/users',
    '/api/home-stats',
    '/api/access',
    '/api/display/board',
    '/api/print/jobs',
    '/api/print/station',
    '/api/whatsapp/log',
    '/api/errors',
    '/api/backup/status',
    '/api/dept/lab',
    '/api/dept/imaging',
    '/api/dept/blood',
    '/api/dept/billing',
    '/api/dept/letters',
    '/api/dept/accounts',
  ];
  final matrix = <String, Map<String, int>>{};
  for (final u in ['admin', ...staffList.map((e) => e.$1).where((u) => !u.endsWith('2') && u != 'dr.nadia' && u != 'dr.cardio')]) {
    for (final path in reads) {
      final x = await req(staff[u], 'GET', path, ok: [200, 403, 404], step: '$u reads $path');
      (matrix[path] ??= {})[u] = x.code;
    }
  }

  // ---------------------------------------------------------- 9. Checks
  stdout.writeln('9/9 Consistency checks');
  final all = (await req(admin, 'GET', '/api/patients')).l.cast<Map>();
  final occupied = all.where((p) => p['discharged'] != true && (p['roomNumber'] ?? '') != '').length;
  final dash = (await req(admin, 'GET', '/api/dashboard/summary')).m;
  final errs = await req(admin, 'GET', '/api/errors');

  final report = {
    'server': base,
    'ranAt': started.toIso8601String(),
    'seconds': DateTime.now().difference(started).inSeconds,
    'requests': calls,
    'patients': patients.length,
    'inpatients': inpatients.length,
    'occupiedNow': occupied,
    'discharged': discharged,
    'dischargeBlockedThenApproved': blocked,
    'labOrders': orders.length,
    'imagingOrders': rad.length,
    'bloodIssued': issued,
    'invoices': invoices,
    'dashboard': dash,
    'serverErrorLog': errs.body,
    'issues': issues,
    'routes': counts,
    'roleMatrix': matrix,
  };
  File('live_check_report.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
  stdout.writeln('\n$calls requests in ${report['seconds']} s. Issues: ${issues.length}');
  final by = <String, int>{};
  for (final i in issues) {
    final k = '${i['status']} ${i['step']}'.replaceAll(RegExp(r'\d{6,}'), '<pid>').replaceAll(RegExp(r'patient \d+'), 'patient N');
    by[k] = (by[k] ?? 0) + 1;
  }
  for (final e in by.entries) {
    stdout.writeln('  ${e.value} x ${e.key}');
  }
  http.close();
}
