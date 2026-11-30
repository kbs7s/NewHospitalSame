// Who may do what (app/lib/models/user.dart and the permission extensions
// in the screens). The server enforces the same rules.
import { state } from './state.js';

const role = () => state.user?.role;
const isAdmin = () => role() === 'Admin';
const any = (...roles) => roles.includes(role());

export const perms = {
  isAdmin,
  isReception: () => any('Reception', 'Admin'),
  isNurse: () => any('Nurse', 'Admin'),
  isDoctor: () => any('Doctor', 'Admin'),
  canEditPatientInfo: () => any('Reception', 'Admin'),
  canEditClinical: () => any('Doctor', 'Reception', 'Admin'),
  canEditPatient: () => any('Reception', 'Doctor', 'Admin'),
  canAssignRooms: () => any('Nurse', 'RoomManager', 'Admin'),
  canManageRooms: () => any('RoomManager', 'Admin'),
  canSeeTasks: () => any('Nurse', 'Doctor', 'Admin', 'ResidentDoctor'),
  canCompleteTasks: () => any('Nurse', 'Admin'),
  canSeeLab: () => any('Admin', 'Doctor', 'ResidentDoctor', 'Nurse', 'Lab'),
  canOrderLab: () => any('Admin', 'Doctor', 'ResidentDoctor'),
  canResultLab: () => any('Admin', 'Lab'),
  canSeeImaging: () => any('Admin', 'Doctor', 'ResidentDoctor', 'Nurse', 'Radiology'),
  canOrderImaging: () => any('Admin', 'Doctor', 'ResidentDoctor'),
  canWorkImaging: () => any('Admin', 'Radiology'),
  canCancelImaging: () => any('Admin', 'Doctor', 'ResidentDoctor', 'Radiology'),
  canSeeBlood: () => any('Admin', 'Lab', 'Doctor', 'ResidentDoctor'),
  canWorkBlood: () => any('Admin', 'Lab'),
  canRequestBlood: () => any('Admin', 'Doctor', 'ResidentDoctor'),
  canSetBloodGroup: () => any('Admin', 'Doctor', 'Lab'),
  canSeeDocuments: () => any('Admin', 'Doctor'),
  canWriteDocuments: () => any('Admin', 'Doctor'),
  canUseInsurance: () => any('Admin', 'Insurance'),
  canSeeInsurance: () => any('Admin', 'Insurance', 'Reception', 'Billing'),
  canUseAccounts: () => any('Admin', 'Accountant'),
  canUseLetters: () => any('Admin', 'Writer'),
  canChargeRequest: () => any('Admin', 'Billing', 'Reception', 'Nurse', 'Doctor', 'ResidentDoctor', 'Lab', 'Radiology', 'Pharmacist', 'Theatre', 'RoomManager', 'Insurance', 'Accountant'),
};
