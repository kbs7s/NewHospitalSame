import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';

/// Blood bank rules (1.11.0), as in the hospital's "Blood Bank Manager":
/// bags arrive ready for use, are checked daily, crossmatched for a
/// patient (red cells and whole blood) and issued, or discarded.

const bloodGroups = ['O+', 'O-', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-'];
const bloodComponents = ['RBC', 'WB', 'FFP', 'PLT', 'CRYO'];

/// Red cell products are crossmatched before they are issued.
const needsCrossmatch = ['RBC', 'WB'];
const discardReasons = ['expired', 'inspection', 'damaged', 'returned', 'other'];
const checkResults = ['ok', 'hemolysis', 'clots', 'leak', 'color', 'label'];
const crossmatchMethods = ['gel', 'ahg', 'saline'];

/// ABO/Rh compatibility. Red cells: the donor cells must lack antigens
/// the patient has antibodies against; whole blood: the same ABO too.
/// Plasma and cryo: the reverse. Platelets: never blocked (the same
/// group is preferred).
bool bloodCompatible(String component, String bagGroup, String patientGroup) {
  String abo(String g) => g.substring(0, g.length - 1);
  String rh(String g) => g.substring(g.length - 1);
  if (component == 'RBC' || component == 'WB') {
    const ok = {
      'O': ['O'],
      'A': ['A', 'O'],
      'B': ['B', 'O'],
      'AB': ['AB', 'A', 'B', 'O'],
    };
    if (component == 'WB' && abo(bagGroup) != abo(patientGroup)) return false;
    return ok[abo(patientGroup)]!.contains(abo(bagGroup)) && (rh(patientGroup) == '+' || rh(bagGroup) == '-');
  }
  if (component == 'FFP' || component == 'CRYO') {
    const ok = {
      'O': ['O', 'A', 'B', 'AB'],
      'A': ['A', 'AB'],
      'B': ['B', 'AB'],
      'AB': ['AB'],
    };
    return ok[abo(patientGroup)]!.contains(abo(bagGroup));
  }
  return true;
}

/// The blood bank's settings, with the defaults of the original app.
class BloodSettings {
  final Map<String, int> shelfDays;
  final Map<String, int> warnDays;
  final Map<String, Map<String, int>> minStock;
  final double fridgeMin, fridgeMax, freezerMax;
  final int xmValidHours;

  const BloodSettings({
    required this.shelfDays,
    required this.warnDays,
    required this.minStock,
    this.fridgeMin = 2,
    this.fridgeMax = 6,
    this.freezerMax = -18,
    this.xmValidHours = 72,
  });

  static const defaults = BloodSettings(
    shelfDays: {'RBC': 42, 'WB': 35, 'FFP': 365, 'PLT': 5, 'CRYO': 365},
    warnDays: {'RBC': 3, 'WB': 3, 'FFP': 14, 'PLT': 1, 'CRYO': 14},
    minStock: {
      'RBC': {'O+': 6, 'O-': 2, 'A+': 4, 'A-': 1, 'B+': 4, 'B-': 1, 'AB+': 2, 'AB-': 0},
      'WB': {},
      'FFP': {},
      'PLT': {},
      'CRYO': {},
    },
  );

  int minFor(String component, String group) => minStock[component]?[group] ?? 0;

  Map<String, dynamic> toJson() => {
        'shelfDays': shelfDays,
        'warnDays': warnDays,
        'minStock': {for (final c in bloodComponents) c: {for (final g in bloodGroups) g: minFor(c, g)}},
        'fridgeMin': fridgeMin,
        'fridgeMax': fridgeMax,
        'freezerMax': freezerMax,
        'xmValidHours': xmValidHours,
      };

  factory BloodSettings.fromJson(Map j) {
    final d = defaults;
    Map<String, int> per(Object? v, Map<String, int> fallback) => {
          for (final c in bloodComponents) c: (v is Map && v[c] is num) ? (v[c] as num).toInt() : fallback[c]!,
        };
    final min = j['minStock'] is Map ? j['minStock'] as Map : const {};
    return BloodSettings(
      shelfDays: per(j['shelfDays'], d.shelfDays),
      warnDays: per(j['warnDays'], d.warnDays),
      minStock: {
        for (final c in bloodComponents)
          c: {
            for (final g in bloodGroups)
              g: (min[c] is Map && (min[c] as Map)[g] is num) ? ((min[c] as Map)[g] as num).toInt() : d.minFor(c, g),
          }
      },
      fridgeMin: (j['fridgeMin'] as num?)?.toDouble() ?? d.fridgeMin,
      fridgeMax: (j['fridgeMax'] as num?)?.toDouble() ?? d.fridgeMax,
      freezerMax: (j['freezerMax'] as num?)?.toDouble() ?? d.freezerMax,
      xmValidHours: (j['xmValidHours'] as num?)?.toInt() ?? d.xmValidHours,
    );
  }
}

const bloodSettingsKey = 'blood_settings';

BloodSettings bloodSettings(Database db) {
  final v = db.select('SELECT value FROM app_settings WHERE key = ?;', [bloodSettingsKey]).firstOrNull?['value'];
  if (v == null) return BloodSettings.defaults;
  try {
    return BloodSettings.fromJson(jsonDecode(v as String) as Map);
  } catch (_) {
    return BloodSettings.defaults;
  }
}

void saveBloodSettings(Database db, BloodSettings s) => db.execute(
    'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
    [bloodSettingsKey, jsonEncode(s.toJson())]);

/// The server PC's local date, as YYYY-MM-DD.
String localDay([DateTime? t]) {
  final d = (t ?? DateTime.now()).toLocal();
  return '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
}

/// Whole days from today to [expiry] (negative = expired).
int daysLeft(String expiry) {
  final e = DateTime.tryParse(expiry);
  if (e == null) return -9999;
  final n = DateTime.now();
  return DateTime(e.year, e.month, e.day).difference(DateTime(n.year, n.month, n.day)).inDays;
}

bool inStock(Row u) => u['status'] == 'available' || u['status'] == 'reserved';

/// In stock, not held, not expired and not flagged by the daily check.
bool usable(Row u) => u['status'] == 'available' && u['flag_reason'] == null && daysLeft(u['expiry'] as String) >= 0;

/// The state shown: the stored status, or expired / flagged for a bag
/// still in stock.
String unitState(Row u) {
  if (!inStock(u)) return u['status'] as String;
  if (daysLeft(u['expiry'] as String) < 0) return 'expired';
  if (u['flag_reason'] != null) return 'flagged';
  return u['status'] as String;
}

/// ok / edge (at the minimum) / low / empty / none (no minimum, none in stock).
String stockLevel(int n, int min) {
  if (min == 0) return n > 0 ? 'ok' : 'none';
  if (n == 0) return 'empty';
  return n < min ? 'low' : (n == min ? 'edge' : 'ok');
}

/// Usable bags by component and group.
Map<String, Map<String, int>> usableCounts(Database db) {
  final out = {for (final c in bloodComponents) c: {for (final g in bloodGroups) g: 0}};
  for (final u in db.select("SELECT * FROM blood_units WHERE status = 'available';")) {
    if (usable(u)) out[u['component']]![u['blood_group'] as String] = out[u['component']]![u['blood_group']]! + 1;
  }
  return out;
}

/// Today's daily check, if done.
Row? todaysCheck(Database db) =>
    db.select('SELECT * FROM blood_checks WHERE day = ? ORDER BY id DESC LIMIT 1;', [localDay()]).firstOrNull;

/// What needs attention, most urgent first, as codes and values for the
/// app to word: no check today, temperatures out of range, expired or
/// failed-check bags, bags expiring soon, stock under the minimum, and
/// crossmatches held longer than the valid hours.
List<Map<String, dynamic>> bloodAlerts(Database db) {
  final s = bloodSettings(db);
  final out = <Map<String, dynamic>>[];
  if (todaysCheck(db) == null) out.add({'kind': 'bad', 'alert': 'no_check'});
  final last = db.select('SELECT * FROM blood_checks ORDER BY id DESC LIMIT 1;').firstOrNull;
  if (last != null) {
    final f = (last['fridge'] as num?)?.toDouble();
    final z = (last['freezer'] as num?)?.toDouble();
    if (f != null && (f < s.fridgeMin || f > s.fridgeMax)) {
      out.add({'kind': 'bad', 'alert': 'temp_fridge', 'value': f, 'min': s.fridgeMin, 'max': s.fridgeMax});
    }
    if (z != null && z > s.freezerMax) out.add({'kind': 'bad', 'alert': 'temp_freezer', 'value': z, 'max': s.freezerMax});
  }
  for (final u in db.select("SELECT * FROM blood_units WHERE status IN ('available', 'reserved') ORDER BY expiry, id;")) {
    final left = daysLeft(u['expiry'] as String);
    final v = {'unitNo': u['unit_no'], 'component': u['component'], 'group': u['blood_group']};
    if (left < 0) {
      out.add({'kind': 'bad', 'alert': 'expired', ...v, 'date': u['expiry']});
    } else if (u['flag_reason'] != null) {
      out.add({'kind': 'bad', 'alert': 'flagged', ...v, 'reason': u['flag_reason']});
    } else if (left <= (s.warnDays[u['component']] ?? 0)) {
      out.add({'kind': 'warn', 'alert': 'soon', ...v, 'days': left});
    }
  }
  final counts = usableCounts(db);
  for (final c in bloodComponents) {
    final low = [
      for (final g in bloodGroups)
        if (s.minFor(c, g) > 0 && counts[c]![g]! < s.minFor(c, g)) {'group': g, 'n': counts[c]![g], 'min': s.minFor(c, g)}
    ];
    if (low.isNotEmpty) out.add({'kind': 'warn', 'alert': 'low', 'component': c, 'groups': low});
  }
  for (final x in db.select('''
    SELECT x.*, u.unit_no, p.p_name FROM blood_crossmatches x JOIN blood_units u ON u.id = x.unit_id
    LEFT JOIN patients p ON p.pid = x.pid WHERE x.status = 'reserved';
  ''')) {
    final at = DateTime.tryParse('${(x['done_at'] as String).replaceFirst(' ', 'T')}Z');
    final h = at == null ? 0 : DateTime.now().toUtc().difference(at).inHours;
    if (h >= s.xmValidHours) {
      out.add({'kind': 'warn', 'alert': 'xm_old', 'unitNo': x['unit_no'], 'patient': x['p_name'] ?? x['patient_name'], 'hours': h});
    }
  }
  const order = {'bad': 0, 'warn': 1, 'info': 2};
  out.sort((a, b) => order[a['kind']]!.compareTo(order[b['kind']]!));
  return out;
}
