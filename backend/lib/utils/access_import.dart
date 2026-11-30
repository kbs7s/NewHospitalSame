import 'dart:convert';
import '../db.dart';
import '../routes/letter_routes.dart' show letterNextNumberKey;
import 'server_log.dart';

/// Imports the letters of the hospital's old Access writer program, from
/// the JSON that tool/export_shifaa.ps1 writes (tables PDATA and DDATA
/// only — never the program's users or sign-in log).
///
///   PDATA  letters: IDNumber, IDDate, sendto, Subject, pname, Sumall
///          (the full text), NUSER (the writer). Subject تقرير طبي /
///          تقرير → medical report; صحة صدور → confirmation; anything else
///          → free letter.
///   DDATA  sick leaves: the same plus InTime, OutTime, dname (doctor),
///          Peroid (period), Pworker (job), Location (address); Sumall is
///          the diagnosis.
///
/// PDATA and DDATA share one hand-typed number series: numbers are kept
/// exactly as they were (blanks, duplicates and odd ones included). A row
/// already imported (same table and Access ID) is skipped, so importing
/// the same file twice adds nothing. With [dryRun] nothing is saved and
/// the answer is the preview; otherwise everything is saved in one
/// transaction (all or nothing) and the next letter number is set to one
/// more than the highest number among the 20 most recent letters, leaving
/// out typing mistakes (see below) — not the highest number overall.
Map<String, dynamic> importAccessLetters(AppDatabase appDb, Map<String, dynamic> data,
    {required String username, bool dryRun = true}) {
  final db = appDb.db;
  final rows = <_AccessLetter>[];
  var invalid = 0;
  for (final table in ['PDATA', 'DDATA']) {
    final list = data[table];
    if (list == null) continue;
    if (list is! List) {
      invalid++;
      continue;
    }
    for (final r in list) {
      final row = r is Map ? _AccessLetter.from(table, r.cast<String, dynamic>()) : null;
      if (row == null) {
        invalid++;
      } else {
        rows.add(row);
      }
    }
  }

  final already = <String>{
    for (final r in db.select("SELECT source, source_id FROM letters WHERE source LIKE 'access:%';"))
      '${r['source']}#${r['source_id']}',
  };
  final fresh = [for (final r in rows) if (!already.contains(r.key)) r];

  // Numbers: blanks, duplicates (within the file and with letters already
  // here) and outliers (far from the usual range), for the preview.
  final numbers = [for (final r in rows) if (r.number != null) int.parse(r.number!)]..sort();
  final counts = <String, int>{};
  for (final r in rows) {
    if (r.number != null) counts[r.number!] = (counts[r.number!] ?? 0) + 1;
  }
  final existing = <String>{
    for (final r in db.select(
        "SELECT DISTINCT number FROM letters WHERE direction = 'outgoing' AND number IS NOT NULL AND (source IS NULL OR source NOT LIKE 'access:%');"))
      r['number'] as String,
  };
  final duplicates = {
    for (final MapEntry(:key, :value) in counts.entries)
      if (value > 1 || existing.contains(key)) key,
  };
  final median = numbers.isEmpty ? 0 : numbers[numbers.length ~/ 2];
  final outliers = {for (final n in numbers) if ((n - median).abs() > 1000) n}.toList()..sort();

  final dated = [for (final r in rows) if (r.day != null) r.day!]..sort();
  final latest = [...rows.where((r) => r.number != null && r.issuedAt != null)]
    ..sort((a, b) => a.issuedAt!.compareTo(b.issuedAt!) != 0 ? a.issuedAt!.compareTo(b.issuedAt!) : a.id.compareTo(b.id));
  // Letters written here since (plain numbers, not imported) keep the
  // series moving past them.
  final native = db.select('''
    SELECT MAX(CAST(number AS INTEGER)) AS m FROM letters WHERE direction = 'outgoing' AND source IS NULL
      AND number GLOB '[0-9]*' AND number NOT GLOB '*[^0-9]*';
  ''').first['m'] as int?;
  // The series continues after the highest of the 20 most recent letters
  // (by date, then Access ID), leaving out numbers more than 1000 away
  // from their median: the very last letter may carry a typing mistake
  // (2889 for 2989), and old outliers (255, 17282) are not the series.
  final recent = [for (final r in latest.reversed.take(20)) int.parse(r.number!)]..sort();
  final recentMedian = recent.isEmpty ? 0 : recent[recent.length ~/ 2];
  final usual = [for (final n in recent) if ((n - recentMedian).abs() <= 1000) n];
  final next = usual.isEmpty ? null : [usual.last + 1, (native ?? 0) + 1].reduce((a, b) => a > b ? a : b);

  final byType = <String, int>{};
  for (final r in fresh) {
    byType[r.type] = (byType[r.type] ?? 0) + 1;
  }
  final result = <String, dynamic>{
    'dryRun': dryRun,
    'rows': rows.length,
    'letters': rows.where((r) => r.table == 'PDATA').length,
    'sickLeaves': rows.where((r) => r.table == 'DDATA').length,
    'invalid': invalid,
    'alreadyImported': rows.length - fresh.length,
    'toImport': fresh.length,
    'byType': byType,
    'dateFrom': dated.isEmpty ? null : dated.first.substring(0, 10),
    'dateTo': dated.isEmpty ? null : dated.last.substring(0, 10),
    'numberMin': numbers.isEmpty ? null : numbers.first,
    'numberMax': numbers.isEmpty ? null : numbers.last,
    'blankNumbers': rows.where((r) => r.number == null).length,
    'duplicateNumbers': duplicates.length,
    'outlierNumbers': outliers,
    'nextNumber': next,
  };
  if (dryRun || fresh.isEmpty) return {...result, 'imported': 0};

  inTransaction(db, () {
    for (final r in fresh) {
      db.execute('''
        INSERT INTO letters (direction, status, language, number, letter_type, subject, body, correspondent,
          patient_name, fields, writer_name, letter_date, created_by, created_at, issued_by, issued_at,
          updated_at, source, source_id)
        VALUES ('outgoing', 'issued', 'ar', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, datetime('now')), ?,
          COALESCE(?, datetime('now')), datetime('now'), ?, ?);
      ''', [
        r.number, r.type, r.subject, r.body, r.recipient, r.patientName,
        r.fields.isEmpty ? null : jsonEncode(r.fields), r.writer, r.day, username,
        r.issuedAt, username, r.issuedAt, r.source, r.id,
      ]);
      db.execute('INSERT INTO letter_history (letter_id, action, username, note) VALUES (?, ?, ?, ?);',
          [db.lastInsertRowId, 'imported', username, '${r.source} ${r.id}']);
    }
    if (next != null) {
      db.execute(
          'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
          [letterNextNumberKey, '$next']);
    }
  });
  ServerLog.info('[import] ${fresh.length} letters imported from Access by $username '
      '(${rows.length - fresh.length} already there, $invalid unreadable)');
  return {...result, 'imported': fresh.length};
}

class _AccessLetter {
  final String table;
  final int id;
  final String? number;
  final String? issuedAt; // UTC 'YYYY-MM-DD HH:MM:SS'
  final String? day; // the letter's date as written in Access (local)
  final String type;
  final String subject;
  final String? body;
  final String? recipient;
  final String? patientName;
  final String? writer;
  final Map<String, String> fields;

  _AccessLetter(this.table, this.id, this.number, this.issuedAt, this.day, this.type, this.subject, this.body, this.recipient,
      this.patientName, this.writer, this.fields);

  String get source => 'access:$table';
  String get key => '$source#$id';

  static String? _text(Object? v) {
    if (v == null) return null;
    final t = '$v'.trim();
    return t.isEmpty ? null : t;
  }

  /// Access dates are the hospital PC's local time.
  static String? _utc(Object? v) {
    final t = DateTime.tryParse(_text(v) ?? '');
    return t == null ? null : sqliteUtc(t);
  }

  static String? _day(Object? v) => _text(v)?.length != null && _text(v)!.length >= 10 ? _text(v)!.substring(0, 10) : null;

  static _AccessLetter? from(String table, Map<String, dynamic> r) {
    final id = r['ID'] is int ? r['ID'] as int : int.tryParse('${r['ID']}');
    if (id == null) return null;
    final rawNumber = _text(r['IDNumber']);
    final number = rawNumber != null && RegExp(r'^\d{1,9}$').hasMatch(rawNumber) ? '${int.parse(rawNumber)}' : null;
    final subject = _text(r['Subject']) ?? '';
    final String type;
    final fields = <String, String>{};
    String? body = _text(r['Sumall']);
    if (table == 'DDATA') {
      type = 'sick_leave';
      for (final (key, column, isDate) in [
        ('admissionDate', 'InTime', true),
        ('dischargeDate', 'OutTime', true),
        ('job', 'Pworker', false),
        ('address', 'Location', false),
        ('doctor', 'dname', false),
        ('periodText', 'Peroid', false),
      ]) {
        final v = isDate ? _day(r[column]) : _text(r[column]);
        if (v != null) fields[key] = v;
      }
      if (body != null) fields['diagnosis'] = body;
      body = sickLeaveBody(_text(r['pname']), fields);
    } else {
      type = switch (subject) {
        'تقرير طبي' || 'تقرير' => 'medical_report',
        'صحة صدور' => 'confirmation',
        _ => 'free',
      };
    }
    return _AccessLetter(table, id, number, _utc(r['IDDate']), _day(r['IDDate']), type, subject, body, _text(r['sendto']),
        _text(r['pname']), _text(r['NUSER']), fields);
  }
}

/// The sick-leave letter's text as labelled lines, as the old Access
/// program printed it. Kept the same as the app's template.
String sickLeaveBody(String? patientName, Map<String, String> f) {
  String line(String label, String? v) => '$label ${v ?? ''}'.trimRight();
  // Dates print as d/m/yyyy, like the Access letters.
  String? day(String? ymd) {
    final t = DateTime.tryParse(ymd ?? '');
    return t == null ? ymd : '${t.day}/${t.month}/${t.year}';
  }

  return [
    line('اسم المريض :', patientName),
    line('تاريخ الدخول :', day(f['admissionDate'])),
    line('تاريخ الخروج :', day(f['dischargeDate'])),
    line('المهنة :', f['job']),
    line('عنوان السكن :', f['address']),
    line('الطبيب المعالج :', f['doctor']),
    line('التشخيص :', f['diagnosis']),
    'ويحتاج الى إجازة مرضية لمدة ( ${f['periodText'] ?? ''} )',
  ].join('\n');
}
