// The lab's dialogs and the patient record's lab part (app/lib/screens/
// lab_screens.dart): order tests, enter a result, the order tile, the
// worklist table; and the patient picker shared by the departments
// (invoices_screen.dart showPatientPicker).
import { api } from './api.js';
import { s, fmtDateTime } from './i18n.js';
import { h, icon, button, dialog, field, toast, spinner } from './ui.js';
import { labRange } from './lab_model.js';
import { statusBadge } from './screens/patient_detail.js';
import { avatar } from './patient_status.js';

const flagTone = (f) => (['H', 'L', 'A'].includes(f) ? 'surgery' : 'success');

/** showPatientPicker: any patient, discharged too; resolves to the patient or null. */
export function pickPatient() {
  const list = h('div.lookup-list');
  const q = h('input.box', { type: 'text', placeholder: s.searchPatientsHint || s.search });
  let t;
  return dialog({
    title: s.pickPatient || s.patientName,
    content: (close) => {
      q.addEventListener('input', () => {
        clearTimeout(t);
        t = setTimeout(async () => {
          if (!q.value.trim()) return list.replaceChildren();
          list.replaceChildren(spinner());
          try {
            const r = await api.page('/api/patients/search', { q: q.value.trim(), stay: 'all' }, 0, 30);
            list.replaceChildren(...r.items.map((p) => h('button.lookup-row', { type: 'button', onclick: () => close(p) },
              avatar(p.pName || p.pid, 32),
              h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', p.pName || p.pid), h('div.muted', { style: { fontSize: '12.5px' } }, [p.pid, p.doctorName, p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : null].filter(Boolean).join(' · '))))));
          } catch { list.replaceChildren(); }
        }, 300);
      });
      return h('div', { style: { minHeight: '360px' } }, q, list);
    },
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) })],
  }).then((p) => p || null);
}

export function labOrderTile(o, { showPatient, onResult, onCancel, onClick } = {}) {
  const range = labRange(o.refLow, o.refHigh, o.refText);
  const pending = o.status === 'ordered';
  const resulted = o.status === 'resulted';
  const abnormal = resulted && o.flag && o.flag !== 'N';
  const meta = [
    showPatient ? (o.patientName || o.pid) : null,
    showPatient && o.patientDoctor ? s.drName(o.patientDoctor) : null,
    showPatient && o.roomNumber ? s.roomFloorShort(o.roomNumber, o.floor) : null,
    range ? `${s.normalRange}: ${range}${o.unit ? ` ${o.unit}` : ''}` : null,
    pending ? s.orderedBy(o.orderedBy || '') : s.byUser(o.resultedBy || ''),
    fmtDateTime(pending ? o.orderedAt : o.resultedAt),
  ].filter(Boolean).join('  ·  ');
  return h('div.card.lab-tile', { style: abnormal ? { background: 'var(--surgery-tint)' } : null, onclick: onClick },
    h('div', { style: { flex: 1, minWidth: 0 } },
      h('div.badges', { style: { marginTop: 0 } },
        h('b', o.testName),
        o.priority === 'urgent' && pending ? statusBadge(s.urgent, 'surgery', { ic: 'priority_high_rounded', dense: true }) : null,
        pending ? statusBadge(s.pending, 'warning', { dense: true }) : null,
        o.status === 'cancelled' ? statusBadge(s.bookingStatus('cancelled'), 'neutral', { dense: true }) : null,
        o.amended ? statusBadge(s.amended, 'neutral', { dense: true }) : null),
      resulted ? h('div.badges', { style: { marginTop: '4px' } },
        h('b', { style: { fontSize: '16px', color: abnormal ? 'var(--surgery)' : 'var(--text)' } }, `${o.value}${o.unit ? ` ${o.unit}` : ''}`),
        statusBadge(s.labFlagLabel(o.flag), flagTone(o.flag), { dense: true })) : null,
      o.resultNotes ? h('div.muted', { style: { fontSize: '12.5px' } }, o.resultNotes) : null,
      h('div.muted', { style: { fontSize: '12px', marginTop: '2px' } }, meta)),
    onResult ? button(pending ? s.enterResult : s.correctResult, { kind: 'text', onClick: (e) => { e.stopPropagation(); onResult(); } }) : null,
    onCancel ? h('button.icon-btn', { type: 'button', title: s.cancelLabOrder, onclick: (e) => { e.stopPropagation(); onCancel(); } }, icon('close_rounded', 20)) : null);
}

export async function enterResultDialog(o) {
  const value = field(s.result, { value: o.value || '', dir: 'ltr' });
  const notes = field(s.noteOptional, { value: o.resultNotes || '' });
  const abn = h('input', { type: 'checkbox' });
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  const range = labRange(o.refLow, o.refHigh, o.refText);
  return !!(await dialog({
    title: o.status === 'ordered' ? s.enterResult : s.correctResult,
    content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '10px' } },
      h('div', h('b', o.testName), h('div.muted', o.patientName || o.pid), range ? h('div.muted', { style: { fontSize: '12.5px' } }, `${s.normalRange}: ${range}${o.unit ? ` ${o.unit}` : ''}`) : null),
      value, h('label.check-row', abn, h('span', s.markAbnormal)), notes, err),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, {
      onClick: async () => {
        if (!value.input.value.trim()) { err.textContent = s.required; err.hidden = false; return; }
        try {
          await api.post(`/api/lab/orders/${o.id}/result`, { value: value.input.value.trim(), abnormal: abn.checked, notes: notes.input.value.trim() || null });
          close(true);
        } catch (e) { err.textContent = e.message; err.hidden = false; }
      },
    })],
  }));
}

export async function orderTestsDialog(patient) {
  let tests;
  try { tests = await api.get('/api/lab/tests'); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); return false; }
  const chosen = new Set();
  let query = '';
  const list = h('div.check-list');
  const urgent = h('input', { type: 'checkbox' });
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  let okBtn;
  const draw = () => {
    const shown = tests.filter((t) => t.name.toLowerCase().includes(query.toLowerCase()));
    list.replaceChildren(...(tests.length ? shown.map((t) => {
      const cb = h('input', { type: 'checkbox' });
      cb.checked = chosen.has(t.id);
      cb.onchange = () => { if (cb.checked) chosen.add(t.id); else chosen.delete(t.id); okBtn.disabled = !chosen.size; okBtn.querySelector('span').textContent = `${s.orderTests} (${chosen.size})`; };
      return h('label.check-row', cb, h('div', h('div', t.name), h('div.muted', { style: { fontSize: '12px' } }, [labRange(t.refLow, t.refHigh, t.refText), t.unit].filter(Boolean).join(' '))));
    }) : [h('div.muted', { style: { textAlign: 'center', padding: '24px' } }, s.noLabTestsHint)]));
  };
  const search = h('input.box', { type: 'text', placeholder: s.search });
  search.addEventListener('input', () => { query = search.value; draw(); });
  draw();
  return !!(await dialog({
    title: s.orderTests,
    content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '8px', height: '440px' } },
      h('div.muted', { style: { fontWeight: 700 } }, patient.pName || patient.pid), search, h('div', { style: { flex: 1, overflow: 'auto' } }, list),
      h('label.check-row', urgent, h('span', s.urgent)), err),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), (okBtn = button(`${s.orderTests} (0)`, {
      disabled: true,
      onClick: async () => {
        try { await api.post('/api/lab/orders', { pid: patient.pid, testIds: [...chosen], priority: urgent.checked ? 'urgent' : 'routine', notes: null }); close(true); } catch (e) { err.textContent = e.message; err.hidden = false; }
      },
    }))],
  }));
}

/** LabWorklistTable: one row per patient, their tests inside. */
export function labWorklistTable(orders, { onPatient, onResult, empty }) {
  if (!orders.length && empty) return h('div.muted', { style: { padding: '12px 0' } }, empty);
  const groups = new Map();
  for (const o of orders) { if (!groups.has(o.pid)) groups.set(o.pid, []); groups.get(o.pid).push(o); }
  const pill = (o) => h(`span.badge.tone-${o.priority === 'urgent' ? 'surgery' : 'warning'}`, o.priority === 'urgent' ? s.urgent : s.pending);
  return h('div.req-table.lab-worklist',
    h('div.lw-row.req-head', h('span', s.patientName), h('div.lw-tests', h('span', s.testLabel), h('span', s.requestedAt), h('span', s.status), onResult ? h('span') : null)),
    [...groups.entries()].map(([pid, tests]) => {
      const f = tests[0];
      const name = f.patientName || pid;
      return h('div.lw-row',
        h('button.lw-patient', { type: 'button', onclick: () => onPatient(pid) }, avatar(name, 30),
          h('div', { style: { minWidth: 0, textAlign: 'start' } }, h('b.ellipsis', name), h('small.ellipsis', [f.roomNumber ? s.roomFloorShort(f.roomNumber, f.floor) : null, f.patientDoctor ? s.drName(f.patientDoctor) : null, s.labTestsCount(tests.length)].filter(Boolean).join(' · ')))),
        h('div', tests.map((o) => h('div.lw-tests',
          h('span.ellipsis', o.testName), h('span.muted', { style: { fontSize: '12.5px' } }, fmtDateTime(o.orderedAt)), h('span', pill(o)),
          onResult ? h('span', { style: { textAlign: 'end' } }, button(s.enterResult, { kind: 'text', small: true, onClick: () => onResult(o) })) : null))));
    }));
}
