// PatientStatus (app/lib/widgets/patient_status.dart) and a few patient helpers.
import { s } from './i18n.js';
import { h, icon } from './ui.js';

export function patientStatus(p) {
  const hasRoom = !!(p.roomNumber || p.floor);
  if (p.discharged) return { tone: 'success', icon: 'home_rounded', label: s.statusDischarged };
  if (p.inSurgery) return { tone: 'surgery', icon: 'medical_services_rounded', label: s.statusInSurgery };
  if (hasRoom) return { tone: 'floor', icon: 'bed_rounded', label: s.statusOnFloor };
  return { tone: 'warning', icon: 'hourglass_top_rounded', label: s.statusAwaitingRoom };
}

/** 'done', 'waiting' or 'none' (Patient.surgeryState). */
export const surgeryState = (p) => p.surgeryStatus || (p.timeOutSurgery ? 'done' : (p.inSurgery ? 'waiting' : 'none'));

export const awaitingSurgery = (p) => !p.discharged && !p.inSurgery && surgeryState(p) !== 'done';

export function statusTag(p) {
  const st = patientStatus(p);
  return h(`span.badge.tone-${st.tone}`, icon(st.icon, 13), st.label);
}

export const roomText = (p) => (p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : '—');

/** InitialsAvatar: a soft circle in one of five tones. */
export function avatar(name, size = 34) {
  const tones = ['brand', 'success', 'warning', 'floor', 'surgery'];
  let hash = 0;
  for (const ch of String(name || '')) hash = (hash * 31 + ch.codePointAt(0)) | 0;
  const tone = tones[Math.abs(hash) % tones.length];
  const parts = String(name || '').trim().split(/\s+/).filter(Boolean);
  const text = parts.length ? (Array.from(parts[0])[0] + (parts[1] ? Array.from(parts[1])[0] : '')).toUpperCase() : '?';
  return h(`span.avatar.tone-${tone}`, { style: { width: size + 'px', height: size + 'px', fontSize: size * 0.36 + 'px', border: 0 } }, text);
}

export const roleIcon = (role) => ({
  Reception: 'badge_outlined', Doctor: 'medical_services_outlined', Nurse: 'vaccines_outlined', Lab: 'biotech_outlined',
  Radiology: 'medical_information_outlined', Billing: 'point_of_sale_outlined', Writer: 'mail_outline_rounded',
  RoomManager: 'meeting_room_outlined', Accountant: 'calculate_outlined', Insurance: 'health_and_safety_outlined',
  ResidentDoctor: 'medical_services_outlined', Display: 'tv_rounded', Theatre: 'masks_outlined', Pharmacist: 'local_pharmacy_outlined',
})[role] || 'admin_panel_settings_outlined';
