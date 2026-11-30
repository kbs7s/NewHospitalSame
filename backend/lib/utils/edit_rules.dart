import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import 'sessions.dart';

/// Who may change what (1.10.0). The server enforces it: a role that
/// sends a change to a part it doesn't own gets 403 `field_locked` with
/// the locked fields. Admin may change everything, for corrections, and
/// every Admin change outside the part's owner is written to the edit
/// log (and the patient's history).
///
///  - patient information (name, ID number, phone, address, age or birth
///    date, sex, insurer, emergency contact, registration notes, treating
///    doctor): Reception;
///  - the registration's clinical text (surgery type, anaesthetist,
///    condition, consents, alerts, summaries): Doctor, and Reception who
///    registers it;
///  - room and bed assignment, transfers: Nurse and Room manager;
///  - rooms and beds themselves: Room manager;
///  - finishing surgery: Doctor; discharge: Nurse; nursing tasks and
///    notes: Nurse; lab results: Lab; money: Billing; letters: Writer —
///    as before.

/// Patient information, owned by Reception.
const patientInfoFields = {
  'pName', 'healthNumber', 'dt', 'pSex', 'pAge', 'phone', 'momName', 'location', 'doctorName', 'pWork',
  'nurseName', 'notes', 'type',
};

/// The registration's clinical text.
const clinicalFields = {
  'drAnest', 'surgType', 'state', 'summary1', 'summary2', 'consentSurgeryText', 'consentFamilyText',
  'conditionDescription', 'alerts',
  // 1.16.0: a cath patient's details (procedure, cardiologist, weight…).
  'cath',
};

const patientInfoEditors = ['Reception'];
const clinicalEditors = ['Doctor', 'Reception'];

/// The patient's blood group (1.11.0): the Doctor and the Lab (blood bank).
const bloodGroupEditors = ['Doctor', 'Lab'];

/// Assign or transfer a patient to a room and bed.
const roomAssigners = ['Nurse', 'RoomManager'];

/// Add, change and remove rooms and beds.
const roomManagers = ['RoomManager'];

/// The fields in [changed] that [user] may not change (empty for Admin).
List<String> lockedPatientFields(AppUser user, Iterable<String> changed) {
  if (user.role == 'Admin') return const [];
  return [
    for (final f in changed)
      if ((patientInfoFields.contains(f) && !patientInfoEditors.contains(user.role)) ||
          (clinicalFields.contains(f) && !clinicalEditors.contains(user.role)) ||
          (f == 'bloodGroup' && !bloodGroupEditors.contains(user.role)))
        f
  ];
}

/// 403 field_locked for [fields].
Response fieldLocked(List<String> fields) => apiError(403, 'field_locked',
    'Your role cannot change: ${fields.join(', ')}', {'fields': fields});

/// Records a change Admin made in a part another role owns. [pid] also
/// puts it on the patient's history.
void logAdminEdit(Database db, AppUser user, String area, String? ref, String details, {String? pid}) {
  if (user.role != 'Admin') return;
  db.execute('INSERT INTO edit_log (username, area, ref, details) VALUES (?, ?, ?, ?);',
      [user.username, area, ref, details]);
  if (pid != null) {
    db.execute('INSERT INTO patient_movements (pid, action, details, username) VALUES (?, ?, ?, ?);',
        [pid, 'Admin edit', '$area: $details', user.username]);
  }
}
