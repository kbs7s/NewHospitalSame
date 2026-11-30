// The print station end to end on a DEMO server: each department sends a
// real PDF (from app/test/live_prints_test.dart) to be archived and
// printed; a "station" takes each job, downloads it and reports it
// printed. Checks every file comes back byte for byte and is printed once.
//
//   dart run tool/print_station_check.dart http://127.0.0.1:8095 Demo@2026 <folder with the live PDFs>
import 'dart:convert';
import 'dart:io';

final http = HttpClient();
late String base;
var problems = 0;

Future<(int, dynamic, List<int>)> call(String token, String method, String path,
    {Object? json, List<int>? pdf, Map<String, String> headers = const {}}) async {
  final rq = await http.openUrl(method, Uri.parse('$base$path'));
  rq.headers.set('authorization', 'Bearer $token');
  headers.forEach(rq.headers.set);
  if (json != null) {
    rq.headers.contentType = ContentType.json;
    rq.add(utf8.encode(jsonEncode(json)));
  }
  if (pdf != null) {
    rq.headers.set('content-type', 'application/pdf');
    rq.add(pdf);
  }
  final rs = await rq.close();
  final bytes = await rs.fold<List<int>>([], (a, b) => a..addAll(b));
  final isJson = rs.headers.contentType?.mimeType.contains('json') ?? false;
  return (rs.statusCode, isJson ? jsonDecode(utf8.decode(bytes)) : null, bytes);
}

Future<String> login(String u, String p) async =>
    (await call('', 'POST', '/api/login', json: {'username': u, 'password': p})).$2['token'] as String;

void check(bool ok, String what) {
  if (!ok) problems++;
  stdout.writeln('${ok ? 'ok ' : 'BAD'} $what');
}

Future<void> main(List<String> args) async {
  base = args[0];
  final pw = args[1];
  final dir = Directory(args[2]);
  final admin = await login('admin', pw);
  await call(admin, 'PUT', '/api/print/settings', json: {'printOnRegister': true, 'savePdfs': true});

  pdfFile(String start) => dir.listSync().whereType<File>().firstWhere((f) => f.uri.pathSegments.last.contains(start));
  final sends = [
    ('reception1', 'registration', 'reception_registration_regular_ar'),
    ('dr.laith', 'document', 'documents_discharge_summary'),
    ('writer1', 'letter', 'letters_outgoing'),
    ('cashier1', 'receipt', 'billing_payment_receipt_ar'),
    ('cashier2', 'statement', 'billing_statement_ar'),
    ('insurance1', 'insurance', 'insurance_receipt'),
    ('accountant1', 'receipt', 'accounts_sheet_ops'),
    ('theatre1', 'document', 'theatre_form_ar'),
    ('pharmacy1', 'receipt', 'pharmacy_rx_a5_classic'),
    ('nurse1', 'document', 'nursing_missed_doses_ar'),
  ];
  final sent = <int, List<int>>{};
  for (final (user, kind, file) in sends) {
    final t = await login(user, pw);
    final bytes = pdfFile(file).readAsBytesSync();
    final (code, j, _) = await call(t, 'POST', '/api/print/jobs',
        pdf: bytes, headers: {'x-kind': kind, 'x-ref': file, 'x-print': '1'});
    check(code == 201 && j['jobId'] != null, '$user sends $kind ($file) -> $code');
    if (j is Map && j['jobId'] is int) sent[j['jobId'] as int] = bytes;
  }
  // Not a PDF: refused.
  final (bad, _, _) = await call(await login('reception1', pw), 'POST', '/api/print/jobs',
      pdf: utf8.encode('hello'), headers: {'x-kind': 'registration', 'x-print': '1'});
  check(bad == 400, 'a file that is not a PDF is refused ($bad)');
  // The Writer may not run the station.
  final (w, _, _) = await call(await login('writer1', pw), 'POST', '/api/print/station/next');
  check(w == 403, 'the Writer cannot run the print station ($w)');

  // The station (Reception's PC) prints everything once.
  final station = await login('reception2', pw);
  await call(station, 'POST', '/api/print/station/heartbeat', json: {'stationName': 'Reception PC', 'printerName': 'HP LaserJet'});
  final printed = <int>[];
  while (true) {
    final (_, j, _) = await call(station, 'POST', '/api/print/station/next');
    final job = j['job'];
    if (job == null) break;
    final id = job['id'] as int;
    final (fc, _, file) = await call(station, 'GET', '/api/print/jobs/$id/file');
    check(fc == 200 && (sent[id] == null || _same(file, sent[id]!)), 'job $id (${job['kind']}) downloads byte for byte');
    final (rc, _, _) = await call(station, 'POST', '/api/print/jobs/$id/result', json: {'ok': true});
    check(rc == 200, 'job $id reported printed ($rc)');
    printed.add(id);
  }
  check(sent.keys.every(printed.contains), 'every job printed (${printed.length})');
  check(printed.toSet().length == printed.length, 'no job printed twice');
  final (_, jobs, _) = await call(admin, 'GET', '/api/print/jobs');
  final list = (jobs is Map ? jobs['items'] : jobs) as List;
  check(list.every((j) => j['status'] == 'printed'), 'Admin sees every job printed (${list.map((j) => j['status']).toSet()})');
  stdout.writeln(problems == 0 ? 'Print station: all good' : 'Print station: $problems problem(s)');
  http.close();
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
