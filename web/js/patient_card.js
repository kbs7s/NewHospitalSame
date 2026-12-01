// Architectural Clinical Patient Card & responsive card grid
import { s } from './i18n.js';
import { h, icon } from './ui.js';
import { patientStatus, awaitingSurgery, avatar } from './patient_status.js';
import { statusBadge, patientMarks } from './screens/patient_detail.js';

export function patientCard(p, { onClick, trailing, extra } = {}) {
  const st = patientStatus(p);
  const ageSex = [p.pAge ? s.ageYears(p.pAge) : null, p.pSex ? s.sexLabel(p.pSex) : null].filter(Boolean).join(' · ');
  const room = p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : s.noRoomYet;
  const alerts = (p.alerts || '').split(',').map((a) => a.trim()).filter(Boolean);
  const marks = [
    ...alerts.map((a) => statusBadge(s.alertLabel(a), 'surgery', { ic: 'warning_amber_rounded', dense: true })),
    ...patientMarks(p),
  ].filter(Boolean);

  const drLabel = p.doctorName
    ? (/^dr\.?\s|^د\.\s*/i.test(p.doctorName.trim()) ? p.doctorName.trim() : s.drName(p.doctorName))
    : '—';

  return h('div.card.patient-card.pcard-v2', { onclick: onClick },
    h('div.pcard-head',
      avatar(p.pName || p.pid, 38),
      h('div.pcard-id',
        h('div.pcard-name-row',
          h('b.ellipsis', p.pName || s.unnamedPatient),
          statusBadge(st.label, st.tone, { dot: true, dense: true })),
        h('div.pcard-meta-line',
          h('span.pid', p.pid),
          ageSex ? [h('span.meta-sep', '·'), h('span', ageSex)] : null,
          awaitingSurgery(p) ? h('span.pcard-await', s.statusAwaitingSurgery) : null)),
      trailing ? h('div.pcard-trail', trailing) : icon('chevron_right_rounded', 20, 'var(--text-faint)')),
    h('div.pcard-facts',
      h('div.pcard-fact',
        h('span.pcard-fact-k', s.doctor),
        h('span.pcard-fact-v.ellipsis', drLabel)),
      h('div.pcard-fact',
        h('span.pcard-fact-k', s.room),
        h('span.pcard-fact-v.ellipsis', room)),
      p.surgType ? h('div.pcard-fact.span2',
        h('span.pcard-fact-k', s.surgeryType),
        h('span.pcard-fact-v.ellipsis', p.surgType)) : null),
    extra || null,
    marks.length ? h('div.pcard-foot', marks) : null);
}

export function cardGrid(children) {
  return h('div.card-grid.pcard-grid', children);
}
