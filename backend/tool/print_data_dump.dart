// Saves real records from a running DEMO server for the app's live print
// test (app/test/live_prints_test.dart), after tool/live_check.dart has
// filled it:
//
//   dart run tool/print_data_dump.dart http://127.0.0.1:8095 Demo@2026 print_data.json
//
// Read-only: it signs in as admin and only GETs.
import 'dart:convert';
import 'dart:io';

final http = HttpClient();
late String base, token;

Future<dynamic> get(String path) async {
  final rq = await http.getUrl(Uri.parse('$base$path'));
  rq.headers.set('authorization', 'Bearer $token');
  final rs = await rq.close();
  final body = await rs.transform(utf8.decoder).join();
  if (rs.statusCode != 200) {
    stderr.writeln('GET $path -> ${rs.statusCode} $body');
    return null;
  }
  return jsonDecode(body);
}

List list(dynamic j) => j is List ? j : (j is Map && j['items'] is List ? j['items'] as List : const []);

Future<void> main(List<String> args) async {
  base = args[0];
  final rq = await http.postUrl(Uri.parse('$base/api/login'));
  rq.headers.contentType = ContentType.json;
  rq.add(utf8.encode(jsonEncode({'username': 'admin', 'password': args[1]})));
  token = jsonDecode(await (await rq.close()).transform(utf8.decoder).join())['token'] as String;

  final patients = list(await get('/api/patients')).cast<Map>();
  Map? firstOf(String type) => patients.where((p) => p['type'] == type).firstOrNull;
  final regular = firstOf('Regular')!, insured = firstOf('Insurance')!, cath = firstOf('Catheterization')!;

  // Invoices: one with payments, the biggest (long), an outside patient.
  final invoices = list(await get('/api/billing/invoices?limit=500')).cast<Map>();
  Future<Map> inv(int id) async => (await get('/api/billing/invoices/$id')) as Map;
  bool real(Map i) => i['pid'] != null && !'${i['pid']}'.startsWith('OUT-');
  final paid = invoices.firstWhere((i) => (i['paid'] ?? 0) > 0 && real(i));
  final outside = invoices.where((i) => !real(i)).firstOrNull;
  invoices.sort((a, b) => ((b['total'] ?? 0) as int).compareTo((a['total'] ?? 0) as int));

  final shifts = list(await get('/api/money/shifts')).cast<Map>();
  final insurers = list(await get('/api/billing/insurers')).cast<Map>();
  final discharged = patients.where((p) => p['discharged'] == true).toList();
  final withDeposit = <Map>[];
  for (final p in patients.where((p) => p['roomNumber'] != null).take(60)) {
    final a = await get('/api/money/patients/${p['pid']}/account') as Map;
    if ((a['deposits'] as List).isNotEmpty) withDeposit.add(a);
    if (withDeposit.length >= 2) break;
  }

  final labOrders = list(await get('/api/lab/orders?status=all&limit=1000')).cast<Map>();
  final done = <Object?, int>{};
  for (final o in labOrders.where((o) => o['status'] == 'resulted')) {
    done[o['pid']] = (done[o['pid']] ?? 0) + 1;
  }
  final labPid = (done.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
  final radOrders = list(await get('/api/radiology/orders?status=all&limit=500')).cast<Map>();
  final radDone = radOrders.firstWhere((o) => (o['findings'] ?? o['report']?['findings']) != null, orElse: () => radOrders.first);

  final units = list(await get('/api/blood/units?limit=500')).cast<Map>();
  final rx = list(await get('/api/pharmacy/rx?limit=200')).cast<Map>();
  final theatre = list(await get('/api/theatre/records?limit=200')).cast<Map>();
  final cases = await get('/api/insurance/cases?limit=500');
  final documents = list(await get('/api/documents?limit=500')).cast<Map>();
  final letters = list(await get('/api/letters?limit=200')).cast<Map>();
  final sheets = {for (final k in ['ops', 'cath', 'endo']) k: list(await get('/api/accounts/sheets/$k')).cast<Map>()};

  final out = {
    'hospital': await get('/api/settings/branding'),
    'patients': {'regular': regular, 'insurance': insured, 'cath': cath},
    'patientList': patients.take(40).toList(),
    'missedDoses': await get('/api/reports/missed-doses'),
    'invoicePaid': await inv(paid['id'] as int),
    'invoiceLong': await inv(invoices.first['id'] as int),
    if (outside != null) 'invoiceOutside': await inv(outside['id'] as int),
    'statement': await get('/api/billing/statement?pid=${paid['pid']}'),
    'clearance': discharged.isEmpty ? null : await get('/api/money/patients/${discharged.first['pid']}/clearance'),
    'accounts': withDeposit,
    'shift': shifts.isEmpty ? null : await get('/api/money/shifts/${shifts.first['id']}'),
    'insurerStatement': insurers.isEmpty ? null : await get('/api/money/reports/insurers/${insurers.first['id']}'),
    'labOrders': labOrders.where((o) => o['pid'] == labPid).toList(),
    'labSettings': await get('/api/lab/settings'),
    'labReports': list(await get('/api/lab/reports')),
    'radOrder': await get('/api/radiology/orders/${radDone['id']}'),
    'bloodUnits': units,
    'bloodSettings': await get('/api/blood/settings'),
    'bloodDashboard': await get('/api/blood/dashboard'),
    'rx': rx.isEmpty ? null : await get('/api/pharmacy/rx/${rx.first['id']}'),
    'pharmacySettings': await get('/api/pharmacy/settings'),
    'theatreRecord': theatre.isEmpty ? null : await get('/api/theatre/records/${theatre.first['id']}'),
    'theatreSettings': await get('/api/theatre/settings'),
    'insCases': cases,
    'insSettings': await get('/api/insurance/settings'),
    'insReport': await get('/api/insurance/report'),
    'documents': [
      for (final t in ['discharge_summary', 'medical_report', 'sick_leave', 'referral'])
        if (documents.where((d) => d['type'] == t).firstOrNull case final d?) await get('/api/documents/${d['id']}'),
    ],
    'letters': [
      for (final l in letters.take(4)) await get('/api/letters/${l['id']}'),
    ],
    'letterSettings': await get('/api/settings/letters'),
    'accSettings': await get('/api/accounts/settings'),
    'accSheets': {
      for (final e in sheets.entries)
        if (e.value.isNotEmpty) e.key: await get('/api/accounts/sheets/${e.key}/${e.value.first['number']}'),
    },
    'moneyDaily': await get('/api/money/reports/daily-cash'),
  };
  File(args[2]).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(out));
  stdout.writeln('saved ${args[2]}');
  http.close();
}
