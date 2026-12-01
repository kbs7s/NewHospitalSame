import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import 'sessions.dart' show apiError, breakGlassRead;

/// Admin's switches for what each role may use (1.12.0). Every role has
/// its usual tabs and sections on by default; Admin can turn any of
/// them off for a role (never for Admin). Most switches are enforced
/// here, on the server, by the API paths they cover: a role with a
/// switch off gets 403 `feature_off` there and the app hides the tab.
/// [appOnly] switches have no API of their own (e.g. CSV export, which
/// the app makes from data it already shows): the app hides them.
///
/// Who edits patient information, rooms, the clinical text, money and
/// letters (the 1.10 rules, utils/edit_rules.dart) is not switchable.
class Feature {
  final String key;
  final List<String> roles;
  final List<String> paths;

  /// null = every method; otherwise only these (e.g. only writes).
  final List<String>? methods;
  final bool appOnly;
  const Feature(this.key, this.roles, {this.paths = const [], this.methods, this.appOnly = false});
}

const _writes = ['POST', 'PUT', 'PATCH', 'DELETE'];

const features = [
  Feature('patient_list', ['Reception', 'Doctor', 'ResidentDoctor', 'Nurse', 'RoomManager', 'Radiology', 'Billing'],
      paths: ['api/patients/search', 'api/dept/patients']),
  // 1.16.0: the clinic (appointments) and the OR booking are gone from
  // the app, so they have no switches any more.
  // 1.21: reception no longer has patient documents.
  Feature('documents', ['Doctor'], paths: ['api/documents']),
  Feature('tasks', ['Doctor', 'ResidentDoctor', 'Nurse'], paths: ['api/tasks']),
  Feature('lab', ['Doctor', 'ResidentDoctor', 'Nurse', 'Lab'], paths: ['api/lab', 'api/dept/lab']),
  Feature('imaging', ['Doctor', 'ResidentDoctor', 'Nurse', 'Radiology'], paths: ['api/radiology', 'api/dept/imaging']),
  Feature('blood_bank', ['Lab'], paths: ['api/blood', 'api/dept/blood']),
  Feature('manage_rooms', ['RoomManager'], paths: ['api/rooms'], methods: _writes),
  Feature('invoices', ['Billing'], paths: ['api/billing', 'api/dept/billing']),
  Feature('cash', ['Reception', 'Billing'], paths: ['api/money']),
  Feature('letters', ['Writer'], paths: ['api/letters', 'api/dept/letters', 'api/licenses']),
  Feature('accounts', ['Accountant'], paths: ['api/accounts', 'api/dept/accounts']),
  Feature('insurance', ['Insurance'], paths: ['api/insurance']),
  // 1.17.0: the operating room.
  Feature('theatre', ['Theatre'], paths: ['api/theatre']),
  // 1.18.0: the pharmacy.
  Feature('pharmacy', ['Pharmacist'], paths: ['api/pharmacy']),
  Feature('whatsapp', ['Reception', 'Doctor', 'Nurse'], paths: ['api/whatsapp/send']),
  Feature('print_station', ['Reception', 'Doctor', 'ResidentDoctor', 'Nurse', 'Billing', 'Writer', 'Accountant', 'Insurance', 'Theatre', 'Pharmacist'],
      paths: ['api/print/jobs'], methods: ['POST']),
  Feature('csv_export', ['Reception', 'Lab', 'Billing', 'Writer', 'Accountant', 'Insurance'], appOnly: true),
  Feature('insurance_whatsapp', ['Insurance'], appOnly: true),
];

const roleAccessKey = 'role_access';

/// The switches turned off, as {role: [feature, …]}.
Map<String, Set<String>> _offs(Database db) {
  final v = db.select('SELECT value FROM app_settings WHERE key = ?;', [roleAccessKey]).firstOrNull?['value'];
  if (v == null) return {};
  try {
    return {
      for (final e in (jsonDecode(v as String) as Map).entries) '${e.key}': {for (final f in e.value as List) '$f'}
    };
  } catch (_) {
    return {};
  }
}

void _saveOffs(Database db, Map<String, Set<String>> offs) => db.execute(
    'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
    [roleAccessKey, jsonEncode({for (final e in offs.entries) if (e.value.isNotEmpty) e.key: e.value.toList()..sort()})]);

List<Feature> featuresFor(String role) => [for (final f in features) if (f.roles.contains(role)) f];

/// The role's switches: {feature: on}. Admin has none (always all).
Map<String, bool> accessFor(Database db, String role) {
  final off = _offs(db)[role] ?? const <String>{};
  return {for (final f in featuresFor(role)) f.key: !off.contains(f.key)};
}

/// Turns one switch on or off (logged in access_log).
void setAccess(Database db, String role, String feature, bool on, String by) {
  final offs = _offs(db);
  final set = offs.putIfAbsent(role, () => <String>{});
  on ? set.remove(feature) : set.add(feature);
  _saveOffs(db, offs);
  db.execute('INSERT INTO access_log (username, role, feature, enabled) VALUES (?, ?, ?, ?);', [by, role, feature, on ? 1 : 0]);
}

/// Every switch of [role] back on.
void resetAccess(Database db, String role, String by) {
  final offs = _offs(db);
  final was = offs.remove(role) ?? const <String>{};
  _saveOffs(db, offs);
  for (final f in was) {
    db.execute('INSERT INTO access_log (username, role, feature, enabled) VALUES (?, ?, ?, 1);', [by, role, f]);
  }
}

/// The feature that covers [path]/[method] and is turned off for [role].
String? blockedFeature(Database db, String role, String path, String method) {
  final off = _offs(db)[role];
  if (off == null || off.isEmpty) return null;
  for (final f in features) {
    if (f.appOnly || !off.contains(f.key) || !f.roles.contains(role)) continue;
    if (f.methods != null && !f.methods!.contains(method)) continue;
    if (f.paths.any((p) => path == p || path.startsWith('$p/'))) return f.key;
  }
  return null;
}

/// 403 `feature_off` where Admin turned a switch off for the user's role.
Middleware accessGate(Database db) {
  return (Handler inner) {
    return (Request request) {
      final user = request.context['user'] as AppUser?;
      if (user != null && user.role != 'Admin' && !breakGlassRead(request)) {
        final f = blockedFeature(db, user.role, request.url.path, request.method);
        if (f != null) {
          return apiError(403, 'feature_off', 'Admin has turned this off for your role', {'feature': f});
        }
      }
      return inner(request);
    };
  };
}

/// An Admin previewing a role ("View as this role") can only look:
/// every change is refused with 403 `preview_read_only`.
Middleware previewGate() {
  return (Handler inner) {
    return (Request request) {
      final user = request.context['user'] as AppUser?;
      if (user != null &&
          user.preview &&
          !const ['GET', 'HEAD', 'OPTIONS'].contains(request.method) &&
          request.url.path != 'api/logout' &&
          request.url.path != 'api/errors/report') {
        return apiError(403, 'preview_read_only', 'This is a preview: nothing can be changed');
      }
      return inner(request);
    };
  };
}
