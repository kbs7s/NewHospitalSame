import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';

/// Health insurance (الضمان الصحي, 1.13.0): a port of the hospital's
/// "برنامج الضمان". One case (قيد ضمان) per insured operation: the
/// total, the directorate's share (dirPct %, 85 by default) and what the
/// patient pays, plus the lab + planning fee. The money rules below are
/// the program's own, kept exactly so old and new figures agree.

/// A case's status, as the program writes it.
const insStatuses = ['تم الرفع', 'تم الموافقة', 'ملغاة'];
const insCancelled = 'ملغاة';
const insApproved = 'تم الموافقة';

/// Arabic and Persian digits (and the Arabic decimal mark) to ASCII.
String insDigits(Object? s) {
  final b = StringBuffer();
  for (final r in '${s ?? ''}'.runes) {
    if (r >= 0x660 && r <= 0x669) {
      b.writeCharCode(0x30 + r - 0x660);
    } else if (r >= 0x6F0 && r <= 0x6F9) {
      b.writeCharCode(0x30 + r - 0x6F0);
    } else if (r == 0x66B) {
      b.write('.');
    } else {
      b.writeCharCode(r);
    }
  }
  return b.toString();
}

/// The program's num(): digits converted, commas dropped, 0 if not a number.
/// Like parseFloat it reads the leading number of the text.
double insNum(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : 0;
  final s = insDigits(v).replaceAll(',', '').trim();
  final m = RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?').firstMatch(s);
  final x = m == null ? null : double.tryParse(m.group(0)!);
  return x == null || !x.isFinite ? 0 : x;
}

/// JavaScript's Math.round (halves go up).
double _jsRound(double x) => (x + 0.5).floorToDouble();

/// The program's shares(): the directorate's share to 2 decimals, the
/// patient pays the rest rounded to a whole number.
({double dir, double patient}) insShares(double total, double pct) {
  final dir = _jsRound(total * pct / 100 * 100) / 100;
  return (dir: dir, patient: _jsRound(total - dir));
}

/// The program's needsReview(): not cancelled, and no total or the two
/// shares don't add up to it (±1.5).
bool insNeedsReview(Map c) {
  if (c['status'] == insCancelled) return false;
  final t = insNum(c['total']);
  return t == 0 || (insNum(c['dirShare']) + insNum(c['patientShare']) - t).abs() > 1.5;
}

/// The program's suggestFix(): the patient's recorded amount may have
/// been typed ×10, ×100 or ×1000 by mistake; if it matches a usual
/// patient percentage, that percentage is kept. With no shares at all,
/// the default percentage is used. null = fix by hand.
/// [why] is {patientPct} or {defaultPct}: the app writes the reason.
Map<String, dynamic>? insSuggestFix(Map c, double defaultDirPct) {
  final t = insNum(c['total']);
  final pa = insNum(c['patientShare']);
  if (t == 0) return null;
  Map<String, dynamic> mk(double dirPct, Map<String, Object> why) {
    final s = insShares(t, dirPct);
    return {'dirPct': dirPct, 'dirShare': s.dir, 'patientShare': s.patient, 'why': why};
  }

  for (var k = 0; k <= 3; k++) {
    for (final pct in const [5, 10, 15, 20, 25, 30, 40, 50]) {
      if ((pa / _pow10(k) - t * pct / 100).abs() <= 1) return mk(100.0 - pct, {'patientPct': pct});
    }
  }
  if (pa == 0 && insNum(c['dirShare']) == 0) return mk(defaultDirPct, {'defaultPct': 100 - defaultDirPct});
  return null;
}

double _pow10(int k) => const [1.0, 10.0, 100.0, 1000.0][k];

/// The program's default WhatsApp message.
const insDefaultWaTemplate = 'مرحباً {المريض}\nتم تسجيلك في الضمان الصحي - {المستشفى}\n\n'
    'قيد ضمان رقم: {القيد}\nالرقم الصحي: {الرقم_الصحي}\nاسم الطبيب: {الطبيب}\nالعملية: {العملية}\n'
    'المبلغ الكلي: {الكلي}\nالمديرية: {المديرية}\nالمريض يدفع: {المريض_يدفع}\nالمختبر + التخطيط: {المختبر}\n\n'
    'التاريخ: {التاريخ}';

class InsSettings {
  /// The hospital name on the receipt; empty = the hospital's Arabic name.
  final String hospital;
  final String receiptTitle;
  final double dirPct;
  final double paperW;
  final double paperH;
  final double fontSize;
  final int copies;
  final String waTemplate;

  const InsSettings({
    this.hospital = '',
    this.receiptTitle = 'وصل تسجيل - الضمان الصحي',
    this.dirPct = 85,
    this.paperW = 150,
    this.paperH = 100,
    this.fontSize = 12,
    this.copies = 1,
    this.waTemplate = insDefaultWaTemplate,
  });

  /// Missing or nonsense values fall back to the defaults, as the
  /// program's settings form does.
  factory InsSettings.fromJson(Map j) {
    double n(String k, double def, double min, double max) {
      final v = insNum(j[k]);
      return v == 0 || v < min || v > max ? def : v;
    }

    final pct = j['dirPct'] == null ? 85.0 : insNum(j['dirPct']);
    return InsSettings(
      hospital: '${j['hospital'] ?? ''}'.trim(),
      receiptTitle: j['receiptTitle'] == null ? 'وصل تسجيل - الضمان الصحي' : '${j['receiptTitle']}'.trim(),
      dirPct: pct < 0 || pct > 100 ? 85 : pct,
      paperW: n('paperW', 150, 50, 300),
      paperH: n('paperH', 100, 50, 300),
      fontSize: n('fontSize', 12, 6, 24),
      copies: insNum(j['copies']).round().clamp(1, 5),
      waTemplate: '${j['waTemplate'] ?? ''}'.trim().isEmpty ? insDefaultWaTemplate : '${j['waTemplate']}',
    );
  }

  Map<String, dynamic> toJson() => {
        'hospital': hospital,
        'receiptTitle': receiptTitle,
        'dirPct': dirPct,
        'paperW': paperW,
        'paperH': paperH,
        'fontSize': fontSize,
        'copies': copies,
        'waTemplate': waTemplate,
      };
}

const insSettingsKey = 'insurance_settings';

InsSettings insSettings(Database db) {
  final v = db.select('SELECT value FROM app_settings WHERE key = ?;', [insSettingsKey]).firstOrNull?['value'];
  if (v == null) return const InsSettings();
  try {
    return InsSettings.fromJson(jsonDecode(v as String) as Map);
  } catch (_) {
    return const InsSettings();
  }
}

void saveInsSettings(Database db, InsSettings s) => db.execute(
    'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
    [insSettingsKey, jsonEncode(s.toJson())]);

/// The next case number: after the highest ever given (deleted cases in
/// the trash included, and a high-water mark so a number is never
/// given twice).
int insNextNumber(Database db) {
  final max = (db.select('SELECT MAX(number) AS n FROM ins_cases;').first['n'] as int?) ?? 0;
  final mark = int.tryParse(
          '${db.select("SELECT value FROM app_settings WHERE key = 'insurance_last_number';").firstOrNull?['value'] ?? ''}') ??
      0;
  return (max > mark ? max : mark) + 1;
}

void insMarkNumber(Database db, int n) => db.execute(
    "INSERT INTO app_settings (key, value) VALUES ('insurance_last_number', ?) "
    "ON CONFLICT(key) DO UPDATE SET value = MAX(CAST(value AS INTEGER), CAST(excluded.value AS INTEGER));",
    ['$n']);
