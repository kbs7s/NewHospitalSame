import 'dart:convert';
import '../db.dart';
import '../routes/letter_routes.dart' show letterNextNumberKey;
import 'server_log.dart';

/// The hospital's "official letters" program (نظام الكتب الرسمية, a
/// browser page) kept its letters in the browser and could save a backup
/// file: { app: 'official-letters', settings, docs: [...] }. This brings
/// its letters in (1.13.0). Its types map to ours; its fields map to our
/// keys (see the app's services/letter_templates.dart). Letters already
/// brought in (by the program's own id) are skipped. Its settings
/// (letterhead, signature, footer…) only when Admin ticks them.
const htmlLetterTypes = {
  'official': 'free',
  'sihasdor': 'confirmation',
  'report': 'medical_report',
  'leave': 'sick_leave',
  'birth': 'birth',
};

String? _sex(Object? v) => v == 'أنثى' ? 'F' : (v == 'ذكر' ? 'M' : null);

/// The letter's fields in our keys.
Map<String, String> htmlLetterFields(String type, Map f, String body) {
  String? s(String k) {
    final v = '${f[k] ?? ''}'.trim();
    return v.isEmpty ? null : v;
  }

  final out = <String, String?>{
    'patientSex': _sex(f['gender']),
    ...switch (type) {
      'confirmation' => {
          'theirNumber': s('refNo'),
          'theirDate': s('refDate'),
          'docKind': s('docKind'),
          'reportNumber': s('repNo'),
          'reportDate': s('repDate'),
          'billNumber': s('billNo'),
          'billDate': s('billDate'),
        },
      'medical_report' => {
          'admissionDate': s('inDate'),
          'dischargeDate': s('outDate'),
          'operation': s('operation'),
          'doctor': s('doctor'),
          'doctorSex': _sex(f['drGender']),
          'anaesthesia': s('anesth'),
          'operationClass': s('opClass'),
          'extra': s('extra'),
        },
      'sick_leave' => {
          'job': s('job'),
          'address': s('address'),
          'admissionDate': s('inDate'),
          'dischargeDate': s('outDate'),
          'doctor': s('doctor'),
          'doctorSex': _sex(f['drGender']),
          'periodDays': s('days'),
          'leaveFrom': s('leaveFrom'),
          // The program's sick-leave text is the diagnosis.
          'diagnosis': body.trim().isEmpty ? null : body.trim(),
        },
      'birth' => {
          'husband': s('father'),
          'birthDate': s('bDate'),
          'birthTime': s('bTime'),
          'birthType': s('bType'),
          'babySex': switch (f['babySex']) { 'أنثى' => 'F', 'توأم' => 'twins', 'ذكر' => 'M', _ => null },
          'weight': s('weight'),
          'babyName': s('babyName'),
          'doctor': s('doctor'),
          'doctorSex': _sex(f['drGender']),
        },
      _ => const <String, String?>{},
    },
  };
  if (type == 'birth') out.remove('patientSex');
  return {for (final e in out.entries) if (e.value != null) e.key: e.value!};
}

Map<String, dynamic> importHtmlLetters(AppDatabase appDb, Map<String, dynamic> data,
    {required String username, required bool dryRun, bool withSettings = false}) {
  final db = appDb.db;
  final done = {
    for (final r in db.select("SELECT source_id FROM letters WHERE source = 'html';")) '${r['source_id']}',
  };
  final fresh = <Map<String, dynamic>>[];
  var invalid = 0, already = 0;
  final byType = <String, int>{};
  for (final d in data['docs'] as List) {
    if (d is! Map || d['id'] == null || !htmlLetterTypes.containsKey(d['type'])) {
      invalid++;
      continue;
    }
    if (done.contains('${d['id']}')) {
      already++;
      continue;
    }
    final type = htmlLetterTypes[d['type']]!;
    fresh.add({...d.cast<String, dynamic>(), '_type': type});
    byType[type] = (byType[type] ?? 0) + 1;
  }
  // Numbers also used by letters already here (written in this app or
  // brought in before), or twice in the file.
  final existing = {
    for (final r in db.select("SELECT DISTINCT number FROM letters WHERE direction = 'outgoing' AND number IS NOT NULL;"))
      '${r['number']}',
  };
  final seen = <String>{}, clashes = <String>{};
  for (final d in fresh) {
    final n = '${d['number'] ?? ''}'.trim();
    if (n.isEmpty) continue;
    if (existing.contains(n) || !seen.add(n)) clashes.add(n);
  }
  // The series continues as the 1.8 import does: after the highest of the
  // 20 most recent letters (by date), leaving out numbers more than 1000
  // from their median, and never below this app's own letters.
  final dated = [...fresh]..sort((a, b) => '${a['date'] ?? ''}'.compareTo('${b['date'] ?? ''}'));
  final recent = [
    for (final d in dated.reversed.take(20))
      if (int.tryParse('${d['number'] ?? ''}'.trim()) case final n?) n
  ]..sort();
  final median = recent.isEmpty ? 0 : recent[recent.length ~/ 2];
  final usual = [for (final n in recent) if ((n - median).abs() <= 1000) n];
  final native = db.select('''
    SELECT MAX(CAST(number AS INTEGER)) AS m FROM letters WHERE direction = 'outgoing' AND source IS NULL
      AND number GLOB '[0-9]*' AND number NOT GLOB '*[^0-9]*';
  ''').first['m'] as int?;
  final next = usual.isEmpty ? null : [usual.last + 1, (native ?? 0) + 1].reduce((a, b) => a > b ? a : b);
  final days = [for (final d in dated) if ('${d['date'] ?? ''}'.isNotEmpty) '${d['date']}'];
  final settings = data['settings'] is Map ? (data['settings'] as Map).cast<String, dynamic>() : null;
  final result = <String, dynamic>{
    'dryRun': dryRun,
    'docs': (data['docs'] as List).length,
    'toImport': fresh.length,
    'alreadyImported': already,
    'invalid': invalid,
    'byType': byType,
    'duplicateNumbers': clashes.toList()..sort(),
    'dateFrom': days.isEmpty ? null : days.first,
    'dateTo': days.isEmpty ? null : days.last,
    'nextNumber': next,
    'hasSettings': settings != null,
  };
  if (dryRun) return {...result, 'imported': 0};

  inTransaction(db, () {
    for (final d in fresh) {
      final type = d['_type'] as String;
      final f = d['f'] is Map ? d['f'] as Map : const {};
      final body = '${d['body'] ?? ''}';
      final fields = {
        ...htmlLetterFields(type, f, body),
        if ('${d['cc'] ?? ''}'.trim().isNotEmpty) 'cc': '${d['cc']}'.trim(),
      };
      final created = DateTime.tryParse('${d['created'] ?? ''}');
      final at = created == null ? null : sqliteUtc(created);
      final day = DateTime.tryParse('${d['date'] ?? ''}') == null ? null : '${d['date']}';
      db.execute('''
        INSERT INTO letters (direction, status, language, number, letter_type, subject, body, correspondent,
          patient_name, fields, writer_name, letter_date, created_by, created_at, issued_by, issued_at,
          updated_at, source, source_id)
        VALUES ('outgoing', 'issued', 'ar', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, datetime('now')), ?,
          COALESCE(?, datetime('now')), datetime('now'), 'html', ?);
      ''', [
        '${d['number'] ?? ''}'.trim().isEmpty ? null : '${d['number']}'.trim(),
        type,
        '${d['subject'] ?? ''}',
        body,
        '${d['sendto'] ?? ''}'.trim().isEmpty ? null : '${d['sendto']}'.trim(),
        '${f['pname'] ?? ''}'.trim().isEmpty ? null : '${f['pname']}'.trim(),
        fields.isEmpty ? null : jsonEncode(fields),
        '${d['user'] ?? ''}'.trim().isEmpty ? username : '${d['user']}'.trim(),
        day,
        username,
        at,
        username,
        at,
        '${d['id']}',
      ]);
      db.execute('INSERT INTO letter_history (letter_id, action, username, note) VALUES (?, ?, ?, ?);',
          [db.lastInsertRowId, 'imported', username, 'html ${d['id']}']);
    }
    if (next != null) appDb.putSetting(letterNextNumberKey, '$next');
    if (withSettings && settings != null) _applySettings(appDb, settings);
  });
  ServerLog.info('[import] ${fresh.length} letters imported from the official letters program by $username');
  return {...result, 'imported': fresh.length};
}

/// The program's letterhead, signature, footer and print options, in our
/// letter settings (images arrive as data: URLs).
void _applySettings(AppDatabase appDb, Map<String, dynamic> s) {
  void text(String key, Object? v) {
    final t = '${v ?? ''}'.trim();
    if (t.isNotEmpty) appDb.putSetting(key, t);
  }

  text('letter_top', s['top']);
  text('letter_org', s['org']);
  text('letter_dept', s['dept']);
  text('letter_contact', s['contact']);
  text('letter_slogan', s['slogan']);
  text('letter_closing', s['closing']);
  final sig = [for (final k in ['sigTitle', 'sigName', 'sigPos']) '${s[k] ?? ''}'.trim()];
  if (sig.any((l) => l.isNotEmpty)) appDb.putSetting('letter_signature', jsonEncode(sig));
  final size = num.tryParse('${s['size'] ?? ''}');
  if (size != null && size >= 10 && size <= 24) appDb.putSetting('letter_font_size', '${size.round()}');
  final top = num.tryParse('${s['plainTop'] ?? ''}');
  if (top != null && top >= 0 && top <= 120) appDb.putSetting('letter_plain_top', '${top.round()}');
  if (s['writer'] is bool) appDb.putSetting('letter_print_writer', s['writer'] == true ? '1' : '0');
  final img = s['img'] is Map ? s['img'] as Map : const {};
  for (final (k, key) in [('logo', 'letter_logo'), ('header', 'letter_header_image'), ('footer', 'letter_footer_image')]) {
    final m = RegExp(r'^data:(image/(?:png|jpeg));base64,(.+)$').firstMatch('${img[k] ?? ''}');
    if (m == null) continue;
    appDb.putSetting('${key}_mime', m.group(1));
    appDb.putSetting(key, m.group(2));
  }
}
