// PatientCard (app/lib/widgets/patient_card.dart) and the card grid
// (widgets/responsive.dart: columns of at least 440 px, up to 3).
import { s } from './i18n.js';
import { h, icon } from './ui.js';
import { patientStatus, awaitingSurgery } from './patient_status.js';
import { statusBadge, patientMarks } from './screens/patient_detail.js';

export function patientCard(p, { onClick, trailing, extra } = {}) {
  const st = patientStatus(p);
  const ageSex = [p.pAge ? s.ageYears(p.pAge) : null, p.pSex ? s.sexLabel(p.pSex) : null].filter(Boolean).join('  ·  ');
  const doctor = [p.doctorName ? s.drName(p.doctorName) : null, p.surgType || null].filter(Boolean).join('  ·  ');
  const room = p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : '';
  const detail = (ic, text) => h('span.pc-detail', icon(ic, 14), h('span.ellipsis', text));
  const badges = [
    ...(p.alerts || '').split(',').map((a) => a.trim()).filter(Boolean).map((a) => statusBadge(s.alertLabel(a), 'surgery', { ic: 'warning_amber_rounded', dense: true })),
    ...patientMarks(p),
  ].filter(Boolean);
  return h('div.card.patient-card', { onclick: onClick },
    h('div.pc-main',
      h('div.pc-top', h('b.ellipsis', p.pName || s.unnamedPatient), statusBadge(st.label, st.tone, { dot: true, dense: true })),
      awaitingSurgery(p) ? h('span.await-line', icon('schedule_rounded', 12), s.statusAwaitingSurgery) : null,
      h('div.pc-details', ageSex ? detail('person_outline_rounded', ageSex) : null, doctor ? detail('medical_services_outlined', doctor) : null, room ? detail('bed_outlined', room) : null),
      extra || null,
      badges.length ? h('div.badges', { style: { marginTop: '8px', gap: '5px' } }, badges) : null),
    trailing || icon('chevron_right_rounded', 24, 'var(--text-faint)'));
}

export function cardGrid(children) {
  return h('div.card-grid', children);
}
