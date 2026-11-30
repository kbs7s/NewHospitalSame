import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' show sha256;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import '../models/user.dart';
import '../utils/paging.dart';
import '../utils/sessions.dart';
import '../utils/notify.dart';

const _json = {'content-type': 'application/json'};

/// Largest PDF accepted for printing / the archive.
const maxPrintBytes = 20 * 1024 * 1024;

/// What a PDF is, for the archive's file names and the job list.
const printKinds = ['registration', 'document', 'letter', 'receipt', 'statement', 'insurance'];

/// The station counts as online if it checked in this recently.
const stationOnlineFor = Duration(seconds: 60);

/// A job the station claimed but never reported on (closed half way)
/// goes back to the queue after this long.
const staleClaimAfter = Duration(minutes: 5);

/// Admin switches for what happens to papers, stored in app_settings.
/// All on by default.
const printSettingKeys = {
  'printOnRegister': 'print_on_register',
  'savePdfs': 'save_pdfs',
  'whatsappOnRegister': 'whatsapp_on_register',
};

/// Printing and the PDF archive.
///
/// Any device can send a PDF it made (registration paper, document,
/// letter, receipt, statement). The server keeps a copy in
/// `<data>/pdfs/YYYY/MM/` (if "save PDFs" is on) and, if asked, queues
/// it for the **print station** — the Windows app on the main PC, which
/// checks in every few seconds, takes the next job, prints it on its
/// chosen printer and reports back. Jobs wait in the queue while the
/// station is closed.
///
///   GET  /api/print/settings              (any signed-in user)
///   PUT  /api/print/settings              (Admin) { printOnRegister?, savePdfs?, whatsappOnRegister? }
///   POST /api/print/jobs                  raw PDF; headers X-Kind, X-Pid?, X-Ref?, X-Print: 1|0
///   GET  /api/print/jobs?status=          (Admin) recent jobs
///   POST /api/print/jobs/:id/retry        (Admin)
///   POST /api/print/station/heartbeat     { stationName, printerName }  (the station)
///   GET  /api/print/station               status: online, name, printer, queued
///   POST /api/print/station/next          claim the next job → { job } or { job: null }
///   GET  /api/print/jobs/:id/file         the PDF (the station)
///   POST /api/print/jobs/:id/result       { ok: bool, error? }
/// The PDF must start like one.
bool looksLikePdf(List<int> bytes) =>
    bytes.length >= 5 && utf8.decode(bytes.sublist(0, 5), allowMalformed: true) == '%PDF-';

/// The station's status, for answers that queue a print job.
Map<String, dynamic> printStationStatus(AppDatabase appDb) {
  final seen = DateTime.tryParse(appDb.setting('station_seen_at') ?? '');
  final queued =
      appDb.db.select("SELECT COUNT(*) AS n FROM print_jobs WHERE status IN ('queued', 'printing');").first['n'];
  return {
    'online': seen != null && DateTime.now().toUtc().difference(seen) < stationOnlineFor,
    'stationName': appDb.setting('station_name'),
    'printerName': appDb.setting('station_printer'),
    'lastSeenAt': seen?.toIso8601String(),
    'queued': queued,
  };
}

/// A PDF written to disk whose archive / print-job rows are not saved
/// yet. [record] saves them (call it inside the caller's transaction);
/// if that transaction fails, [discard] removes the file again so no
/// file is left without its row.
class PendingPdf {
  final File file;
  final String relPath;
  final List<int> bytes;
  final String kind;
  final String? pid;
  final String? ref;
  final bool save;
  final bool print;
  int? archiveId;
  int? jobId;

  PendingPdf._(this.file, this.relPath, this.bytes, this.kind, this.pid, this.ref, this.save, this.print);

  /// Writes the file, following Admin's switches (save PDFs; print the
  /// registration paper). Null when neither applies: nothing to do.
  static PendingPdf? write(AppDatabase appDb,
      {required List<int> bytes, required String kind, String? pid, String? ref, required bool wantPrint}) {
    bool on(String key) => appDb.setting(key) != '0';
    final save = on('save_pdfs');
    final print = wantPrint && (kind != 'registration' || on('print_on_register'));
    if (!save && !print) return null;

    // <data>/pdfs/2026/10/<pid>_<kind>_<ref>_<time>.pdf — only letters,
    // digits, - and _ from the patient ID and number, never names.
    String safePart(String? v) => (v ?? '').replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final now = DateTime.now();
    final stamp = '${now.millisecondsSinceEpoch}${Random.secure().nextInt(1000).toString().padLeft(3, '0')}';
    final name = [safePart(pid), kind, safePart(ref), stamp].where((s) => s.isNotEmpty).join('_');
    final folder = save ? ['pdfs', '${now.year}', now.month.toString().padLeft(2, '0')] : ['print_queue'];
    final file = File(appDb.dataPath([...folder, '$name.pdf']));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
    return PendingPdf._(file, [...folder, '$name.pdf'].join('/'), bytes, kind, pid, ref, save, print);
  }

  void record(Database db, String username) {
    if (save) {
      db.execute('''
        INSERT INTO pdf_archive (kind, pid, ref, file_path, size, sha256, created_by) VALUES (?, ?, ?, ?, ?, ?, ?);
      ''', [kind, pid, ref, relPath, bytes.length, sha256.convert(bytes).toString(), username]);
      archiveId = db.lastInsertRowId;
    }
    if (print) {
      db.execute('INSERT INTO print_jobs (kind, pid, ref, file_path, created_by) VALUES (?, ?, ?, ?, ?);',
          [kind, pid, ref, relPath, username]);
      jobId = db.lastInsertRowId;
    }
  }

  void discard() {
    try {
      file.deleteSync();
    } catch (_) {}
  }

  Map<String, dynamic> toJson() => {'archived': archiveId == null ? null : relPath, 'jobId': jobId};
}

Router printRoutes(AppDatabase appDb) {
  final db = appDb.db;
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;

  bool settingOn(String key) => appDb.setting(key) != '0';

  Map<String, bool> settings() => {for (final e in printSettingKeys.entries) e.key: settingOn(e.value)};

  Map<String, dynamic> stationStatus() => printStationStatus(appDb);

  Map<String, dynamic> jobJson(Map r) => {
        'id': r['id'],
        'kind': r['kind'],
        'pid': r['pid'],
        'ref': r['ref'],
        'status': r['status'],
        'error': r['error'],
        'attempts': r['attempts'],
        'station': r['station'],
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'finishedAt': r['finished_at'],
      };

  router.get('/settings', (Request request) {
    if (userOf(request) == null) return unauthorized();
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  router.put('/settings', (Request request) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final body = jsonDecode(await request.readAsString()) as Map;
    for (final MapEntry(:key, value: column) in printSettingKeys.entries) {
      if (!body.containsKey(key)) continue;
      final v = body[key];
      if (v is! bool) return badRequest('$key must be true or false', code: 'invalid_input');
      appDb.putSetting(column, v ? '1' : '0');
    }
    return Response.ok(jsonEncode(settings()), headers: _json);
  });

  router.post('/jobs', (Request request) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    final kind = request.headers['x-kind'] ?? '';
    if (!printKinds.contains(kind)) return badRequest('Unknown kind', code: 'invalid_input');
    final pid = request.headers['x-pid'];
    final ref = request.headers['x-ref'];
    final wantPrint = request.headers['x-print'] == '1';

    final builder = BytesBuilder(copy: false);
    await for (final chunk in request.read()) {
      builder.add(chunk);
      if (builder.length > maxPrintBytes) {
        return apiError(413, 'file_too_large', 'Files must be 20 MB or smaller', {'mb': 20});
      }
    }
    final bytes = builder.takeBytes();
    if (!looksLikePdf(bytes)) {
      return badRequest('Only PDF files can be printed or saved', code: 'file_type_invalid');
    }

    final stored = PendingPdf.write(appDb,
        bytes: bytes, kind: kind, pid: pid, ref: ref, wantPrint: wantPrint);
    if (stored == null) return Response.ok(jsonEncode({'archived': null, 'jobId': null}), headers: _json);
    try {
      inTransaction(db, () => stored.record(db, user.username));
    } catch (_) {
      stored.discard();
      rethrow;
    }
    return Response(201, body: jsonEncode({...stored.toJson(), 'station': stationStatus()}), headers: _json);
  });

  router.get('/jobs', (Request request) {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final status = request.url.queryParameters['status'];
    // Paged (was a silent cap of 100).
    final page = Paging.of(request, defaultLimit: 100);
    final filter = status == null ? '' : 'WHERE status = ?';
    final filterArgs = <Object?>[if (status != null) status];
    final total = db.select('SELECT COUNT(*) AS n FROM print_jobs $filter;', filterArgs).first['n'] as int;
    final rows = db.select('SELECT * FROM print_jobs $filter ORDER BY id DESC ${page.sql};', [...filterArgs, ...page.args]);
    return page.respond([for (final r in rows) jobJson(r)], total);
  });

  router.post('/jobs/<id>/retry', (Request request, String id) {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    db.execute(
        "UPDATE print_jobs SET status = 'queued', error = NULL, claimed_at = NULL WHERE id = ? AND status = 'failed';",
        [int.tryParse(id)]);
    final rows = db.select('SELECT * FROM print_jobs WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Print job not found', code: 'not_found');
    return Response.ok(jsonEncode(jobJson(rows.first)), headers: _json);
  });

  // ------------------------------------------------------------ station

  Response? station(Request request) {
    final user = userOf(request);
    if (user == null) return unauthorized();
    // Any staff account signed in on the main PC can run the station,
    // but not the Writer (letters only).
    if (user.role == 'Writer') return forbidden();
    return null;
  }

  router.get('/station', (Request request) {
    if (userOf(request) == null) return unauthorized();
    return Response.ok(jsonEncode(stationStatus()), headers: _json);
  });

  router.post('/station/heartbeat', (Request request) async {
    final denied = station(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    String? clean(Object? v) => v is String && v.trim().isNotEmpty ? v.trim().substring(0, min(v.trim().length, 120)) : null;
    appDb.putSetting('station_name', clean(body['stationName']));
    appDb.putSetting('station_printer', clean(body['printerName']));
    appDb.putSetting('station_seen_at', DateTime.now().toUtc().toIso8601String());
    return Response.ok(jsonEncode(stationStatus()), headers: _json);
  });

  router.post('/station/next', (Request request) {
    final denied = station(request);
    if (denied != null) return denied;
    appDb.putSetting('station_seen_at', DateTime.now().toUtc().toIso8601String());
    final job = inTransaction(db, () {
      // A job claimed long ago but never reported goes back to the queue.
      db.execute('''
        UPDATE print_jobs SET status = 'queued', claimed_at = NULL
        WHERE status = 'printing' AND claimed_at < ?;
      ''', [sqliteUtc(DateTime.now().subtract(staleClaimAfter))]);
      final rows = db.select("SELECT * FROM print_jobs WHERE status = 'queued' ORDER BY id LIMIT 1;");
      if (rows.isEmpty) return null;
      db.execute('''
        UPDATE print_jobs SET status = 'printing', claimed_at = datetime('now'), attempts = attempts + 1, station = ?
        WHERE id = ?;
      ''', [appDb.setting('station_name'), rows.first['id']]);
      return db.select('SELECT * FROM print_jobs WHERE id = ?;', [rows.first['id']]).first;
    });
    return Response.ok(jsonEncode({'job': job == null ? null : jobJson(job)}), headers: _json);
  });

  router.get('/jobs/<id>/file', (Request request, String id) {
    final denied = station(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT file_path FROM print_jobs WHERE id = ?;', [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Print job not found', code: 'not_found');
    final file = File(appDb.dataPath((rows.first['file_path'] as String).split('/')));
    if (!file.existsSync()) return notFound('The file is missing on the server', code: 'not_found');
    return Response.ok(file.readAsBytesSync(), headers: {'content-type': 'application/pdf', 'cache-control': 'no-store'});
  });

  router.post('/jobs/<id>/result', (Request request, String id) async {
    final denied = station(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final ok = body['ok'] == true;
    final error = (body['error'] as String?)?.trim();
    final rows = db.select("SELECT * FROM print_jobs WHERE id = ? AND status = 'printing';", [int.tryParse(id)]);
    if (rows.isEmpty) return notFound('Print job not found', code: 'not_found');
    final job = rows.first;
    db.execute('''
      UPDATE print_jobs SET status = ?, error = ?, finished_at = datetime('now') WHERE id = ?;
    ''', [ok ? 'printed' : 'failed', ok ? null : (error == null || error.isEmpty ? 'Print failed' : error), job['id']]);
    if (!ok) {
      notifyRoles(db, 'print_failed',
          pid: job['pid'] as String?, ref: 'print:${job['id']}', params: {'job': job['id'], 'kind': job['kind'], 'error': error});
    }
    // A print-only copy (saving switched off) isn't kept once printed.
    final path = job['file_path'] as String;
    if (ok && path.startsWith('print_queue/')) {
      try {
        File(appDb.dataPath(path.split('/'))).deleteSync();
      } catch (_) {}
    }
    return Response.ok(jsonEncode(jobJson(db.select('SELECT * FROM print_jobs WHERE id = ?;', [job['id']]).first)),
        headers: _json);
  });

  return router;
}
