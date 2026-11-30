// Imaging (app/lib/screens/radiology_screens.dart): the order tile, ordering
// exams, writing the report.
import { api } from './api.js';
import { s, isArabic, fmtDateTime } from './i18n.js';
import { h, icon, button, dialog, toast } from './ui.js';
import { statusBadge } from './screens/patient_detail.js';

export const modalityIcon = (m) => (m === 'us' ? 'graphic_eq_rounded' : m === 'ct' || m === 'mri' ? 'donut_large_rounded' : 'medical_information_outlined');
export const radTone = (st) => ({ ordered: 'warning', done: 'brand', reported: 'success' })[st] || 'neutral';
export const examOf = (o) => (isArabic() && o.examNameAr ? o.examNameAr : o.examName);
export const examLabel = (e) => (isArabic() && e.nameAr ? e.nameAr : e.name);
const imageCount = (o) => o.imageCount ?? (o.images || []).length;

export function radOrderTile(o, { showPatient, onClick } = {}) {
  const reported = o.status === 'reported';
  const open = o.status === 'ordered' || o.status === 'done';
  const meta = [
    showPatient ? (o.patientName || o.pid) : null,
    showPatient && o.patientDoctor ? s.drName(o.patientDoctor) : null,
    showPatient && o.roomNumber ? s.roomFloorShort(o.roomNumber, o.floor) : null,
    reported ? s.byUser(o.reportedBy || '') : s.orderedBy(o.orderedBy || ''),
    fmtDateTime(reported ? o.reportedAt : o.orderedAt),
  ].filter(Boolean).join('  ·  ');
  return h('div.card.lab-tile', { style: { cursor: 'pointer', ...(reported && o.abnormal ? { background: 'var(--surgery-tint)' } : {}) }, onclick: onClick },
    icon(modalityIcon(o.modality), 24, 'var(--brand)'),
    h('div', { style: { flex: 1, minWidth: 0, paddingInlineStart: '6px' } },
      h('div.badges', { style: { marginTop: 0 } },
        h('b', examOf(o)),
        o.priority === 'urgent' && open ? statusBadge(s.urgent, 'surgery', { ic: 'priority_high_rounded', dense: true }) : null,
        statusBadge(s.radStatus(o.status), radTone(o.status), { dense: true }),
        reported ? statusBadge(o.abnormal ? s.abnormalLabel : s.normalLabel, o.abnormal ? 'surgery' : 'success', { dense: true }) : null,
        imageCount(o) > 0 ? statusBadge(String(imageCount(o)), 'neutral', { ic: 'image_outlined', dense: true }) : null),
      reported && o.impression ? h('div.ellipsis', { style: { fontSize: '13px' } }, o.impression) : null,
      o.status === 'cancelled' && o.cancelReason ? h('div.muted', { style: { fontSize: '12.5px' } }, o.cancelReason) : null,
      h('div.muted', { style: { fontSize: '12px', marginTop: '2px' } }, meta)));
}

export async function orderImagingDialog(patient) {
  let exams;
  try { exams = await api.get('/api/radiology/exams'); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); return false; }
  const chosen = new Set();
  const list = h('div.check-list');
  const q = h('input.box', { type: 'text', placeholder: s.search });
  const notes = h('input.box', { type: 'text', placeholder: s.clinicalNote });
  const urgent = h('input', { type: 'checkbox' });
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  let ok;
  const draw = () => {
    const term = q.value.toLowerCase();
    const shown = exams.filter((e) => `${e.name} ${e.nameAr || ''} ${e.bodyPart || ''}`.toLowerCase().includes(term));
    list.replaceChildren(...(exams.length ? shown.map((e) => {
      const cb = h('input', { type: 'checkbox' });
      cb.checked = chosen.has(e.id);
      cb.onchange = () => { if (cb.checked) chosen.add(e.id); else chosen.delete(e.id); ok.disabled = !chosen.size; ok.querySelector('span').textContent = `${s.orderImaging} (${chosen.size})`; };
      return h('label.check-row', cb, h('div', h('div', examLabel(e)), h('div.muted', { style: { fontSize: '12px' } }, [s.modality(e.modality), e.bodyPart].filter(Boolean).join(' · '))));
    }) : [h('div.muted', { style: { padding: '24px', textAlign: 'center' } }, s.radiologyExamsHint)]));
  };
  q.addEventListener('input', draw);
  draw();
  return !!(await dialog({
    title: s.orderImaging,
    content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '8px', height: '500px' } },
      h('div.muted', { style: { fontWeight: 700 } }, patient.pName || patient.pid), q, h('div', { style: { flex: 1, overflow: 'auto' } }, list), notes,
      h('label.check-row', urgent, h('span', s.urgent)), err),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), (ok = button(`${s.orderImaging} (0)`, {
      disabled: true,
      onClick: async () => {
        try { await api.post('/api/radiology/orders', { pid: patient.pid, examIds: [...chosen], priority: urgent.checked ? 'urgent' : 'routine', notes: notes.value.trim() || null }); close(true); } catch (e) { err.textContent = e.message; err.hidden = false; }
      },
    }))],
  }));
}

export async function reportDialog(o) {
  const findings = h('textarea.box', { rows: 6 });
  findings.value = o.findings || '';
  const impression = h('textarea.box', { rows: 3 });
  impression.value = o.impression || '';
  let abnormal = !!o.abnormal;
  const seg = h('div.segmented');
  const drawSeg = () => seg.replaceChildren(
    h(`button.seg${!abnormal ? '.on' : ''}`, { type: 'button', onclick: () => { abnormal = false; drawSeg(); } }, icon('check_circle_outline', 18), s.normalLabel),
    h(`button.seg${abnormal ? '.on' : ''}`, { type: 'button', onclick: () => { abnormal = true; drawSeg(); } }, icon('warning_amber_rounded', 18), s.abnormalLabel));
  drawSeg();
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  return dialog({
    wide: true,
    title: o.status === 'reported' ? s.correctReport : s.writeReport,
    content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '8px' } },
      h('b', examOf(o)), h('div.muted', o.patientName || o.pid), o.notes ? h('div.muted', { style: { fontSize: '12.5px' } }, `${s.clinicalNote}: ${o.notes}`) : null,
      h('label.labeled', h('span.labeled-label', s.findings), findings), h('label.labeled', h('span.labeled-label', s.impression), impression), seg, err),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.save, {
      onClick: async () => {
        if (!findings.value.trim()) { err.textContent = s.required; err.hidden = false; return; }
        try { close(await api.post(`/api/radiology/orders/${o.id}/report`, { findings: findings.value.trim(), impression: impression.value.trim() || null, abnormal })); } catch (e) { err.textContent = e.message; err.hidden = false; }
      },
    })],
  });
}
