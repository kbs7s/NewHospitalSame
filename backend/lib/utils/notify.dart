import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';
import '../db.dart';
import 'blood.dart';

/// Notifications (1.10.0): who hears about what. Each type goes to the
/// roles below only (a doctor only about their own patients, a cashier
/// about their own shift…), never to the person who caused it, and each
/// type has an Admin on/off switch. The app shows the text in the
/// user's language from the type and its params; delivery is by the
/// app's regular refresh (LAN only — a closed app is not reached).
class NotifyType {
  final String type;
  final List<String> roles;
  const NotifyType(this.type, this.roles);
}

const notifyTypes = [
  // Reception
  NotifyType('discharge_approved', ['Reception']),
  NotifyType('patient_cleared', ['Reception']),
  NotifyType('paper_ready', ['Reception']),
  // Nurse and Room manager
  NotifyType('patient_admitted', ['Nurse', 'RoomManager']),
  NotifyType('room_assigned', ['Nurse', 'RoomManager']),
  NotifyType('transfer', ['Nurse', 'RoomManager']),
  NotifyType('bed_to_clean', ['Nurse', 'RoomManager']),
  NotifyType('doctor_order', ['Nurse', 'RoomManager']),
  NotifyType('medication_due', ['Nurse']),
  // Doctor (their own patients)
  NotifyType('patient_assigned', ['Doctor']),
  NotifyType('lab_result', ['Doctor']),
  // Lab
  NotifyType('lab_order', ['Lab']),
  // Billing
  NotifyType('discharge_blocked', ['Billing']),
  NotifyType('discount_decided', ['Billing']),
  NotifyType('stay_invoice_final', ['Billing']),
  NotifyType('shift_left_open', ['Billing']),
  // 1.17.0: the answer to a money change sent for approval (to whoever asked).
  NotifyType('change_decided', ['Billing', 'Accountant']),
  // Writer
  NotifyType('letter_unanswered', ['Writer']),
  NotifyType('document_issued', ['Writer']),
  // Imaging (1.11.0)
  NotifyType('rad_order', ['Radiology']),
  NotifyType('rad_result', ['Doctor']),
  NotifyType('rad_cancelled', ['Doctor']),
  // Blood bank (1.11.0)
  NotifyType('blood_request', ['Lab']),
  NotifyType('blood_ready', ['Doctor', 'Nurse']),
  NotifyType('blood_low', ['Lab', 'Admin']),
  NotifyType('blood_temp', ['Lab', 'Admin']),
  NotifyType('blood_check_due', ['Lab']),
  // Health insurance (1.13.0)
  NotifyType('insurance_approved', ['Billing']),
  NotifyType('insurance_cancelled', ['Billing']),
  // 1.20.0: a department asks for a patient's account to be paid.
  NotifyType('charge_request', ['Billing']),
  // Admin
  NotifyType('discount_pending', ['Admin']),
  NotifyType('change_pending', ['Admin']),
  NotifyType('discharge_override', ['Admin']),
  NotifyType('account_locked', ['Admin']),
  // 1.30.0: lockdown, break-glass, a broken audit chain.
  NotifyType('security_alert', ['Admin']),
  NotifyType('backup_failed', ['Admin']),
  NotifyType('print_failed', ['Admin']),
];

NotifyType? notifyType(String type) {
  for (final t in notifyTypes) {
    if (t.type == type) return t;
  }
  return null;
}

/// Admin's switch for [type] (on unless turned off).
bool notifyEnabled(Database db, String type) =>
    db.select("SELECT value FROM app_settings WHERE key = ?;", ['notify_$type']).firstOrNull?['value'] != '0';

void setNotifyEnabled(Database db, String type, bool on) => db.execute(
    'INSERT INTO app_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
    ['notify_$type', on ? '1' : '0']);

/// Sends [type] to [usernames] (except [actor]). [ref] makes it once per
/// user (a second send with the same ref is ignored). Never throws: a
/// notification must not break the work that caused it.
/// 1.31.0: called with the users who got a new notification (push to
/// their phones/browsers; see cloud/cloud_service.dart). Set by app.dart.
void Function(String type, List<String> usernames)? onNotified;

void notifyUsers(Database db, String type, Iterable<String> usernames,
    {String? actor, String? pid, String? ref, Map<String, Object?> params = const {}}) {
  final fresh = <String>[];
  try {
    if (!notifyEnabled(db, type)) return;
    final p = {...params};
    if (pid != null && !p.containsKey('name')) {
      final name = db.select('SELECT p_name FROM patients WHERE pid = ?;', [pid]).firstOrNull?['p_name'];
      if (name != null) p['name'] = name;
    }
    for (final u in usernames.toSet()) {
      if (u == actor) continue;
      db.execute(
          'INSERT OR IGNORE INTO notifications (username, type, pid, ref, params, actor) VALUES (?, ?, ?, ?, ?, ?);',
          [u, type, pid, ref, jsonEncode(p), actor]);
      if (db.updatedRows > 0) fresh.add(u);
    }
  } catch (_) {}
  if (fresh.isNotEmpty) {
    try {
      onNotified?.call(type, fresh);
    } catch (_) {}
  }
}

/// Every account with one of [roles].
List<String> usersWithRoles(Database db, List<String> roles) => [
      for (final r in db.select(
          'SELECT username FROM users WHERE role IN (${List.filled(roles.length, '?').join(', ')});', roles))
        r['username'] as String
    ];

/// Sends [type] to everyone with the type's roles.
void notifyRoles(Database db, String type,
    {String? actor, String? pid, String? ref, Map<String, Object?> params = const {}, List<String>? roles}) {
  final t = notifyType(type);
  if (t == null) return;
  notifyUsers(db, type, usersWithRoles(db, roles ?? t.roles), actor: actor, pid: pid, ref: ref, params: params);
}

/// The Doctor accounts of the doctor named [doctorName]: linked on the
/// doctor (Admin → Doctors → sign-in), or a sign-in with the same name.
List<String> doctorUsernames(Database db, String? doctorName) {
  final name = doctorName?.trim() ?? '';
  if (name.isEmpty) return const [];
  return [
    for (final r in db.select('''
      SELECT username FROM users WHERE role = 'Doctor' AND (
        username IN (SELECT username FROM doctors WHERE LOWER(TRIM(name)) = LOWER(?) AND username IS NOT NULL)
        OR LOWER(username) = LOWER(?))
    ''', [name, name]))
      r['username'] as String
  ];
}

/// Sends [type] to the patient's own doctor ([doctorName]).
void notifyDoctor(Database db, String type, String? doctorName,
        {String? actor, String? pid, String? ref, Map<String, Object?> params = const {}}) =>
    notifyUsers(db, type, doctorUsernames(db, doctorName), actor: actor, pid: pid, ref: ref, params: params);

/// The patient's doctor as registered.
String? patientDoctor(Database db, String pid) =>
    db.select('SELECT doctor_name FROM patients WHERE pid = ?;', [pid]).firstOrNull?['doctor_name'] as String?;

/// Today's start on the server PC, as stored UTC text.
String _todayStart() {
  final n = DateTime.now();
  return sqliteUtc(DateTime(n.year, n.month, n.day));
}

/// Reminders that come from time passing, made when the user's app asks
/// (every refresh) and only once each: medication due within 15 minutes or overdue (Nurse), a cash shift
/// left open from an earlier day (Billing), incoming letters not
/// answered after 3 days (Writer).
void makeReminders(Database db, String username, String role) {
  final today = _todayStart();
  if (role == 'Lab' || role == 'Admin') _bloodReminders(db, username, role);
  switch (role) {
    case 'Nurse':
      for (final t in db.select('''
        SELECT t.id, t.pid, t.text, t.due_at FROM nurse_tasks t JOIN patients p ON p.pid = t.pid
        WHERE t.status = 'open' AND t.type = 'medication' AND t.due_at IS NOT NULL
          AND t.due_at <= datetime('now', '+15 minutes') AND p.discharged = 0 AND p.hidden = 0;
      ''')) {
        notifyUsers(db, 'medication_due', [username],
            pid: t['pid'] as String,
            ref: 'task:${t['id']}:${t['due_at']}',
            params: {'task': t['text'], 'dueAt': t['due_at']});
      }
    case 'Billing':
      for (final s in db.select('SELECT id, opened_at FROM cash_shifts WHERE username = ? AND closed_at IS NULL AND opened_at < ?;',
          [username, today])) {
        notifyUsers(db, 'shift_left_open', [username], ref: 'shift:${s['id']}', params: {'shift': s['id'], 'openedAt': s['opened_at']});
      }
    case 'Writer':
      for (final l in db.select('''
        SELECT id, number, subject, correspondent FROM letters l
        WHERE direction = 'incoming' AND status != 'cancelled'
          AND COALESCE(received_at, created_at) <= datetime('now', '-3 days')
          AND NOT EXISTS (SELECT 1 FROM letters r WHERE r.reply_to_id = l.id AND r.status != 'cancelled');
      ''')) {
        notifyUsers(db, 'letter_unanswered', [username],
            ref: 'letter:${l['id']}', params: {'letter': l['id'], 'number': l['number'], 'subject': l['subject']});
      }
  }
}

/// Blood bank reminders (once the bank is in use): stock under the minimum (Lab and Admin, at most
/// once a day per component and group) and the daily check not done by
/// 10:00 on the server PC's clock (Lab).
void _bloodReminders(Database db, String username, String role) {
  try {
    // Only once the blood bank is in use (it has received a bag).
    if (db.select('SELECT 1 FROM blood_units LIMIT 1;').isEmpty) return;
    final day = localDay();
    final s = bloodSettings(db);
    final counts = usableCounts(db);
    for (final c in bloodComponents) {
      for (final g in bloodGroups) {
        final min = s.minFor(c, g);
        final n = counts[c]![g]!;
        if (min > 0 && n < min) {
          notifyUsers(db, 'blood_low', [username], ref: 'blood_low:$day:$c:$g', params: {'component': c, 'group': g, 'n': n, 'min': min});
        }
      }
    }
    if (role == 'Lab' && DateTime.now().hour >= 10 && todaysCheck(db) == null) {
      notifyUsers(db, 'blood_check_due', [username], ref: 'blood_check:$day');
    }
  } catch (_) {}
}
