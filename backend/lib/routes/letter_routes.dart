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
import '../utils/access_import.dart';
import '../utils/sessions.dart';
import '../utils/notify.dart';
import '../utils/html_letters_import.dart';
import '../utils/arabic.dart';

const _json = {'content-type': 'application/json'};

/// Who keeps the hospital's correspondence. Admin sees everything too.
const letterRoles = ['Admin', 'Writer'];

/// Largest scan accepted.
const maxAttachmentBytes = 10 * 1024 * 1024;

/// The file types accepted for scans, recognised by their first bytes
/// (the name and the type the device claims are not trusted).
String? sniffFileType(List<int> b) {
  bool starts(List<int> sig) => b.length >= sig.length && Iterable.generate(sig.length).every((i) => b[i] == sig[i]);
  if (starts([0x25, 0x50, 0x44, 0x46, 0x2D])) return 'application/pdf'; // %PDF-
  if (starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return 'image/png';
  if (starts([0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  return null;
}

const _extensions = {'application/pdf': 'pdf', 'image/png': 'png', 'image/jpeg': 'jpg'};

/// A file name safe to show and to send back in a download: no folders,
/// no control characters, at most 120 characters.
String safeFileName(String raw, String ext) {
  var name = raw.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'[\x00-\x1F"<>|:*?]'), '').trim();
  if (name.isEmpty) name = 'scan.$ext';
  return name.length > 120 ? name.substring(name.length - 120) : name;
}

/// The form fields each kind of outgoing letter keeps (as in the old
/// Access writer program). The patient's name is its own column.
/// 1.13.0: the fields of the hospital's "official letters" program are
/// mapped onto these keys (see the app's services/letter_templates.dart);
/// `cc` (نسخة منه إلى, one per line) belongs to every type, and (1.17.0)
/// `att`, the attachments line printed under the date (المرفقات).
const letterFieldKeys = {
  'free': ['cc', 'att'],
  'medical_report': [
    'patientSex', 'admissionDate', 'operation', 'doctor', 'doctorSex', 'anaesthesia', 'dischargeDate',
    'operationClass', 'extra', 'cc', 'att',
  ],
  'confirmation': [
    'theirNumber', 'theirDate', 'docKind', 'reportNumber', 'reportDate', 'billNumber', 'billDate', 'patientSex', 'cc', 'att',
  ],
  'sick_leave': [
    'patientSex', 'admissionDate', 'dischargeDate', 'job', 'address', 'doctor', 'doctorSex', 'diagnosis', 'periodDays',
    'periodText', 'leaveFrom', 'cc', 'att',
  ],
  'birth': [
    'husband', 'birthDate', 'birthTime', 'birthType', 'babySex', 'weight', 'babyName', 'doctor', 'doctorSex', 'cc', 'att',
  ],
};

/// The ready texts a new server starts with (1.17.0, from the hospital's
/// official letters program): name, subject, text.
const defaultLetterTemplates = [
  (
    'كتاب تغطية مرفقات',
    'مرفقات',
    'تهديكم مستشفانا أطيب التحايا...\nنرفق لكم طياً الوثائق المطلوبة الخاصة بالموضوع أعلاه، راجين التفضل بالاطلاع واتخاذ ما يلزم.',
  ),
  (
    'إجابة استفسار رسمي',
    'إجابة',
    'إشارة إلى كتابكم ذي العدد (   ) المؤرخ في   /  /    ، نود إعلامكم بالتفاصيل المدرجة أدناه:',
  ),
  (
    'تأييد استمرار بالدوام',
    'تأييد',
    'تهديكم مستشفانا أطيب التحايا...\nنؤيد لكم أن الموما إليه أعلاه مستمر بالعمل في مستشفانا لغاية تاريخه، وبناءً على طلبه مُنح هذا التأييد.',
  ),
];

/// Fields whose earlier values are offered while typing (most used first).
const letterSuggestionFields = {
  'correspondent': 'correspondent',
  'job': "json_extract(fields, '\$.job')",
  'address': "json_extract(fields, '\$.address')",
  'doctor': "json_extract(fields, '\$.doctor')",
  'operation': "json_extract(fields, '\$.operation')",
  'diagnosis': "json_extract(fields, '\$.diagnosis')",
};

/// Setting holding the next outgoing letter number.
const letterNextNumberKey = 'letter_next_number';

/// The next outgoing letter number: what Admin (or the Access import)
/// set, else one more than the highest plain number used so far.
/// Never a number already used: if it is taken, the next free one.
int nextLetterNumber(AppDatabase appDb) {
  final set = int.tryParse(appDb.setting(letterNextNumberKey) ?? '');
  var next = set != null && set > 0
      ? set
      : (appDb.db.select('''
          SELECT MAX(CAST(number AS INTEGER)) AS m FROM letters
          WHERE direction = 'outgoing' AND number GLOB '[0-9]*' AND number NOT GLOB '*[^0-9]*';
        ''').first['m'] as int? ?? 0) + 1;
  final used = appDb.db.prepare("SELECT 1 FROM letters WHERE direction = 'outgoing' AND number = ? LIMIT 1;");
  try {
    while (used.select(['$next']).isNotEmpty) {
      next++;
    }
  } finally {
    used.dispose();
  }
  return next;
}

bool _isDate(String text) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return false;
  final t = DateTime.tryParse(text);
  return t != null && t.toIso8601String().startsWith(text);
}

/// The hospital's letters (Writer role and Admin).
///
///   GET    /api/letters?direction=&status=&letterType=&q=&from=&to=&pid=&page=&pageSize=
///          (1.27.0: status=active is every letter not cancelled; q ignores
///          hamza forms, ة/ه, ى/ي, diacritics, tatweel and Arabic digits)
///   GET    /api/letters/next-number          { next } the suggested outgoing number
///   PUT    /api/letters/next-number          (Admin) { next }
///   GET    /api/letters/by-number/:n         an outgoing medical report with that number
///   GET    /api/letters/suggestions?field=   earlier values (correspondent, job, address, doctor…)
///   POST   /api/letters/import               (Admin) letters exported from the old Access program
///   GET    /api/letters/:id                 with attachments, history, replies
///   POST   /api/letters                     { direction: 'incoming', correspondent, subject, ... }
///                                           → registered at once with its IN- number
///                                           { direction: 'outgoing', ..., issue: true, number? }
///                                           → saved with its number in one step ("Save & print");
///                                           without issue: a draft
///   PUT    /api/letters/:id                 outgoing letters: drafts, and issued ones too (the
///                                           number never changes; the old text is kept)
///   POST   /api/letters/:id/issue           outgoing draft → its number { number?, allowDuplicateNumber? }
///   POST   /api/letters/:id/cancel          { reason } keeps its number
///   POST   /api/letters/:id/restore         a cancelled letter issued again (1.27.0)
///   POST   /api/letters/:id/printed
///   DELETE /api/letters/:id                 drafts only
///   POST   /api/letters/:id/attachments     raw file body, header X-File-Name (URL-encoded)
///   GET    /api/letters/:id/attachments/:a  the file
///
/// Fields: language (ar/en), subject, body (outgoing text), correspondent
/// (sender of an incoming letter / recipient of an outgoing one),
/// theirReference, letterDate (YYYY-MM-DD), receivedAt (incoming), pid
/// (a patient it concerns), replyToId (incoming letter answered),
/// signatoryName, signatoryTitle, notes, letterType (free, medical_report,
/// confirmation, sick_leave), fields (the type's form fields), patientName.
///
/// Outgoing letters are numbered in one plain series (2989, 2990…), as in
/// the old Access program: the writer gets the next number and may change
/// it; a number already used answers 409 letter_number_taken unless
/// allowDuplicateNumber is true.
Router letterRoutes(AppDatabase appDb) {
  final db = appDb.db;
  final router = Router();

  AppUser? userOf(Request r) => r.context['user'] as AppUser?;
  Response? allow(Request r) {
    final u = userOf(r);
    if (u == null) return unauthorized();
    if (!letterRoles.contains(u.role)) return forbidden();
    return null;
  }

  bool ownsOrAdmin(AppUser u, Object? username) => u.role == 'Admin' || u.username == username;

  // 1.27.0, the letters program v4: the search matches Arabic as people
  // type it (أ/إ/آ = ا, ة = ه, ى = ي, no diacritics or tatweel, Arabic
  // digits = 0-9).
  db.createFunction(
    functionName: 'norm_ar',
    argumentCount: const AllowedArgumentCount(1),
    deterministic: true,
    function: (args) => normalizeArabic(args[0]?.toString() ?? ''),
  );

  void history(int id, String action, String username, [String? note]) => db.execute(
      'INSERT INTO letter_history (letter_id, action, username, note) VALUES (?, ?, ?, ?);',
      [id, action, username, note]);

  const select = '''
    SELECT l.*, p.p_name,
      (SELECT COUNT(*) FROM letter_attachments a WHERE a.letter_id = l.id) AS attachment_count,
      (SELECT COUNT(*) FROM letters r WHERE r.reply_to_id = l.id AND r.status = 'issued') AS reply_count
    FROM letters l LEFT JOIN patients p ON p.pid = l.pid
  ''';

  Map<String, dynamic>? fieldsOf(Row r) {
    final f = r['fields'] as String?;
    if (f == null) return null;
    try {
      return (jsonDecode(f) as Map).cast<String, dynamic>();
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson(Row r) => {
        'id': r['id'],
        'letterType': r['letter_type'],
        'fields': fieldsOf(r),
        'writerName': r['writer_name'] ?? r['created_by'],
        'imported': r['source'] != null,
        'number': r['number'],
        'direction': r['direction'],
        'status': r['status'],
        'language': r['language'],
        'subject': r['subject'],
        'body': r['body'],
        'correspondent': r['correspondent'],
        'theirReference': r['their_reference'],
        'letterDate': r['letter_date'],
        'receivedAt': r['received_at'],
        'pid': r['pid'],
        // As typed on the letter; else the linked patient's name.
        'patientName': r['patient_name'] ?? r['p_name'],
        'replyToId': r['reply_to_id'],
        'signatoryName': r['signatory_name'],
        'signatoryTitle': r['signatory_title'],
        'notes': r['notes'],
        'createdBy': r['created_by'],
        'createdAt': r['created_at'],
        'issuedBy': r['issued_by'],
        'issuedAt': r['issued_at'],
        'cancelledBy': r['cancelled_by'],
        'cancelledAt': r['cancelled_at'],
        'cancelReason': r['cancel_reason'],
        'attachmentCount': r['attachment_count'],
        'replied': (r['reply_count'] as int? ?? 0) > 0,
      };

  Row? find(Object? id) {
    final rows = db.select('$select WHERE l.id = ?;', [id is String ? int.tryParse(id) : id]);
    return rows.isEmpty ? null : rows.first;
  }

  Response detail(int id, {int status = 200}) {
    final l = find(id)!;
    final attachments = db.select('SELECT * FROM letter_attachments WHERE letter_id = ? ORDER BY id;', [id]);
    final hist = db.select('SELECT * FROM letter_history WHERE letter_id = ? ORDER BY timestamp DESC, id DESC;', [id]);
    final replies = db.select(
        "SELECT id, number, status, subject FROM letters WHERE reply_to_id = ? AND status != 'draft' ORDER BY id;", [id]);
    final replyTo = l['reply_to_id'] == null
        ? null
        : db.select('SELECT id, number, subject, correspondent FROM letters WHERE id = ?;', [l['reply_to_id']]).firstOrNull;
    return Response(status,
        body: jsonEncode({
          ...toJson(l),
          'attachments': [
            for (final a in attachments)
              {
                'id': a['id'],
                'fileName': a['file_name'],
                'mime': a['mime'],
                'size': a['size'],
                'uploadedBy': a['uploaded_by'],
                'uploadedAt': a['uploaded_at'],
              }
          ],
          'history': [
            for (final h in hist)
              {'action': h['action'], 'username': h['username'], 'timestamp': h['timestamp'], 'note': h['note']}
          ],
          'replies': [for (final r in replies) {'id': r['id'], 'number': r['number'], 'status': r['status'], 'subject': r['subject']}],
          'versions': [
            for (final v in db.select(
                'SELECT * FROM letter_versions WHERE letter_id = ? ORDER BY edited_at DESC, id DESC;', [id]))
              {
                'editedBy': v['edited_by'],
                'editedAt': v['edited_at'],
                'oldValues': jsonDecode(v['old_values'] as String),
              }
          ],
          'replyTo': replyTo == null
              ? null
              : {'id': replyTo['id'], 'number': replyTo['number'], 'subject': replyTo['subject'], 'correspondent': replyTo['correspondent']},
        }),
        headers: _json);
  }

  String nextNumber(String prefix) {
    final year = DateTime.now().year;
    final key = 'letterseq_${prefix}_$year';
    final next = (int.tryParse(appDb.setting(key) ?? '') ?? 0) + 1;
    appDb.putSetting(key, '$next');
    return '$prefix-$year-${next.toString().padLeft(4, '0')}';
  }

  const textLimits = {
    'subject': 300,
    'body': 20000,
    'correspondent': 300,
    'theirReference': 100,
    'signatoryName': 120,
    'signatoryTitle': 120,
    'notes': 2000,
    'patientName': 200,
  };
  const columns = {
    'subject': 'subject',
    'body': 'body',
    'correspondent': 'correspondent',
    'theirReference': 'their_reference',
    'letterDate': 'letter_date',
    'pid': 'pid',
    'replyToId': 'reply_to_id',
    'signatoryName': 'signatory_name',
    'signatoryTitle': 'signatory_title',
    'notes': 'notes',
    'language': 'language',
    'patientName': 'patient_name',
    'letterType': 'letter_type',
    'fields': 'fields',
  };

  /// Checks the fields present in [body]; returns an error or the column
  /// values to save.
  (Response?, Map<String, Object?>) readFields(Map body, AppUser user) {
    final out = <String, Object?>{};
    for (final MapEntry(:key, value: column) in columns.entries) {
      if (!body.containsKey(key)) continue;
      final v = body[key];
      if (key == 'fields') {
        if (v == null) {
          out[column] = null;
          continue;
        }
        if (v is! Map) return (badRequest('fields must be an object', code: 'invalid_input'), out);
        final clean = <String, String>{};
        for (final MapEntry(key: k, value: fv) in v.entries) {
          if (fv == null || (fv is String && fv.trim().isEmpty)) continue;
          if (fv is! String && fv is! num) return (badRequest('fields.$k must be text', code: 'invalid_input'), out);
          final text = '$fv'.trim();
          if (text.length > 2000) {
            return (badRequest('$k is too long', code: 'letter_field_too_long', params: {'field': k}), out);
          }
          clean['$k'] = text;
        }
        out[column] = clean.isEmpty ? null : jsonEncode(clean);
        continue;
      }
      if (key == 'letterType') {
        if (!AppDatabase.letterTypes.contains(v)) {
          return (badRequest('letterType must be one of ${AppDatabase.letterTypes.join(', ')}', code: 'invalid_input'), out);
        }
        out[column] = v;
        continue;
      }
      if (key == 'replyToId') {
        if (v == null) {
          out[column] = null;
          continue;
        }
        if (v is! int) return (badRequest('replyToId must be a number', code: 'invalid_input'), out);
        final target = db.select('SELECT direction, status FROM letters WHERE id = ?;', [v]);
        if (target.isEmpty || target.first['direction'] != 'incoming' || target.first['status'] != 'issued') {
          return (notFound('The letter being answered was not found', code: 'letter_not_found'), out);
        }
        out[column] = v;
        continue;
      }
      if (v != null && v is! String) return (badRequest('$key must be text', code: 'invalid_input'), out);
      final text = (v as String?)?.trim();
      final value = text == null || text.isEmpty ? null : text;
      if (key == 'language') {
        if (!['ar', 'en'].contains(value)) return (badRequest('language must be ar or en', code: 'invalid_input'), out);
      } else if (key == 'letterDate') {
        if (value != null && !_isDate(value)) return (badRequest('letterDate must be YYYY-MM-DD', code: 'invalid_date'), out);
      } else if (key == 'pid') {
        if (value != null) {
          final p = db.select('SELECT hidden FROM patients WHERE pid = ?;', [value]);
          if (p.isEmpty || (p.first['hidden'] == 1 && user.role != 'Admin')) {
            return (notFound('Patient not found', code: 'patient_not_found'), out);
          }
        }
      } else if (value != null && value.length > textLimits[key]!) {
        return (badRequest('$key is too long', code: 'letter_field_too_long', params: {'field': key}), out);
      }
      out[column] = value;
    }
    return (null, out);
  }

  /// Drops form fields that don't belong to the letter's type.
  void keepTypeFields(Map<String, Object?> values, String type) {
    final raw = values['fields'] as String?;
    if (raw == null) return;
    final allowed = letterFieldKeys[type] ?? const [];
    final f = (jsonDecode(raw) as Map).cast<String, String>()..removeWhere((k, _) => !allowed.contains(k));
    values['fields'] = f.isEmpty ? null : jsonEncode(f);
  }

  /// Checks [raw] (the writer's number, or null for the suggested one).
  /// Returns an error, or the number to use.
  (Response?, String) numberFor(Object? raw, {required bool allowDuplicate, int? exceptId}) {
    final String number;
    if (raw == null || (raw is String && raw.trim().isEmpty)) {
      number = '${nextLetterNumber(appDb)}';
    } else {
      final text = '$raw'.trim();
      if (!RegExp(r'^[0-9]{1,9}$').hasMatch(text)) {
        return (badRequest('The number must be digits only', code: 'letter_number_invalid'), '');
      }
      number = '${int.parse(text)}';
    }
    if (!allowDuplicate) {
      final used = db.select('''
        SELECT letter_type, COALESCE(patient_name, correspondent) AS who FROM letters
        WHERE direction = 'outgoing' AND number = ? AND id != ? ORDER BY id DESC LIMIT 1;
      ''', [number, exceptId ?? -1]);
      if (used.isNotEmpty) {
        // 1.13.0: say which letter has it (its type and patient).
        return (
          apiError(409, 'letter_number_taken', 'Letter number $number is already used',
              {'number': number, 'type': used.first['letter_type'], 'who': used.first['who']}),
          number
        );
      }
    }
    return (null, number);
  }

  /// Gives outgoing letter [id] its [number] and moves the series on.
  void issueOutgoing(Map<String, Object?> l, String number, AppUser user) {
    db.execute('''
      UPDATE letters SET status = 'issued', number = ?, issued_by = ?, issued_at = datetime('now'),
        letter_date = COALESCE(letter_date, ?), updated_at = datetime('now') WHERE id = ?;
    ''', [number, user.username, DateTime.now().toIso8601String().substring(0, 10), l['id']]);
    final n = int.parse(number);
    if (n >= nextLetterNumber(appDb)) appDb.putSetting(letterNextNumberKey, '${n + 1}');
    history(l['id'] as int, 'issued', user.username, number);
    if (l['pid'] != null) {
      db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
          [l['pid'], 'Letter issued', '$number · ${l['subject']}', user.username]);
      notifyRoles(db, 'paper_ready', actor: user.username, pid: l['pid'] as String,
          params: {'number': number, 'letter': l['id'], 'subject': l['subject']});
    }
    if (l['reply_to_id'] != null) history(l['reply_to_id'] as int, 'answered', user.username, number);
  }

  Response? missing(Map<String, Object?> values, List<String> required) {
    for (final key in required) {
      final v = values[columns[key]];
      if (v == null || (v is String && v.isEmpty)) {
        return badRequest('$key is required', code: 'letter_field_required', params: {'field': key});
      }
    }
    return null;
  }

  router.get('/', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final q = request.url.queryParameters;
    final where = <String>[];
    final args = <Object?>[];
    if (q['status'] == 'active') where.add("l.status != 'cancelled'");
    for (final (param, column, allowed) in [
      ('direction', 'l.direction', const ['incoming', 'outgoing']),
      if (q['status'] != 'active') ('status', 'l.status', const ['draft', 'issued', 'cancelled']),
      ('letterType', 'l.letter_type', AppDatabase.letterTypes),
    ]) {
      final v = q[param];
      if (v == null || v.isEmpty) continue;
      if (!allowed.contains(v)) return badRequest('Invalid $param', code: 'invalid_input');
      where.add('$column = ?');
      args.add(v);
    }
    if (q['pid']?.isNotEmpty ?? false) {
      where.add('l.pid = ?');
      args.add(q['pid']);
    }
    if (q['unanswered'] == 'true') {
      where.add("l.direction = 'incoming' AND l.status = 'issued' AND NOT EXISTS "
          "(SELECT 1 FROM letters r WHERE r.reply_to_id = l.id AND r.status = 'issued')");
    }
    for (final (param, op) in [('from', '>='), ('to', '<')]) {
      final v = q[param];
      if (v == null || v.isEmpty) continue;
      final t = DateTime.tryParse(v);
      if (t == null) return badRequest('$param is not a valid date', code: 'invalid_date');
      where.add('COALESCE(l.issued_at, l.created_at) $op ?');
      args.add(sqliteUtc(t));
    }
    final text = q['q']?.trim() ?? '';
    if (text.isNotEmpty) {
      // 1.13.0: one search over the number, recipient, subject, text,
      // writer and every field of the letter.
      final cols = ['l.number', 'l.subject', 'l.correspondent', 'l.their_reference', 'p.p_name', 'l.pid',
          'l.patient_name', 'l.writer_name', 'l.body', 'l.fields'];
      final norm = normalizeArabic(text);
      where.add('(${cols.map((c) => "norm_ar($c) LIKE ? ESCAPE '\\'").join(' OR ')})');
      final like = '%${norm.replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_')}%';
      args.addAll(List.filled(cols.length, like));
    }
    final page = (int.tryParse(q['page'] ?? '') ?? 1).clamp(1, 1000000);
    final pageSize = (int.tryParse(q['pageSize'] ?? '') ?? 50).clamp(1, 200);
    final filter = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final total = db
        .select('SELECT COUNT(*) AS n FROM letters l LEFT JOIN patients p ON p.pid = l.pid $filter;', args)
        .first['n'];
    final rows = db.select(
        '$select $filter ORDER BY COALESCE(l.issued_at, l.created_at) DESC, l.id DESC LIMIT ? OFFSET ?;',
        [...args, pageSize, (page - 1) * pageSize]);
    return Response.ok(
        jsonEncode({'items': rows.map(toJson).toList(), 'total': total, 'page': page, 'pageSize': pageSize}),
        headers: _json);
  });

  // The archive's counts (1.13.0): saved outgoing letters in all, today,
  // this month, and per type. 1.17.0, the letters program's dashboard:
  // this week (from Saturday), last month, the last 12 months, this
  // month's types and writers, the busiest recipients, the incoming
  // letters still unanswered and the drafts.
  router.get('/stats', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final month = DateTime(now.year, now.month);
    final lastMonth = DateTime(now.year, now.month - 1);
    final week = today.subtract(Duration(days: (now.weekday + 1) % 7)); // the week starts on Saturday
    const issued = "direction = 'outgoing' AND status = 'issued'";
    int count(String extra, [List<Object?> args = const []]) =>
        db.select('SELECT COUNT(*) AS n FROM letters WHERE $issued $extra;', args).first['n'] as int;
    List<Map<String, Object?>> top(String column, {String extra = '', List<Object?> args = const [], int limit = 6}) => [
          for (final r in db.select('''
            SELECT $column AS name, COUNT(*) AS n FROM letters
            WHERE $issued AND COALESCE($column, '') != '' $extra GROUP BY $column ORDER BY n DESC, name LIMIT $limit;
          ''', args))
            {'name': r['name'], 'count': r['n']},
        ];
    final months = [
      for (var i = 11; i >= 0; i--)
        () {
          final from = DateTime(now.year, now.month - i);
          final to = DateTime(now.year, now.month - i + 1);
          return {
            'month': '${from.year}-${'${from.month}'.padLeft(2, '0')}',
            'count': count('AND issued_at >= ? AND issued_at < ?', [sqliteUtc(from), sqliteUtc(to)]),
          };
        }(),
    ];
    return Response.ok(
        jsonEncode({
          'all': count(''),
          'today': count('AND issued_at >= ? AND issued_at < ?', [sqliteUtc(today), sqliteUtc(today.add(const Duration(days: 1)))]),
          'week': count('AND issued_at >= ?', [sqliteUtc(week)]),
          'month': count('AND issued_at >= ?', [sqliteUtc(month)]),
          'lastMonth': count('AND issued_at >= ? AND issued_at < ?', [sqliteUtc(lastMonth), sqliteUtc(month)]),
          'byType': {for (final t in AppDatabase.letterTypes) t: count('AND letter_type = ?', [t])},
          'byTypeMonth': {
            for (final t in AppDatabase.letterTypes) t: count('AND letter_type = ? AND issued_at >= ?', [t, sqliteUtc(month)])
          },
          'months': months,
          'topCorrespondents': top('correspondent'),
          'byWriter': top('COALESCE(writer_name, created_by)', extra: 'AND issued_at >= ?', args: [sqliteUtc(month)], limit: 8),
          'unanswered': db.select('''
            SELECT COUNT(*) AS n FROM letters l WHERE l.direction = 'incoming' AND l.status = 'issued' AND NOT EXISTS
              (SELECT 1 FROM letters r WHERE r.reply_to_id = l.id AND r.status = 'issued');
          ''').first['n'],
          'drafts': db.select("SELECT COUNT(*) AS n FROM letters WHERE status = 'draft';").first['n'],
        }),
        headers: _json);
  });

  // Admin: the backup of the hospital's "official letters" program.
  router.post('/import-html', (Request request) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final body = jsonDecode(await request.readAsString());
    if (body is! Map || body['data'] is! Map) return badRequest('Send { data, dryRun }', code: 'invalid_input');
    final data = (body['data'] as Map).cast<String, dynamic>();
    if (data['docs'] is! List) {
      return badRequest('This file is not an official letters backup', code: 'letters_import_invalid');
    }
    return Response.ok(
        jsonEncode(importHtmlLetters(appDb, data,
            username: user.username, dryRun: body['dryRun'] != false, withSettings: body['settings'] == true)),
        headers: _json);
  });

  router.get('/next-number', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode({'next': nextLetterNumber(appDb)}), headers: _json);
  });

  // Admin sets where the outgoing number series continues.
  router.put('/next-number', (Request request) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final body = jsonDecode(await request.readAsString()) as Map;
    final next = body['next'];
    if (next is! int || next < 1 || next > 999999999) {
      return badRequest('The next number must be a whole number from 1', code: 'letter_number_invalid');
    }
    appDb.putSetting(letterNextNumberKey, '$next');
    return Response.ok(jsonEncode({'next': next}), headers: _json);
  });

  // The medical report a صحة صدور letter confirms, to fill in its date
  // and patient. Only issued outgoing medical reports; the newest if the
  // number was used twice.
  router.get('/by-number/<n>', (Request request, String n) {
    final denied = allow(request);
    if (denied != null) return denied;
    final rows = db.select('''
      $select WHERE l.direction = 'outgoing' AND l.status = 'issued' AND l.number = ?
        AND l.letter_type = 'medical_report'
      ORDER BY l.issued_at DESC, l.id DESC LIMIT 1;
    ''', [n.trim()]);
    if (rows.isEmpty) return notFound('Letter not found', code: 'letter_not_found');
    final r = rows.first;
    return Response.ok(
        jsonEncode({
          'id': r['id'],
          'number': r['number'],
          'letterDate': r['letter_date'],
          'patientName': r['patient_name'] ?? r['p_name'],
          'patientSex': fieldsOf(r)?['patientSex'],
        }),
        headers: _json);
  });

  router.get('/suggestions', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final field = request.url.queryParameters['field'] ?? '';
    final expr = letterSuggestionFields[field];
    if (expr == null) return badRequest('Unknown field', code: 'invalid_input');
    final values = <String>[
      for (final r in db.select('''
        SELECT v, COUNT(*) AS n FROM (SELECT TRIM($expr) AS v FROM letters WHERE direction = 'outgoing')
        WHERE v IS NOT NULL AND v != '' GROUP BY v ORDER BY n DESC, v LIMIT 100;
      '''))
        r['v'] as String,
    ];
    // Doctors also come from the hospital's doctor list.
    if (field == 'doctor') {
      for (final r in db.select('SELECT name FROM doctors WHERE active = 1 ORDER BY name;')) {
        final name = r['name'] as String;
        if (!values.contains(name)) values.add(name);
      }
    }
    return Response.ok(jsonEncode(values), headers: _json);
  });

  // ------------------------------------------------ text templates (1.17.0)
  // Ready texts the writers share (القوالب الجاهزة): a name, a subject and
  // the text, inserted into a letter with one tap.
  db.execute('''
    CREATE TABLE IF NOT EXISTS letter_text_templates (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      subject TEXT,
      body TEXT NOT NULL,
      created_by TEXT,
      created_at TEXT NOT NULL DEFAULT (datetime('now'))
    );
  ''');
  if (appDb.setting('letter_templates_seeded') == null) {
    for (final (name, subject, body) in defaultLetterTemplates) {
      db.execute('INSERT INTO letter_text_templates (name, subject, body) VALUES (?, ?, ?);', [name, subject, body]);
    }
    appDb.putSetting('letter_templates_seeded', '1');
  }

  Map<String, dynamic> templateJson(Row r) =>
      {'id': r['id'], 'name': r['name'], 'subject': r['subject'], 'body': r['body'], 'createdBy': r['created_by']};

  router.get('/templates', (Request request) {
    final denied = allow(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM letter_text_templates ORDER BY name COLLATE NOCASE, id;');
    return Response.ok(jsonEncode([for (final r in rows) templateJson(r)]), headers: _json);
  });

  router.post('/templates', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString()) as Map;
    final name = '${body['name'] ?? ''}'.trim();
    final text = '${body['body'] ?? ''}'.trim();
    if (name.isEmpty || name.length > 100) return badRequest('Name must be 1–100 characters', code: 'name_required');
    if (text.isEmpty || text.length > 20000) {
      return badRequest('body is required', code: 'letter_field_required', params: {'field': 'body'});
    }
    final subject = '${body['subject'] ?? ''}'.trim();
    db.execute('INSERT INTO letter_text_templates (name, subject, body, created_by) VALUES (?, ?, ?, ?);',
        [name, subject.isEmpty ? null : subject, text, userOf(request)!.username]);
    final row = db.select('SELECT * FROM letter_text_templates WHERE id = ?;', [db.lastInsertRowId]).first;
    return Response(201, body: jsonEncode(templateJson(row)), headers: _json);
  });

  router.delete('/templates/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    db.execute('DELETE FROM letter_text_templates WHERE id = ?;', [int.tryParse(id)]);
    return Response.ok(jsonEncode({'deleted': db.updatedRows}), headers: _json);
  });

  router.post('/import', (Request request) async {
    final user = userOf(request);
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final body = jsonDecode(await request.readAsString());
    if (body is! Map || body['data'] is! Map) return badRequest('Send { data, dryRun }', code: 'invalid_input');
    final result = importAccessLetters(appDb, (body['data'] as Map).cast<String, dynamic>(),
        username: user.username, dryRun: body['dryRun'] != false);
    return Response.ok(jsonEncode(result), headers: _json);
  });

  router.get('/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final l = find(id);
    if (l == null) return notFound('Letter not found', code: 'letter_not_found');
    return detail(l['id'] as int);
  });

  router.post('/', (Request request) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final body = jsonDecode(await request.readAsString()) as Map;
    final direction = body['direction'];
    if (direction != 'incoming' && direction != 'outgoing') {
      return badRequest('direction must be incoming or outgoing', code: 'invalid_input');
    }
    final (error, values) = readFields(body, user);
    if (error != null) return error;
    if (direction == 'incoming') {
      values.remove('letter_type');
      values.remove('fields');
    } else {
      keepTypeFields(values, (values['letter_type'] as String?) ?? 'free');
      values['writer_name'] = user.username;
    }
    final issueNow = direction == 'outgoing' && body['issue'] == true;
    String? number;
    if (issueNow) {
      final required = missing(values, ['correspondent', 'subject', 'body']);
      if (required != null) return required;
      final (numberError, n) = numberFor(body['number'], allowDuplicate: body['allowDuplicateNumber'] == true);
      if (numberError != null) return numberError;
      number = n;
    }
    if (direction == 'incoming') {
      if (values.containsKey('reply_to_id')) return badRequest('Only outgoing letters answer others', code: 'invalid_input');
      final required = missing(values, ['correspondent', 'subject']);
      if (required != null) return required;
      DateTime? received;
      final raw = body['receivedAt'];
      if (raw != null) {
        received = raw is String ? DateTime.tryParse(raw) : null;
        if (received == null) return badRequest('receivedAt is not a valid date/time', code: 'invalid_date');
      }
      values['received_at'] = sqliteUtc(received ?? DateTime.now());
    }
    final id = inTransaction(db, () {
      final cols = ['direction', 'created_by', ...values.keys];
      db.execute(
          'INSERT INTO letters (${cols.join(', ')}) VALUES (${List.filled(cols.length, '?').join(', ')});',
          [direction, user.username, ...values.values]);
      final id = db.lastInsertRowId;
      history(id, 'created', user.username);
      if (direction == 'incoming') {
        // Registering a received letter gives it its number straight away.
        final number = nextNumber('IN');
        db.execute(
            "UPDATE letters SET status = 'issued', number = ?, issued_by = ?, issued_at = datetime('now') WHERE id = ?;",
            [number, user.username, id]);
        history(id, 'registered', user.username, number);
      }
      if (number != null) issueOutgoing(find(id)!, number, user);
      return id;
    });
    return detail(id, status: 201);
  });

  router.put('/<id>', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final body = jsonDecode(await request.readAsString()) as Map;
    final l = find(id);
    if (l == null) return notFound('Letter not found', code: 'letter_not_found');
    final issued = l['status'] == 'issued';
    // Issued outgoing letters can be edited and printed again, like in the
    // old Access program: the number stays, the old text is kept. Received
    // letters and cancelled ones can't.
    if (l['status'] == 'cancelled' || (issued && l['direction'] != 'outgoing')) {
      return badRequest('This letter can no longer be changed', code: 'letter_not_draft');
    }
    if (!issued && !ownsOrAdmin(user, l['created_by'])) return forbidden();
    final (error, values) = readFields(body, user);
    if (error != null) return error;
    keepTypeFields(values, (values['letter_type'] ?? l['letter_type']) as String);
    if (issued) {
      for (final key in ['correspondent', 'subject', 'body']) {
        if (values.containsKey(key) && values[key] == null) {
          return badRequest('$key is required', code: 'letter_field_required', params: {'field': key});
        }
      }
    }
    final changed = {
      for (final MapEntry(:key, :value) in values.entries)
        if (l[key] != value) key: value,
    };
    if (changed.isEmpty) return detail(l['id'] as int);
    inTransaction(db, () {
      if (issued) {
        db.execute('INSERT INTO letter_versions (letter_id, edited_by, old_values) VALUES (?, ?, ?);', [
          l['id'],
          user.username,
          jsonEncode({for (final c in changed.keys) c: l[c]}),
        ]);
      }
      db.execute(
          "UPDATE letters SET ${changed.keys.map((c) => '$c = ?').join(', ')}, updated_at = datetime('now') WHERE id = ?;",
          [...changed.values, l['id']]);
      history(l['id'] as int, 'edited', user.username, issued ? l['number'] as String? : null);
    });
    return detail(l['id'] as int);
  });

  router.post('/<id>/issue', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final raw = await request.readAsString();
    final body = raw.trim().isEmpty ? const {} : jsonDecode(raw) as Map;
    final l = find(id);
    if (l == null) return notFound('Letter not found', code: 'letter_not_found');
    if (l['status'] != 'draft') return badRequest('Already issued', code: 'letter_not_draft');
    if (!ownsOrAdmin(user, l['created_by'])) return forbidden();
    final values = {
      for (final c in ['correspondent', 'subject', 'body']) c: l[c],
    };
    final required = missing(values, ['correspondent', 'subject', 'body']);
    if (required != null) return required;
    final (numberError, number) =
        numberFor(body['number'], allowDuplicate: body['allowDuplicateNumber'] == true, exceptId: l['id'] as int);
    if (numberError != null) return numberError;
    inTransaction(db, () => issueOutgoing(l, number, user));
    return detail(l['id'] as int);
  });

  router.post('/<id>/cancel', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final body = jsonDecode(await request.readAsString()) as Map;
    final l = find(id);
    if (l == null) return notFound('Letter not found', code: 'letter_not_found');
    if (l['status'] != 'issued') return badRequest('Only issued letters can be cancelled', code: 'letter_not_issued');
    if (!ownsOrAdmin(user, l['issued_by'])) return forbidden();
    final reason = (body['reason'] as String? ?? '').trim();
    if (reason.isEmpty) return badRequest('A reason is required', code: 'reason_required');
    if (reason.length > 500) return badRequest('Reason is too long', code: 'invalid_input');
    inTransaction(db, () {
      db.execute('''
        UPDATE letters SET status = 'cancelled', cancelled_by = ?, cancelled_at = datetime('now'),
          cancel_reason = ?, updated_at = datetime('now') WHERE id = ?;
      ''', [user.username, reason, l['id']]);
      history(l['id'] as int, 'cancelled', user.username, reason);
    });
    return detail(l['id'] as int);
  });

  // 1.27.0: a cancelled letter back as issued, with its number (no other
  // letter can have taken it: numbers stay used while cancelled).
  router.post('/<id>/restore', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final l = find(id);
    if (l == null) return notFound('Letter not found', code: 'letter_not_found');
    if (l['status'] != 'cancelled') return badRequest('Only cancelled letters can be restored', code: 'letter_not_cancelled');
    if (!ownsOrAdmin(user, l['cancelled_by']) && !ownsOrAdmin(user, l['issued_by'])) return forbidden();
    inTransaction(db, () {
      db.execute('''
        UPDATE letters SET status = 'issued', cancelled_by = NULL, cancelled_at = NULL,
          cancel_reason = NULL, updated_at = datetime('now') WHERE id = ?;
      ''', [l['id']]);
      history(l['id'] as int, 'restored', user.username, l['cancel_reason'] as String?);
    });
    return detail(l['id'] as int);
  });

  router.post('/<id>/printed', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final l = find(id);
    if (l == null) return notFound('Letter not found', code: 'letter_not_found');
    history(l['id'] as int, 'printed', userOf(request)!.username);
    return Response.ok('{"ok":true}', headers: _json);
  });

  router.delete('/<id>', (Request request, String id) {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final l = find(id);
    if (l == null) return notFound('Letter not found', code: 'letter_not_found');
    if (l['status'] != 'draft') {
      return badRequest('Issued letters are never deleted — cancel it instead', code: 'letter_not_draft');
    }
    if (!ownsOrAdmin(user, l['created_by'])) return forbidden();
    inTransaction(db, () {
      history(l['id'] as int, 'deleted', user.username);
      db.execute('DELETE FROM letter_attachments WHERE letter_id = ?;', [l['id']]);
      db.execute("DELETE FROM letters WHERE id = ? AND status = 'draft';", [l['id']]);
    });
    // The files of a deleted draft stay on disk (and in backups); nothing
    // refers to them any more.
    return Response.ok('{"ok":true}', headers: _json);
  });

  // ---------------------------------------------------------- attachments

  router.post('/<id>/attachments', (Request request, String id) async {
    final denied = allow(request);
    if (denied != null) return denied;
    final user = userOf(request)!;
    final l = find(id);
    if (l == null) return notFound('Letter not found', code: 'letter_not_found');
    // Scans can be added to a received letter at any time (until it is
    // cancelled), and to an outgoing letter while it is a draft.
    final open = l['status'] != 'cancelled' && (l['direction'] == 'incoming' || l['status'] == 'draft');
    if (!open) return badRequest('Attachments can no longer be added to this letter', code: 'letter_not_draft');
    if (l['direction'] == 'outgoing' && !ownsOrAdmin(user, l['created_by'])) return forbidden();

    final declared = int.tryParse(request.headers['content-length'] ?? '');
    if (declared != null && declared > maxAttachmentBytes) {
      return apiError(413, 'file_too_large', 'Files must be 10 MB or smaller', {'mb': 10});
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request.read()) {
      builder.add(chunk);
      if (builder.length > maxAttachmentBytes) {
        return apiError(413, 'file_too_large', 'Files must be 10 MB or smaller', {'mb': 10});
      }
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) return badRequest('The file is empty', code: 'file_type_invalid');
    final mime = sniffFileType(bytes);
    if (mime == null) return badRequest('Only PDF, JPG and PNG files are accepted', code: 'file_type_invalid');
    final ext = _extensions[mime]!;
    final name = safeFileName(Uri.decodeComponent(request.headers['x-file-name'] ?? ''), ext);
    final stored = '${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(1 << 30)}.$ext';
    final file = File(appDb.dataPath(['files', 'letters', '${l['id']}', stored]));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
    try {
      inTransaction(db, () {
        db.execute('''
          INSERT INTO letter_attachments (letter_id, file_name, stored_name, mime, size, sha256, uploaded_by)
          VALUES (?, ?, ?, ?, ?, ?, ?);
        ''', [l['id'], name, stored, mime, bytes.length, sha256.convert(bytes).toString(), user.username]);
        history(l['id'] as int, 'attached', user.username, name);
      });
    } catch (_) {
      file.deleteSync();
      rethrow;
    }
    return detail(l['id'] as int, status: 201);
  });

  router.get('/<id>/attachments/<att>', (Request request, String id, String att) {
    final denied = allow(request);
    if (denied != null) return denied;
    final rows = db.select('SELECT * FROM letter_attachments WHERE id = ? AND letter_id = ?;',
        [int.tryParse(att), int.tryParse(id)]);
    if (rows.isEmpty) return notFound('File not found', code: 'not_found');
    final a = rows.first;
    final file = File(appDb.dataPath(['files', 'letters', '${a['letter_id']}', a['stored_name'] as String]));
    if (!file.existsSync()) return notFound('The file is missing on the server', code: 'not_found');
    history(a['letter_id'] as int, 'downloaded', userOf(request)!.username, a['file_name'] as String);
    final ascii = (a['file_name'] as String).replaceAll(RegExp(r'[^\x20-\x7E]'), '_');
    return Response.ok(file.readAsBytesSync(), headers: {
      'content-type': a['mime'] as String,
      'content-disposition':
          'attachment; filename="$ascii"; filename*=UTF-8\'\'${Uri.encodeComponent(a['file_name'] as String)}',
      'x-content-type-options': 'nosniff',
      'cache-control': 'no-store',
    });
  });

  return router;
}
