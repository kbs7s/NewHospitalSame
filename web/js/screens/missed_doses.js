// Missed doses (missed_doses_screen.dart): medication recorded as refused or
// not given between two days, for one room or all, with its print.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, iconButton, emptyState, spinner } from '../ui.js';
import { statusBadge } from './patient_detail.js';
import { printMissedDoses } from '../print/patient_list.js';

const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

export function render(el, ctx) {
  const now = new Date();
  let to = ymd(now);
  let from = ymd(new Date(now.getFullYear(), now.getMonth(), now.getDate() - 6));
  let room = '';
  let rooms = [];
  let rows = null;
  let error = null;
  const roomOf = () => rooms.find((x) => `${x.roomNumber}|${x.floor}` === room);
  const printBtn = iconButton('print_outlined', {
    title: s.printReport,
    onClick: () => { const r = roomOf(); printMissedDoses(rows || [], { period: `${from} – ${to}`, room: r ? `${r.roomNumber} / ${r.floor}` : null }); },
  });
  const body = h('div');
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.missedDoses), h('div.head-actions', printBtn)),
    h('div', { style: { maxWidth: '1000px', margin: '0 auto', padding: '20px', width: '100%' } }, body));
  async function load() {
    rows = null; error = null; draw();
    const r = roomOf();
    try {
      rows = await api.all('/api/reports/missed-doses', { from: new Date(`${from}T00:00`).toISOString(), to: new Date(new Date(`${to}T00:00`).getTime() + 864e5).toISOString(), room: r?.roomNumber || null, floor: r?.floor || null });
    } catch (e) { error = e.message; }
    draw();
  }
  function draw() {
    printBtn.disabled = rows == null;
    const date = (v, onChange) => { const i = h('input.box', { type: 'date', value: v, max: ymd(new Date()), style: { width: '160px' } }); i.onchange = () => { if (i.value) onChange(i.value); }; return i; };
    const sel = h('select.box', { style: { width: '200px' } }, h('option', { value: '' }, s.allRooms), rooms.map((r) => h('option', { value: `${r.roomNumber}|${r.floor}` }, `${s.room} ${r.roomNumber} · ${r.floor}`)));
    sel.value = room;
    sel.onchange = () => { room = sel.value; load(); };
    put(body, h('div.muted', s.missedDosesHint), h('div', { style: { height: '12px' } }),
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
        h('span.muted', `${s.dateFrom}:`), date(from, (v) => { from = v; if (to < from) to = from; load(); }),
        h('span.muted', `${s.dateTo}:`), date(to, (v) => { to = v; if (from > to) from = to; load(); }), sel),
      h('div', { style: { height: '12px' } }),
      error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : rows == null ? spinner()
        : !rows.length ? h('div', { style: { height: '300px' } }, emptyState('medication_outlined', s.noMissedDoses))
          : [h('b.muted', { style: { fontSize: '13px' } }, s.missedDosesCount(rows.length)), h('div', { style: { height: '8px' } }),
            rows.map((r) => h('div.card.card-pad', { style: { marginBottom: '8px' } },
              h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px' } }, h('b', { style: { flex: 1 } }, String(r.medication || '')), statusBadge(s.outcomeLabel(String(r.outcome)), r.outcome === 'refused' ? 'surgery' : 'warning', { dense: true })),
              h('div.muted', { style: { fontSize: '13px', marginTop: '4px' } }, [`${r.patientName || ''} (${r.pid})`, r.roomNumber ? `${s.room} ${r.roomNumber} · ${r.floor || ''}` : null].filter(Boolean).join('  ·  ')),
              h('div.faint', { style: { fontSize: '12.5px' } }, `${fmtDateTime(r.doneAt || r.dueAt)}  ·  ${s.byUser(String(r.doneBy || ''))}`),
              r.note ? h('div', { style: { fontSize: '13px', marginTop: '4px' } }, r.note) : null))]);
  }
  api.get('/api/rooms').then((r) => { rooms = r; draw(); }).catch(() => {});
  draw();
  load();
}
