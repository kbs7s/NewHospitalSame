import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';

/// The Accounts module (1.12.0): a port of the hospital's old Access
/// doctor-cash program ("برنامج توزيع الإيرادات"). Sheet kinds:
///   ops   final bill (فاتورة حساب نهائي), distributed to the staff
///   cath  catheterisation fees (قسطرة)
///   endo  endoscopy fees (ناظور)
///   supp  fracture materials, health insurance (مواد الكسور — الضمان)
const accKinds = ['ops', 'cath', 'endo', 'supp'];

/// The 13 money items of an operation sheet: the Access table's field
/// keys and their default labels.
const opsItems = {
  'AA': 'الطبيب الجراح',
  'B': 'مساعد الجراح',
  'C': 'الطبيب المخدر',
  'D': 'مساعد المخدر',
  'E': 'مسؤول صالة العمليات',
  'F': 'الطبيب المقيم',
  'G': 'طبيب الأطفال',
  'H': 'الردهة',
  'I': 'كسور',
  'II': 'شركة',
  'J': 'الصيدلية',
  'K': 'المستشفى',
  'L': 'مستلزمات طبية',
};

const csDefaultLabels = [
  'أجور الجراح', 'أجور المساعد', 'أجور المخدر', 'أجور الطبيب المقيم', 'أجور ممرض الردهة', 'أجور ممرض المستشفى', //
  'المواد', 'المستشفى', 'أخريات',
];

const defaultMaterials = [
  'سكرين', 'Q Wire', 'سيت تعقيم', 'كلبسات', 'جهاز تثبيت خارجي', 'براغي مع بليتة', 'شيفر', 'لاكشور', 'هرمونك', 'أخريات',
];

num accNum(Object? v) {
  if (v is num) return v;
  final x = num.tryParse('${v ?? ''}'.replaceAll(',', '').trim());
  return x == null || !x.isFinite ? 0 : x;
}

/// The operation sheet's totals, as the Access form MAIN worked them out:
///   T1 everything; T2 without the anaesthetist; CC the hospital's share
///   of the anaesthetist's fee (perc %); T3 = T2 + CC; T4 = C − CC.
Map<String, num> opsCalc(Map amounts, Object? perc) {
  final t1 = opsItems.keys.fold<num>(0, (s, k) => s + accNum(amounts[k]));
  final c = accNum(amounts['C']);
  final cc = c * accNum(perc) / 100;
  return {'T1': t1, 'T2': t1 - c, 'CC': cc, 'T3': t1 - c + cc, 'T4': c - cc};
}

class AccSettings {
  final Map<String, String> opsLabels;
  final List<String> cathLabels;
  final List<String> endoLabels;
  final List<String> materials;
  final num perc;
  const AccSettings(
      {this.opsLabels = opsItems,
      this.cathLabels = csDefaultLabels,
      this.endoLabels = csDefaultLabels,
      this.materials = defaultMaterials,
      this.perc = 1});

  static List<String> _nine(Object? v, List<String> fallback) {
    final l = [for (final x in (v as List? ?? const [])) '$x'.trim()];
    return [for (var i = 0; i < 9; i++) i < l.length && l[i].isNotEmpty ? l[i] : fallback[i]];
  }

  factory AccSettings.fromJson(Map j) => AccSettings(
        opsLabels: {
          for (final k in opsItems.keys)
            k: ('${(j['opsLabels'] as Map?)?[k] ?? ''}'.trim().isEmpty ? opsItems[k]! : '${(j['opsLabels'] as Map)[k]}'.trim())
        },
        cathLabels: _nine(j['cathLabels'], csDefaultLabels),
        endoLabels: _nine(j['endoLabels'], csDefaultLabels),
        materials: j['materials'] is List
            ? [for (final m in j['materials'] as List) if ('$m'.trim().isNotEmpty) '$m'.trim()]
            : defaultMaterials,
        perc: j['perc'] is num ? j['perc'] as num : 1,
      );

  Map<String, dynamic> toJson() =>
      {'opsLabels': opsLabels, 'cathLabels': cathLabels, 'endoLabels': endoLabels, 'materials': materials, 'perc': perc};
}

const accSettingsKey = 'accounts_settings';

AccSettings accSettings(Database db) {
  final v = db.select('SELECT value FROM app_settings WHERE key = ?;', [accSettingsKey]).firstOrNull?['value'];
  if (v == null) return const AccSettings();
  try {
    return AccSettings.fromJson(jsonDecode(v as String) as Map);
  } catch (_) {
    return const AccSettings();
  }
}

void saveAccSettings(Database db, AccSettings s) => db.execute(
    'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
    [accSettingsKey, jsonEncode(s.toJson())]);

/// The sheet's total: T1 for operations, the 9 fees, or the materials.
num sheetTotal(String kind, Map d) => switch (kind) {
      'ops' => opsCalc(d['amounts'] as Map? ?? const {}, d['perc'])['T1']!,
      'supp' => (d['items'] as List? ?? const []).fold<num>(0, (s, it) => s + accNum((it as Map)['price'])),
      _ => (d['amounts'] as List? ?? const []).fold<num>(0, (s, v) => s + accNum(v)),
    };

/// Turns a record of the old program (its backup or its Access data
/// file) into this module's sheet fields, or null when unusable.
Map<String, dynamic>? fromOldRecord(String kind, Map r) {
  final n = accNum(r['id']).toInt();
  String s(Object? v) => v == null ? '' : '$v'.trim();
  if (n <= 0 || s(r['patient']).isEmpty) return null;
  return switch (kind) {
    'ops' => {
        'number': n,
        'date': s(r['date']),
        'tableNo': s(r['tableNo']),
        'patient': s(r['patient']),
        'job': s(r['job']),
        'opName': s(r['opName']),
        'surgeon': s(r['surgeon']),
        'anesth': s(r['anesth']),
        'din': s(r['din']),
        'dout': s(r['dout']),
        'days': accNum(r['days']),
        'amounts': {for (final k in opsItems.keys) k: accNum(r[k])},
        'perc': r['perc'] == null ? 1 : accNum(r['perc']),
      },
    'supp' => {
        'number': n,
        'date': s(r['date']),
        'patient': s(r['patient']),
        'doc': s(r['doc']),
        'mob': s(r['mob']),
        'note': s(r['note']),
        'items': [
          for (final it in (r['items'] as List? ?? const []))
            if (it is Map && (s(it['name']).isNotEmpty || accNum(it['price']) != 0))
              {'name': s(it['name']), 'price': accNum(it['price'])}
        ],
      },
    _ => {
        'number': n,
        'date': s(r['date']),
        'entryDate': s(r['entryDate']),
        'patient': s(r['patient']),
        'diag': s(r['diag']),
        'doc': s(r['doc']),
        'anesth': s(r['anesth']),
        'note': s(r['note']),
        'amounts': [for (var i = 0; i < 9; i++) i < (r['s'] as List? ?? const []).length ? accNum((r['s'] as List)[i]) : 0],
      },
  };
}
