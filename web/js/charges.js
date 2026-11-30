// Charge requests ("طلب حساب", charge_widgets.dart): a department asks
// Billing to collect for what it did; the inpatients card.
import { api } from './api.js';
import { s, isArabic } from './i18n.js';
import { h, put, icon, button, dialog, toast } from './ui.js';
import { money, state } from './state.js';
import { activePatients, patientsChanged } from './patients_store.js';
import { dashCard, linkButton } from './dash.js';
import { patientMarks } from './screens/patient_detail.js';

function pickActive() {
  const all = activePatients().filter((p) => !p.discharged);
  const list = h('div.lookup-list', { style: { maxHeight: '360px', overflow: 'auto' } });
  const q = h('input.box', { type: 'text', placeholder: s.search });
  return dialog({
    title: s.choosePatient,
    content: (close) => {
      const draw = () => {
        const t = q.value.trim().toLowerCase();
        put(list, all.filter((p) => `${p.pName || ''} ${p.pid}`.toLowerCase().includes(t)).slice(0, 80).map((p) => h('button.lookup-row', { type: 'button', onclick: () => close(p) },
          h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', p.pName || p.pid), h('div.muted', { style: { fontSize: '12.5px' } }, [p.pid, p.roomNumber || null].filter(Boolean).join(' · '))))));
      };
      q.addEventListener('input', draw);
      draw();
      setTimeout(() => q.focus(), 50);
      return h('div', { style: { width: '440px', maxWidth: '100%', minHeight: '420px' } }, q, list);
    },
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) })],
  });
}

/** showChargeRequestDialog: true when it was sent. */
export async function chargeRequestDialog(patient) {
  const p = patient || (await pickActive());
  if (!p) return false;
  let services = [];
  const rows = [];
  const rowsHost = h('div');
  const note = h('label.field.multiline.dense', h('textarea', { rows: 1, placeholder: ' ' }), h('span.field-label', s.noteOptional));
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  const priceHost = h('div');
  const addRow = (text = '', price = null, serviceId = null) => {
    const d = h('input', { type: 'text', placeholder: ' ', value: text });
    const a = h('input', { type: 'text', inputMode: 'numeric', placeholder: ' ', value: price == null ? '' : String(price) });
    rows.push({ d, a, serviceId });
  };
  const drawRows = () => put(rowsHost, rows.map((r) => h('div', { style: { display: 'flex', gap: '8px', marginBottom: '8px' } },
    h('label.field.dense', { style: { flex: 3 } }, r.d, h('span.field-label', s.chargeItem)),
    h('label.field.dense.has-suffix', { style: { flex: 2 } }, r.a, h('span.field-label', s.chargeAmount), h('span.field-suffix', state.branding.currency)))));
  addRow();
  drawRows();
  api.get('/api/billing/services').then((list) => {
    services = list;
    if (!services.length) return;
    const sel = h('select', h('option', { value: '' }, ''), services.map((x) => h('option', { value: x.id }, `${x.name} · ${money(x.price)}`)));
    sel.onchange = () => {
      const x = services.find((v) => String(v.id) === sel.value);
      if (!x) return;
      const last = rows[rows.length - 1];
      if (!last.d.value.trim()) rows.pop();
      addRow(x.name, x.price, x.id);
      drawRows();
      sel.value = '';
    };
    put(priceHost, h('label.field.field-select.dense', { style: { marginBottom: '8px' } }, sel, h('span.field-label', s.chargeFromPriceList), h('span.field-caret', icon('expand_more', 20))));
  }).catch(() => {});
  const sent = await dialog({
    title: `${s.chargeRequest} · ${p.pName || p.pid}`,
    content: () => h('div', { style: { width: '560px', maxWidth: '100%', display: 'flex', flexDirection: 'column', paddingTop: '6px' } },
      priceHost, rowsHost,
      h('div', button(s.chargeAddItem, { kind: 'text', icon: 'add_rounded', onClick: () => { addRow(); drawRows(); } })),
      note, err),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.chargeRequest, {
      icon: 'send_rounded',
      onClick: async (ev) => {
        const items = rows.filter((r) => r.d.value.trim()).map((r) => ({ description: r.d.value.trim(), amount: parseInt(r.a.value.trim(), 10) || 0, ...(r.serviceId != null ? { serviceId: r.serviceId } : {}) }));
        if (!items.length) { err.textContent = s.chargeNeedsItem; err.hidden = false; return; }
        const b = ev.currentTarget;
        b.disabled = true;
        const n = note.querySelector('textarea').value.trim();
        try { await api.post('/api/charges', { pid: p.pid, items, ...(n ? { note: n } : {}) }); close(true); } catch (e) { err.textContent = e.message; err.hidden = false; b.disabled = false; }
      },
    })],
  });
  if (sent) { toast(s.chargeSent, 'success'); patientsChanged(); }
  return !!sent;
}

export function nightsStayed(p, today = new Date()) {
  const raw = p.dt || p.timeIn;
  const day = raw ? new Date(`${String(raw).slice(0, 10)}T00:00`) : null;
  if (!day || isNaN(day)) return 1;
  const d = Math.round((new Date(today.getFullYear(), today.getMonth(), today.getDate()) - day) / 864e5);
  return d < 0 ? 1 : d + 1;
}

/** InpatientsCard: who is in, longest stay first, and who owes. */
export function inpatientsCard({ onOpen, onSeeAll, max = 8 }) {
  const list = activePatients().filter((p) => !p.discharged).sort((a, b) => nightsStayed(b) - nightsStayed(a));
  return dashCard({
    title: `${s.inpatients} (${list.length})`, icon: 'hotel_rounded',
    action: onSeeAll && list.length > max ? linkButton(s.seeAll, onSeeAll) : null,
    child: !list.length ? h('div.muted', { style: { fontSize: '13px' } }, s.noInpatients)
      : h('div', list.slice(0, max).map((p) => h('button.inpatient-row', { type: 'button', onclick: () => onOpen(p) },
        h('div', { style: { flex: 1, minWidth: 0, textAlign: 'start' } },
          h('div.ellipsis', { style: { fontWeight: 700, fontSize: '13px' } }, p.pName || p.pid),
          h('div.muted.ellipsis', { style: { fontSize: '11.5px' } }, [p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : null, s.nightsStayed(nightsStayed(p))].filter(Boolean).join(' · '))),
        patientMarks({ ...p, hasDocuments: false })))),
  });
}

export const chargeListSep = () => (isArabic() ? '، ' : ', ');
