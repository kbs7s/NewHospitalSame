// The operating room (theatre_screens.dart): the board of who is in, the
// patients to bring in, the closed records, one record with its team and
// the items used, the item list with its print settings; and the A5 form.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, fab, emptyState, spinner, confirmDialog } from '../ui.js';
import { state } from '../state.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { kpiGrid, kpi, summaryLayout, metricCards, dashTop } from '../dash.js';
import { greetingTitle } from './admin_home.js';
import { chip } from '../kit.js';
import { downloadCsv } from '../csv.js';
import * as H from '../print/house.js';
import { printFlow, PAPER } from '../print/engine.js';
import { hospitalName, logoUrl } from '../state.js';

const HEADER_KEYS = ['operation', 'opDay', 'opTime', 'surgeon', 'theatre', 'anaesthetist', 'assistant', 'workers', 'orNurse', 'sigAnaesthetistAssistant', 'sigOrganizer', 'sigSurgeonAssistant'];
const isOpen = (r) => r.status === 'open';
const boardState = (r) => (!isOpen(r) ? 'done' : r.waiting ? 'waiting' : 'running');
const nameOf = (r) => r.patientName || r.pid;
const pieces = (r) => (r.items || []).reduce((a, i) => a + i.count, 0);
const AMBER = '#D97706';
const head = (ctx, title, actions) => h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title), actions ? h('div.head-actions', actions) : null);
const today = () => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };

export function render(el, ctx) {
  const pages = { 'theatre-patients': patientsPage, 'theatre-records': recordsPage, 'theatre-record': recordPage, 'theatre-supplies': suppliesPage };
  return (pages[ctx.name] || boardPage)(el, ctx);
}

// ------------------------------------------------------------ the A5 form
export async function printTheatreForm(r) {
  let st = {};
  try { st = await api.get('/api/theatre/settings'); } catch { /* defaults */ }
  const landscape = st.orientation === 'landscape';
  const size = landscape ? [210, 148] : PAPER.a5;
  const hs = H.hs(size);
  const accent = H.CLINICAL;
  const title = String(st.formTitle || '').trim() || s.theatreFormTitle;
  const hospital = String(st.hospital || '').trim() || hospitalName();
  const dots = '..........................';
  const v = (x) => (String(x ?? '').trim() ? String(x).trim() : dots);
  const opWhen = `${r.opDay || ''}  ${r.opTime || ''}`.trim();
  printFlow([
    H.header({ hospital, logo: logoUrl(), badge: title, sub: String(st.unit || '').trim() || s.printSubTheatre, refs: [`#${r.number}`, opWhen], accent, s: hs }),
    H.card([[s.patientName, v(nameOf(r))], [s.theatreOperation, v(r.operation)], [s.theatreSurgeon, v(r.surgeon)], [s.theatreRoom, v(r.theatre)], [s.theatreAnaesthetist, v(r.anaesthetist)], [s.theatreAssistant, v(r.assistant)], [s.theatreWorkers, v(r.workers)], [s.theatreOrNurse, v(r.orNurse)]], hs),
    H.table({
      headers: [s.isArabic ? 'ت' : '#', s.theatreItem, s.theatreCount, s.theatreNote], widths: ['22pt', '3fr', '40pt', '2.4fr'], centered: [0, 2], bold: [1, 2], accent, s: hs,
      rows: (r.items || []).length ? r.items.map((it, i) => [String(i + 1), it.name, String(it.count), it.note || '']) : [['', s.theatreNoItems, '', '']],
      foot: ['', `${s.theatreTotal} (${(r.items || []).length})`, String(pieces(r)), ''],
    }),
    String(st.footer || '').trim() ? H.note(null, String(st.footer).trim(), hs, { accent, rtl: s.isArabic }) : null,
    H.signs([[s.theatreSigAnaesthetistAssistant, r.sigAnaesthetistAssistant], [s.theatreSigOrganizer, r.sigOrganizer], [s.theatreSigSurgeonAssistant, r.sigSurgeonAssistant]], hs),
  ], { size, margin: 6, title: `${title} ${r.number}`, watermark: H.watermark(hospital, accent, hs) });
}

async function endSurgery(r) {
  if (!(await confirmDialog(s.endSurgeryQ, s.endSurgeryBody(nameOf(r)), { ok: s.endSurgery }))) return null;
  try { return await api.post(`/api/theatre/records/${r.id}/end`, {}); } catch (e) { toast(s.actionFailed(e.message), 'error'); return null; }
}

/** showTheatreItemPicker: tap an item to add one; resolves to the record when anything changed. */
async function itemPicker(record) {
  let supplies;
  try { supplies = await api.get('/api/theatre/supplies'); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); return null; }
  let current = record;
  let changed = false;
  let busy = false;
  const q = h('input.box', { type: 'text', placeholder: s.search });
  const list = h('div', { style: { flex: 1, overflow: 'auto', marginTop: '8px' } });
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  const count = h('b.muted');
  const add = async (name, isNew) => {
    if (busy) return;
    busy = true;
    try {
      if (isNew) supplies = [...supplies, await api.post('/api/theatre/supplies', { name })];
      current = await api.post(`/api/theatre/records/${current.id}/items`, { name, count: 1 });
      changed = true;
      q.value = '';
      err.hidden = true;
    } catch (e) { err.textContent = e.message; err.hidden = false; }
    busy = false;
    draw();
  };
  const draw = () => {
    const t = q.value.trim();
    const shown = supplies.filter((x) => x.name.toLowerCase().includes(t.toLowerCase()));
    const counts = {};
    (current.items || []).forEach((i) => { counts[i.name] = (counts[i.name] || 0) + i.count; });
    put(list, !shown.length && t ? h('button.menu-item', { type: 'button', style: { color: 'var(--brand)', fontWeight: 700 }, onclick: () => add(t, true) }, icon('add_circle_outline_rounded', 20), h('span', s.theatreAddNew(t))) : null,
      h('div.chips', shown.map((x) => h(`button.chip${counts[x.name] ? '.on' : ''}`, { type: 'button', onclick: () => add(x.name) }, counts[x.name] ? h('span.theatre-count', String(counts[x.name])) : icon('add_rounded', 16), x.name))));
    count.textContent = s.theatreItemsCount((current.items || []).length, pieces(current));
  };
  q.addEventListener('input', draw);
  q.addEventListener('keydown', (e) => { if (e.key === 'Enter') { const shown = supplies.filter((x) => x.name.toLowerCase().includes(q.value.trim().toLowerCase())); if (shown.length === 1) add(shown[0].name); } });
  draw();
  await dialog({
    title: s.theatreAddItem,
    content: () => h('div', { style: { width: '520px', maxWidth: '100%', height: '520px', display: 'flex', flexDirection: 'column' } },
      h('b.muted', nameOf(record)), h('div.faint', { style: { fontSize: '12px', marginBottom: '8px' } }, s.theatreAddItemHint), q, list, err),
    actions: (close) => [count, button(s.closePane, { onClick: () => close() })],
  });
  return changed ? current : null;
}

/** _showFieldsDialog */
function fieldsDialog({ title, subtitle, fields, hint, toggle, action }) {
  const inputs = fields.map(([label, text]) => { const i = h('input', { type: 'text', placeholder: ' ', value: text }); return [i, h('label.field', i, h('span.field-label', label))]; });
  const cb = h('input', { type: 'checkbox' });
  if (toggle) cb.checked = toggle[1];
  if (inputs.length === 1 && hint) inputs[0][0].placeholder = hint;
  return dialog({
    title,
    content: (close) => {
      if (inputs.length === 1) inputs[0][0].addEventListener('keydown', (e) => { if (e.key === 'Enter') close([[inputs[0][0].value.trim()], cb.checked]); });
      return h('div', { style: { width: '420px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '12px', paddingTop: '6px' } },
        subtitle ? h('b', subtitle) : null, inputs.map(([, w]) => w), toggle ? h('label.switch-row', h('span', toggle[0]), h('span.switch', cb, h('span.switch-track'))) : null);
    },
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(action, { onClick: () => close([inputs.map(([i]) => i.value.trim()), cb.checked]) })],
  });
}

// ------------------------------------------------------------ the board
function boardPage(el, ctx) {
  let records = null;
  let error = null;
  let filter = 'all';
  let query = '';
  let home = null;
  const own = state.user.role === 'Theatre';
  async function load(background = false) {
    try {
      const running = await api.all('/api/theatre/records', { status: 'open' });
      let waiting = [];
      let done = [];
      try {
        waiting = await api.all('/api/theatre/records', { status: 'waiting' });
        done = await api.all('/api/theatre/records', { status: 'closed', from: today(), to: today() });
      } catch { /* older server */ }
      records = [...running, ...waiting.filter((w) => w.waiting), ...done];
      error = null;
    } catch (e) { if (!background) error = e.message; }
    draw();
  }
  const replace = (r) => { const i = records.findIndex((x) => x.id === r.id); if (i >= 0) records[i] = r; draw(); };
  const run = async (fn) => { try { replace(await fn()); } catch (e) { toast(s.actionFailed(e.message), 'error'); load(); } };
  const open = (r) => ctx.openScreen('theatre-record', { id: r.id, onClose: () => load() });
  function card(r) {
    const st = boardState(r);
    const tone = st === 'running' ? 'var(--success)' : st === 'waiting' ? AMBER : 'var(--text-muted)';
    const meta = [r.operation, r.surgeon ? s.drName(r.surgeon) : null, r.theatre ? `${s.theatreRoom}: ${r.theatre}` : null, r.roomNumber ? s.roomFloorShort(r.roomNumber, r.floor) : null].filter(Boolean).join('  ·  ');
    const step = (ic, fn) => h('button.theatre-step', { type: 'button', onclick: (e) => { e.stopPropagation(); fn(); } }, icon(ic, 16));
    const stop = (fn) => (e) => { e.stopPropagation(); fn(); };
    return h('div.card.theatre-card', { class: st === 'running' ? 'running' : '', onclick: () => open(r) },
      h('div', { style: { display: 'flex', alignItems: 'center', gap: '6px' } }, h('b', { style: { flex: 1, fontSize: '16px' } }, nameOf(r)),
        h('span.badge', { style: { background: `color-mix(in srgb, ${tone} 14%, transparent)`, color: tone } }, s.theatreBoardState(st)), statusBadge(s.theatreFormNo(r.number), 'brand', { dense: true })),
      meta ? h('div.muted', { style: { fontSize: '12.5px' } }, meta) : null,
      st !== 'waiting' ? h('div.faint', { style: { fontSize: '12px' } }, s.theatreStartedAt(fmtDateTime(r.startedAt).slice(-5))) : null,
      h('div', { style: { marginTop: '8px' } }, !(r.items || []).length ? h('div.faint', { style: { fontSize: '13px' } }, s.theatreNoItems) : r.items.map((i) => h('div', { style: { display: 'flex', alignItems: 'center', gap: '4px', padding: '2px 0' } },
        h('span.ellipsis', { style: { flex: 1, fontWeight: 600, fontSize: '13px' } }, `${i.name}${i.note ? ` (${i.note})` : ''}`),
        isOpen(r) ? [step('remove_rounded', () => run(() => (i.count - 1 < 1 ? api.del(`/api/theatre/records/${r.id}/items/${i.id}`) : api.put(`/api/theatre/records/${r.id}/items/${i.id}`, { count: i.count - 1 })))),
          h('b', { style: { width: '34px', textAlign: 'center' } }, String(i.count)), step('add_rounded', () => run(() => api.put(`/api/theatre/records/${r.id}/items/${i.id}`, { count: i.count + 1 })))]
          : h('b', `× ${i.count}`)))),
      h('div', { style: { display: 'flex', flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between', gap: '6px', marginTop: '8px' } },
        h('b.muted', { style: { fontSize: '12px' } }, s.theatreItemsCount((r.items || []).length, pieces(r))),
        h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '4px' } },
          st === 'waiting' ? h('button.btn.btn-text.btn-sm', { type: 'button', onclick: stop(async () => { try { await api.del(`/api/theatre/records/${r.id}`); } catch (e) { toast(s.actionFailed(e.message), 'error'); } load(); }) }, s.theatreRemoveFromBoard) : null,
          st === 'running' ? h('button.btn.btn-text.btn-sm', { type: 'button', onclick: stop(async () => { const d = await endSurgery(r); if (d) replace(d); }) }, icon('logout_rounded', 18), h('span', s.endSurgery)) : null,
          st === 'done' ? h('button.btn.btn-outlined.btn-sm', { type: 'button', onclick: stop(() => printTheatreForm(r)) }, icon('print_outlined', 18), h('span', s.printLabel)) : null,
          isOpen(r) ? h('button.btn.btn-outlined.btn-sm', { type: 'button', onclick: stop(async () => { const n = await itemPicker(r); if (n) replace(n); }) }, icon('add_rounded', 18), h('span', s.theatreAddItem)) : null,
          st === 'waiting' ? h('button.btn.btn-sm', { type: 'button', style: { background: 'var(--success)', color: '#fff' }, onclick: stop(() => run(() => api.post(`/api/theatre/records/${r.id}/start`, {}))) }, icon('play_arrow_rounded', 18), h('span', s.theatreStart)) : null)));
  }
  function draw() {
    if (error && !records) return put(el, h('div.empty', s.couldNotLoad(error)));
    if (!records) return put(el, spinner());
    const count = (st) => records.filter((r) => boardState(r) === st).length;
    const q = query.trim().toLowerCase();
    const shown = records.filter((r) => (filter === 'all' || boardState(r) === filter) && (!q || [nameOf(r), r.pid, r.operation, r.surgeon, r.theatre].some((v) => String(v || '').toLowerCase().includes(q))));
    const filters = { all: s.theatreFilterAll, running: s.theatreFilterRunning, waiting: s.theatreFilterWaiting, done: s.theatreFilterDone };
    const search = h('input', { type: 'text', placeholder: s.theatreBoardSearch, value: query });
    search.addEventListener('input', () => { query = search.value; drawList(); });
    const listHost = h('div');
    const drawList = () => {
      const qq = query.trim().toLowerCase();
      const list = records.filter((r) => (filter === 'all' || boardState(r) === filter) && (!qq || [nameOf(r), r.pid, r.operation, r.surgeon, r.theatre].some((v) => String(v || '').toLowerCase().includes(qq))));
      put(listHost, !records.length ? h('div', { style: { height: '360px' } }, emptyState('masks_outlined', s.noneInTheatre, s.noneInTheatreHint))
        : !list.length ? h('div', { style: { height: '200px' } }, emptyState('filter_alt_off_outlined', s.noMatches)) : h('div.theatre-grid', list.map(card)));
    };
    put(el, summaryLayout([
      own ? [dashTop({ title: greetingTitle(state.user.username), subtitle: `${s.roleLabel('Theatre')}  ·  ${s.longDate(new Date())}` }), home && Object.keys(home.metrics || {}).length ? metricCards(home.metrics, home.series || {}, home.alerts || 0) : null] : null,
      button(s.chargeRequest, { kind: 'outlined', icon: 'request_quote_outlined', onClick: () => import('../charges.js').then((m) => m.chargeRequestDialog()) }),
      kpiGrid([kpi({ label: s.theatreKpiRunning, value: count('running') }), kpi({ label: s.theatreKpiWaiting, value: count('waiting') }), kpi({ label: s.theatreKpiDone, value: count('done') }), kpi({ label: s.theatreKpiPieces, value: records.reduce((a, r) => a + pieces(r), 0) })]),
    ].flat().filter(Boolean), [
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
        h('div.chips', Object.entries(filters).map(([k, label]) => chip(k === 'all' ? label : `${label} (${count(k)})`, filter === k, () => { filter = k; draw(); }))),
        h('label.search-box', { style: { width: '300px' } }, icon('search_rounded'), search)),
      listHost,
    ]));
    drawList();
  }
  if (own) api.get('/api/home-stats').then((r) => { home = r; draw(); }).catch(() => {});
  draw();
  load();
  const timer = setInterval(() => { if (!document.hidden) load(true); }, 15000);
  return () => clearInterval(timer);
}

// ------------------------------------------------------------ patients to bring in
function patientsPage(el, ctx) {
  let patients = null;
  let error = null;
  let query = '';
  let t;
  const q = h('input', { type: 'text', placeholder: s.theatreSearchPatients });
  q.addEventListener('input', () => { query = q.value; clearTimeout(t); t = setTimeout(load, 300); });
  const list = h('div');
  el.append(h('div', { style: { padding: '16px 16px 96px' } }, h('label.search-box', icon('search_rounded'), q), h('div', { style: { height: '12px' } }), list));
  const openRecord = (id) => ctx.openScreen('theatre-record', { id, onClose: load });
  async function load() {
    try { patients = await api.get('/api/theatre/patients', { q: query.trim() || null }); error = null; } catch (e) { error = e.message; }
    draw();
  }
  async function enter(p) {
    const keys = ['theatre', 'operation', 'surgeon', 'anaesthetist'];
    const got = await fieldsDialog({ title: s.enterSurgery, subtitle: p.patientName || p.pid, fields: [[s.theatreRoom, ''], [s.theatreOperation, p.operation || ''], [s.theatreSurgeon, p.doctorName || ''], [s.theatreAnaesthetist, p.anaesthetist || '']], toggle: [s.theatreWaitFirst, false], action: s.enterSurgery });
    if (!got) return;
    try {
      const fields = Object.fromEntries(got[0].map((v, i) => [keys[i], v]).filter(([, v]) => v));
      const r = await api.post('/api/theatre/records', { pid: p.pid, ...fields, ...(got[1] ? { waiting: true } : {}) });
      if (r.waiting) { toast(s.theatreOnBoard(p.patientName || p.pid), 'success'); load(); } else openRecord(r.id);
    } catch (e) { toast(s.actionFailed(e.message), 'error'); load(); }
  }
  function draw() {
    if (error && !patients) return put(list, h('div.empty', s.couldNotLoad(error)));
    if (!patients) return put(list, spinner());
    if (!patients.length) return put(list, h('div', { style: { height: '320px' } }, emptyState('people_outline', s.noTheatrePatients)));
    put(list, h('div.theatre-grid', patients.map((p) => h('div.card.list-tile', { style: { background: p.openRecordId != null ? 'var(--surgery-tint)' : p.waitingRecordId != null ? `color-mix(in srgb, ${AMBER} 12%, transparent)` : null } },
      h('div', { style: { flex: 1, minWidth: 0 } },
        h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } }, h('b', p.patientName || p.pid),
          p.openRecordId != null ? statusBadge(s.inTheatreBadge, 'surgery', { dense: true }) : null,
          p.waitingRecordId != null ? h('span.badge', { style: { background: `color-mix(in srgb, ${AMBER} 14%, transparent)`, color: AMBER } }, s.theatreBoardState('waiting')) : null),
        h('div.muted', { style: { fontSize: '12.5px' } }, [p.pid, p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : null, p.doctorName ? s.drName(p.doctorName) : null, p.operation].filter(Boolean).join('  ·  '))),
      (p.openRecordId ?? p.waitingRecordId) == null ? button(s.enterSurgery, { icon: 'login_rounded', small: true, onClick: () => enter(p) })
        : button(s.openLabel, { kind: 'outlined', icon: 'assignment_outlined', small: true, onClick: () => openRecord(p.openRecordId ?? p.waitingRecordId) })))));
  }
  draw();
  load();
}

// ------------------------------------------------------------ closed records
function recordsPage(el, ctx) {
  let records = null;
  let total = 0;
  let hasMore = false;
  let error = null;
  let query = '';
  let t;
  const q = h('input', { type: 'text', placeholder: s.theatreSearchRecords });
  q.addEventListener('input', () => { query = q.value; clearTimeout(t); t = setTimeout(load, 300); });
  const list = h('div');
  el.append(h('div', { style: { padding: '16px 16px 96px', maxWidth: '1000px', margin: '0 auto', width: '100%' } }, h('label.search-box', icon('search_rounded'), q), h('div', { style: { height: '12px' } }), list));
  async function load() {
    try { const p = await api.page('/api/theatre/records', { status: 'closed', q: query.trim() || null }, 0, 100); records = p.items; total = p.total; hasMore = p.hasMore; error = null; } catch (e) { error = e.message; }
    draw();
  }
  async function more() {
    try { const p = await api.page('/api/theatre/records', { status: 'closed', q: query.trim() || null }, records.length, 100); records = records.concat(p.items); hasMore = p.hasMore; draw(); } catch (e) { error = e.message; draw(); }
  }
  function draw() {
    if (error && !records) return put(list, h('div.empty', s.couldNotLoad(error)));
    if (!records) return put(list, spinner());
    if (!records.length) return put(list, h('div', { style: { height: '320px' } }, emptyState('folder_open_outlined', s.noTheatreRecords)));
    put(list, records.map((r) => h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px' }, onclick: () => ctx.openScreen('theatre-record', { id: r.id, onClose: load }) },
      h('span.room-avatar', { style: { background: 'var(--brand-soft)', color: 'var(--brand)', borderRadius: '50%', fontSize: '11px', fontWeight: 800 } }, r.number),
      h('div', { style: { flex: 1, minWidth: 0 } }, h('b', nameOf(r)),
        h('div.muted', { style: { fontSize: '12.5px' } }, [`${r.opDay || ''} ${r.opTime || ''}`.trim(), r.operation, r.surgeon ? s.drName(r.surgeon) : null, s.theatreItemsCount((r.items || []).length, pieces(r))].filter(Boolean).join('  ·  '))),
      iconButton('print_outlined', { title: s.printLabel, onClick: (e) => { e.stopPropagation(); printTheatreForm(r); } }))),
    h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(records.length, total)), hasMore ? button(s.loadMore, { kind: 'outlined', small: true, onClick: more }) : null));
  }
  draw();
  load();
}

// ------------------------------------------------------------ one record
function recordPage(el, ctx) {
  let r = null;
  let error = null;
  let busy = false;
  let dirty = false;
  const inputs = Object.fromEntries(HEADER_KEYS.map((k) => [k, h('input', { type: 'text', placeholder: ' ' })]));
  Object.values(inputs).forEach((i) => i.addEventListener('input', () => { if (!dirty) { dirty = true; drawBar(); } }));
  const bar = h('div.inv-bottom', { style: { justifyContent: 'flex-end' } });
  const body = h('div', { style: { flex: 1 } });
  const title = h('h1', s.theatreFormTitle);
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), title, h('div.head-actions', iconButton('print_outlined', { title: s.printLabel, onClick: () => r && printTheatreForm(r) }))), body, bar);
  const show = (x, fields = false) => {
    r = x; error = null;
    if (fields) { HEADER_KEYS.forEach((k) => { inputs[k].value = r[k] || ''; }); dirty = false; }
    draw();
  };
  async function load() {
    try { show(await api.get(`/api/theatre/records/${ctx.params.id}`), true); } catch (e) { error = e.message; draw(); }
  }
  async function run(fn, fields = false) {
    if (busy) return;
    busy = true; drawBar();
    try { show(await fn(), fields); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    busy = false; drawBar();
  }
  const saveFields = () => run(() => api.put(`/api/theatre/records/${r.id}`, Object.fromEntries(HEADER_KEYS.map((k) => [k, inputs[k].value.trim()]))), true);
  const editable = () => r && (isOpen(r) || state.user.role === 'Admin');
  function drawBar() {
    if (!r || !editable()) return put(bar);
    put(bar, h('div', { style: { display: 'flex', gap: '8px' } },
      dirty ? Object.assign(button(s.save, { icon: 'save_outlined', onClick: saveFields }), { disabled: busy }) : null,
      isOpen(r) ? Object.assign(h('button.btn', { type: 'button', style: { background: 'var(--surgery)', color: '#fff' }, onclick: async () => {
        if (dirty) await saveFields();
        const d = await endSurgery(r);
        if (d) show(d, true);
      } }, icon('logout_rounded', 18), h('span', s.endSurgery)), { disabled: busy }) : null));
  }
  async function editNote(item) {
    const got = await fieldsDialog({ title: item.name, fields: [[s.theatreNote, item.note || '']], hint: s.theatreNoteHint, action: s.save });
    if (!got) return;
    const text = got[0][0];
    run(() => api.put(`/api/theatre/records/${r.id}/items/${item.id}`, { note: text || null }));
  }
  function draw() {
    if (!r) return put(body, error ? h('div.empty', s.couldNotLoad(error)) : spinner());
    title.textContent = `${s.theatreFormNo(r.number)} — ${nameOf(r)}`;
    const ed = editable();
    Object.values(inputs).forEach((i) => { i.readOnly = !ed; });
    const field = (k, label, width) => h('label.field.dense', { style: { width } }, inputs[k], h('span.field-label', label));
    const pairs = [['operation', s.theatreOperation], ['theatre', s.theatreRoom], ['opDay', s.theatreDate], ['opTime', s.theatreTime], ['surgeon', s.theatreSurgeon], ['anaesthetist', s.theatreAnaesthetist], ['assistant', s.theatreAssistant], ['workers', s.theatreWorkers], ['orNurse', s.theatreOrNurse]];
    const wide = window.innerWidth >= 700;
    put(body, h('div', { style: { maxWidth: '980px', margin: '0 auto', padding: '16px 16px 120px', display: 'flex', flexDirection: 'column', gap: '12px' } },
      h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px' } }, statusBadge(isOpen(r) ? s.theatreOpen : s.theatreEnded, isOpen(r) ? 'surgery' : 'success', { dense: true }),
        h('span.muted', { style: { fontSize: '12.5px' } }, [r.pid, r.roomNumber ? s.roomFloorShort(r.roomNumber, r.floor) : null, s.theatreStartedAt(fmtDateTime(r.startedAt)), r.endedAt ? `${s.theatreEnded} ${fmtDateTime(r.endedAt)}` : null].filter(Boolean).join('  ·  '))),
      busy ? h('div.progress-line') : null,
      sectionCard({ title: s.theatreTeam, icon: 'person_outline_rounded', children: h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '12px' } }, pairs.map(([k, l]) => field(k, l, wide ? '440px' : '100%'))) }),
      sectionCard({
        title: s.theatreItemsCount((r.items || []).length, pieces(r)), icon: 'vaccines_outlined',
        trailing: ed ? Object.assign(button(s.theatreAddItem, { icon: 'add_rounded', small: true, onClick: async () => { const n = await itemPicker(r); if (n) show(n); } }), { disabled: busy }) : null,
        children: !(r.items || []).length ? h('div.faint', { style: { fontSize: '13px' } }, s.theatreNoItems) : r.items.map((item, i) => h('div.theatre-item',
          h('b.muted', { style: { width: '28px', textAlign: 'center' } }, String(i + 1)),
          h('div', { style: { flex: 1, minWidth: 0 } }, h('b', item.name),
            h('div', { style: { fontSize: '12.5px', color: item.note ? 'var(--text-muted)' : 'var(--text-faint)', cursor: ed ? 'pointer' : null }, onclick: ed ? () => editNote(item) : null }, item.note || (ed ? s.theatreNoteHint : ''))),
          Object.assign(iconButton('remove_circle_outline_rounded', { title: '−', onClick: () => run(() => api.put(`/api/theatre/records/${r.id}/items/${item.id}`, { count: item.count - 1 })) }), { disabled: !ed || busy || item.count <= 1 }),
          h('b', { style: { width: '32px', textAlign: 'center', fontSize: '17px' } }, String(item.count)),
          Object.assign(iconButton('add_circle_rounded', { title: '+', onClick: () => run(() => api.put(`/api/theatre/records/${r.id}/items/${item.id}`, { count: item.count + 1 })) }), { disabled: !ed || busy }),
          ed ? iconButton('delete_outline_rounded', { title: s.delete, onClick: () => run(() => api.del(`/api/theatre/records/${r.id}/items/${item.id}`)) }) : null)),
      }),
      sectionCard({ title: s.theatreSignatures, icon: 'draw_outlined', children: h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '12px' } },
        [['sigAnaesthetistAssistant', s.theatreSigAnaesthetistAssistant], ['sigOrganizer', s.theatreSigOrganizer], ['sigSurgeonAssistant', s.theatreSigSurgeonAssistant]].map(([k, l]) => field(k, l, wide ? '290px' : '100%'))) })));
    drawBar();
  }
  draw();
  load();
}

// ------------------------------------------------------------ the item list
function suppliesPage(el, ctx) {
  let supplies = null;
  const admin = state.user.role === 'Admin';
  const tools = h('div');
  const list = h('div');
  el.append(h('div', { style: { maxWidth: '760px', margin: '0 auto', padding: '16px 16px 96px', width: '100%' } }, tools, h('div', { style: { height: '12px' } }), list), fab(s.theatreAddSupply, 'add_rounded', () => edit()));
  async function load() { try { supplies = await api.get('/api/theatre/supplies', { includeInactive: 'true' }); } catch { supplies = []; } draw(); }
  async function edit(x) {
    const got = await fieldsDialog({ title: x ? s.theatreEditSupply : s.theatreAddSupply, fields: [[s.name, x?.name || '']], toggle: x ? [s.showInList, x.active] : null, action: s.save });
    const text = got?.[0]?.[0] || '';
    if (!got || !text) return;
    try {
      const body = { ...(text !== x?.name ? { name: text } : {}), ...(x ? { active: got[1] } : {}) };
      if (x) await api.put(`/api/theatre/supplies/${x.id}`, body); else await api.post('/api/theatre/supplies', body);
      load();
    } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
  }
  async function importCsv() {
    const input = h('input', { type: 'file', accept: '.csv,.txt' });
    input.onchange = async () => {
      const f = input.files[0];
      if (!f) return;
      const have = new Set((supplies || []).map((x) => x.name.trim().toLowerCase()));
      const names = [];
      for (const line of (await f.text()).replace(/﻿/g, '').split(/\r?\n/)) {
        let name = line.split(',')[0].trim();
        if (name.startsWith('"') && name.endsWith('"') && name.length > 1) name = name.slice(1, -1).trim();
        if (!name || name === s.name || name.length > 100) continue;
        if (!have.has(name.toLowerCase())) { have.add(name.toLowerCase()); names.push(name); }
      }
      let added = 0;
      for (const n of names) { try { await api.post('/api/theatre/supplies', { name: n }); added++; } catch { /* skip */ } }
      toast(s.theatreItemsImported(added), 'success');
      load();
    };
    input.click();
  }
  async function restore() {
    if (!(await confirmDialog(s.theatreRestoreDefaults, s.theatreRestoreDefaultsBody, { ok: s.theatreRestoreDefaults }))) return;
    try { const r = await api.post('/api/theatre/supplies/defaults', {}); toast(s.theatreDefaultsRestored(r.added || 0), 'success'); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    load();
  }
  async function printSettings() {
    let st = {};
    try { st = await api.get('/api/theatre/settings'); } catch { /* defaults */ }
    const f = { hospital: st.hospital || '', formTitle: st.formTitle || '', unit: st.unit || '', footer: st.footer || '' };
    let landscape = st.orientation === 'landscape';
    const inp = (k, label) => { const i = h('input', { type: 'text', placeholder: ' ', value: f[k] }); i.addEventListener('input', () => { f[k] = i.value; }); return h('label.field', i, h('span.field-label', label)); };
    const seg = h('div.segmented.full');
    const drawSeg = () => put(seg, ...[[false, s.a5Portrait, 'crop_portrait_rounded'], [true, s.a5Landscape, 'crop_landscape_rounded']].map(([v, l, ic]) => h(`button.seg${landscape === v ? '.on' : ''}`, { type: 'button', onclick: () => { landscape = v; drawSeg(); } }, icon(ic, 18), l)));
    drawSeg();
    await dialog({
      title: s.theatrePrintSettings,
      content: () => h('div', { style: { width: '460px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '10px', paddingTop: '6px' } }, inp('hospital', s.theatrePrintHospital), inp('formTitle', s.theatrePrintTitle), inp('unit', s.theatrePrintUnit), inp('footer', s.theatrePrintFooter), seg),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close() }), button(s.save, { onClick: async () => {
        try { await api.put('/api/theatre/settings', { ...f, orientation: landscape ? 'landscape' : 'portrait' }); close(); toast(s.saved, 'success'); } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
      } })],
    });
  }
  function draw() {
    put(tools, h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px' } },
      admin ? h('button.btn.btn-outlined', { type: 'button', style: { color: '#B45309' }, onclick: restore }, icon('settings_backup_restore_rounded', 18), h('span', s.theatreRestoreDefaults)) : null,
      Object.assign(button(s.theatreExportItems, { kind: 'outlined', icon: 'file_download_outlined', onClick: () => { downloadCsv('theatre-items', [s.name, s.showInList], supplies.map((x) => [x.name, x.active ? 1 : 0])); toast(s.csvSaved('theatre-items.csv'), 'success'); } }), { disabled: !supplies }),
      Object.assign(button(s.theatreImportItems, { kind: 'outlined', icon: 'file_upload_outlined', onClick: importCsv }), { disabled: !supplies }),
      admin ? button(s.theatrePrintSettings, { kind: 'outlined', icon: 'print_outlined', onClick: printSettings }) : null));
    if (!supplies) return put(list, spinner());
    if (!supplies.length) return put(list, h('div', { style: { height: '50vh' } }, emptyState('vaccines_outlined', s.theatreNoItems)));
    put(list, supplies.map((x, i) => h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '4px', padding: '6px 12px' }, onclick: () => edit(x) },
      h('span.theatre-num', String(i + 1)),
      h('div', { style: { flex: 1 } }, h('b', { style: { color: x.active ? null : 'var(--text-muted)' } }, x.name), !x.active ? h('div.muted', { style: { fontSize: '12px' } }, s.inactive) : null))));
  }
  draw();
  load();
}
