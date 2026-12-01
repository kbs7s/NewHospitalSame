// The operating room (theatre_screens.dart): the board of who is in, the
// patients to bring in, the closed records, one record with its team and
// the items used, the item list with its print settings; and the A5 form.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, emptyState, spinner, confirmDialog } from '../ui.js';
import { state } from '../state.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { metricCards, dashTop } from '../dash.js';
import { greetingTitle } from './admin_home.js';
import { downloadCsv } from '../csv.js';
import * as H from '../print/house.js';
import { printFlow, PAPER, previewOf, page as printPage } from '../print/engine.js';
import { setTabCount } from '../app.js';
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
  // The archive's count on its tab, as the program's tab shows it.
  api.page('/api/theatre/records', { status: 'closed' }, 0, 1).then((p) => setTabCount('theatre-records', p.total)).catch(() => {});
  const pages = { 'theatre-patients': patientsPage, 'theatre-records': recordsPage, 'theatre-record': recordPage, 'theatre-supplies': suppliesPage };
  return (pages[ctx.name] || boardPage)(el, ctx);
}

// ------------------------------------------------------------ the A5 form
const tr = (en, ar) => (s.isArabic ? ar : en);

/** The A5 form's parts, for printing and for the live preview. */
function theatreForm(r, st, orientation) {
  const landscape = (orientation || st.orientation) === 'landscape';
  const size = landscape ? [210, 148] : PAPER.a5;
  const hs = H.hs(size);
  const accent = H.CLINICAL;
  const title = String(st.formTitle || '').trim() || s.theatreFormTitle;
  const hospital = String(st.hospital || '').trim() || hospitalName();
  const dots = '..........................';
  const v = (x) => (String(x ?? '').trim() ? String(x).trim() : dots);
  const opWhen = `${r.opDay || ''}  ${r.opTime || ''}`.trim();
  const children = [
    H.header({ hospital, logo: logoUrl(), badge: title, sub: String(st.unit || '').trim() || s.printSubTheatre, refs: [`#${r.number}`, opWhen], accent, s: hs }),
    H.card([[s.patientName, v(nameOf(r))], [s.theatreOperation, v(r.operation)], [s.theatreSurgeon, v(r.surgeon)], [s.theatreRoom, v(r.theatre)], [s.theatreAnaesthetist, v(r.anaesthetist)], [s.theatreAssistant, v(r.assistant)], [s.theatreWorkers, v(r.workers)], [s.theatreOrNurse, v(r.orNurse)]], hs),
    H.table({
      headers: [s.isArabic ? 'ت' : '#', s.theatreItem, s.theatreCount, s.theatreNote], widths: ['22pt', '3fr', '40pt', '2.4fr'], centered: [0, 2], bold: [1, 2], accent, s: hs,
      rows: (r.items || []).length ? r.items.map((it, i) => [String(i + 1), it.name, String(it.count), it.note || '']) : [['', s.theatreNoItems, '', '']],
      foot: ['', `${s.theatreTotal} (${(r.items || []).length})`, String(pieces(r)), ''],
    }),
    String(st.footer || '').trim() ? H.note(null, String(st.footer).trim(), hs, { accent, rtl: s.isArabic }) : null,
    H.signs([[s.theatreSigAnaesthetistAssistant, r.sigAnaesthetistAssistant], [s.theatreSigOrganizer, r.sigOrganizer], [s.theatreSigSurgeonAssistant, r.sigSurgeonAssistant]], hs),
  ];
  return { children, size, title: `${title} ${r.number}`, watermark: H.watermark(hospital, accent, hs) };
}

const theatreSettings = () => api.get('/api/theatre/settings').catch(() => ({}));

export async function printTheatreForm(r, orientation) {
  const f = theatreForm(r, await theatreSettings(), orientation);
  printFlow(f.children, { size: f.size, margin: 6, title: f.title, watermark: f.watermark });
}

/** The program's "A5 preview & print": the slip as it prints, portrait or landscape. */
async function previewTheatreForm(r) {
  const st = await theatreSettings();
  let orientation = st.orientation === 'landscape' ? 'landscape' : 'portrait';
  const stage = h('div.or-preview');
  const seg = h('div.segmented');
  const paint = () => {
    const f = theatreForm(r, st, orientation);
    put(stage, previewOf(printPage({ size: f.size, margin: 6, children: f.children })));
    put(seg, ...[['portrait', tr('A5 portrait', 'A5 عمودي'), 'crop_portrait_rounded'], ['landscape', tr('A5 landscape', 'A5 أفقي'), 'crop_landscape_rounded']].map(([v, l, ic]) =>
      h(`button.seg${orientation === v ? '.on' : ''}`, { type: 'button', onclick: () => { orientation = v; paint(); } }, icon(ic, 18), l)));
  };
  paint();
  await dialog({
    title: tr(`A5 slip ${s.theatreFormNo(r.number)}`, `معاينة وطباعة الوصل ${s.theatreFormNo(r.number)}`),
    content: () => h('div', { style: { width: '640px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '12px' } }, seg, stage),
    actions: (close) => [button(s.closePane, { kind: 'text', onClick: () => close() }), button(tr('Print the A5 slip', 'طباعة الوصل A5 الآن'), { icon: 'print_outlined', onClick: () => { printTheatreForm(r, orientation); close(); } })],
  });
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
// The program's "live theatres board": the counts, a quick card to put a
// patient in hospital on the board, the filters, and a card per patient
// with Start / End / Dispense and the items issued as chips with − and +.
function boardPage(el, ctx) {
  let records = null;
  let error = null;
  let filter = 'all';
  let query = '';
  let home = null;
  let patients = null;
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
      const first = !records;
      records = [...running, ...waiting.filter((w) => w.waiting), ...done];
      error = null;
      // A refresh keeps what is being typed in the quick card and the search.
      if (!first) { drawKpis(); drawList(); for (const [k, n] of segCounts) n.textContent = String(count(k)); return; }
    } catch (e) { if (!background) error = e.message; }
    draw();
  }
  const segCounts = new Map();
  const loadPatients = () => api.get('/api/theatre/patients').then((p) => { patients = p; drawQuick(); }).catch(() => { patients = []; drawQuick(); });
  const replace = (r) => { const i = records.findIndex((x) => x.id === r.id); if (i >= 0) records[i] = r; drawList(); drawKpis(); for (const [k, n] of segCounts) n.textContent = String(count(k)); };
  const run = async (fn) => { try { replace(await fn()); } catch (e) { toast(s.actionFailed(e.message), 'error'); load(); } };
  const open = (r) => ctx.openScreen('theatre-record', { id: r.id, onClose: () => load() });
  const stop = (fn) => (e) => { e.stopPropagation(); fn(); };

  function card(r) {
    const st = boardState(r);
    const items = r.items || [];
    const where = [r.theatre ? `${s.theatreRoom} ${r.theatre}` : null, r.surgeon ? s.drName(r.surgeon) : null].filter(Boolean).join(' • ');
    const pill = h(`span.or-pill.${st}`, st === 'running' ? `${s.theatreBoardState(st)} (${String(r.opTime || fmtDateTime(r.startedAt).slice(-5))})` : s.theatreBoardState(st));
    const act = (label, cls, enabled, fn) => h(`button.or-act.${cls}${enabled ? '' : '.off'}`, { type: 'button', disabled: !enabled, onclick: stop(fn) }, label);
    return h(`div.or-card.${st}`, { onclick: () => open(r) },
      h('div.or-card-head',
        h('div', { style: { flex: 1, minWidth: 0 } },
          h('div.or-card-title', h('span.or-no', { dir: 'ltr' }, `#${r.number}`), h('b', nameOf(r))),
          h('div.or-card-meta', r.operation ? h('b', r.operation) : null, r.operation && where ? ' • ' : null, where || null,
            r.roomNumber ? h('span.faint', ` • ${s.roomFloorShort(r.roomNumber, r.floor)}`) : null)),
        iconButton('print_outlined', { title: tr('A5 slip', 'وصل A5'), onClick: stop(() => previewTheatreForm(r)) })),
      h('div.or-card-row', pill, h('span.or-count', tr(`${items.length} items (${pieces(r)} pcs)`, `${items.length} مواد (${pieces(r)} قطعة)`))),
      h('div.or-acts',
        act(s.theatreStart, 'start', st === 'waiting', () => run(() => api.post(`/api/theatre/records/${r.id}/start`, {}))),
        act(s.endSurgery, 'end', st === 'running', async () => { const d = await endSurgery(r); if (d) replace(d); }),
        act(tr('Dispense item', 'صرف مادة'), 'add', isOpen(r), async () => { const n = await itemPicker(r); if (n) replace(n); })),
      st === 'waiting' ? h('button.or-remove', { type: 'button', onclick: stop(async () => { try { await api.del(`/api/theatre/records/${r.id}`); } catch (e) { toast(s.actionFailed(e.message), 'error'); } load(); loadPatients(); }) }, s.theatreRemoveFromBoard) : null,
      h('div.or-used',
        h('span.or-used-label', tr('Issued:', 'المصروف:')),
        !items.length ? h('span.faint', s.theatreNoItems) : items.map((i) => h('span.or-chip', { title: i.note || '' },
          h('span', i.name), h('b.or-chip-n', String(i.count)),
          isOpen(r) ? [
            h('button.or-chip-btn.plus', { type: 'button', title: '+', onclick: stop(() => run(() => api.put(`/api/theatre/records/${r.id}/items/${i.id}`, { count: i.count + 1 }))) }, '+'),
            h('button.or-chip-btn.minus', { type: 'button', title: '−', onclick: stop(() => run(() => (i.count - 1 < 1 ? api.del(`/api/theatre/records/${r.id}/items/${i.id}`) : api.put(`/api/theatre/records/${r.id}/items/${i.id}`, { count: i.count - 1 })))) }, '−'),
          ] : null))));
  }

  // The quick card: a patient in hospital (not already on the board), the operation, surgeon and theatre.
  const quickHost = h('div');
  const quick = { pid: '', operation: '', surgeon: '', theatre: '' };
  function drawQuick() {
    const free = (patients || []).filter((p) => p.openRecordId == null && p.waitingRecordId == null);
    const pick = h('select.box', h('option', { value: '' }, patients == null ? s.loading || '…' : tr('-- Patient in hospital --', '-- اختر المريض من الردهات --')),
      free.map((p) => h('option', { value: p.pid }, `${p.patientName || p.pid}${p.roomNumber ? ` — ${s.roomFloorShort(p.roomNumber, p.floor)}` : ''}`)));
    pick.value = quick.pid;
    const inp = (k, ph) => { const i = h('input.box', { type: 'text', placeholder: ph, value: quick[k] }); i.addEventListener('input', () => { quick[k] = i.value; }); return i; };
    const opIn = inp('operation', tr('Operation…', 'نوع العملية الجراحية...'));
    const sgIn = inp('surgeon', tr('Surgeon…', 'اسم الطبيب الجراح...'));
    const thIn = inp('theatre', tr('Theatre…', 'الصالة...'));
    pick.onchange = () => {
      quick.pid = pick.value;
      const p = free.find((x) => x.pid === pick.value);
      if (p) { quick.operation = opIn.value = opIn.value || p.operation || ''; quick.surgeon = sgIn.value = sgIn.value || p.doctorName || ''; }
    };
    const add = async () => {
      if (!quick.pid) { pick.focus(); return toast(tr('Choose the patient', 'اختر المريض أولاً'), 'error'); }
      const fields = Object.fromEntries(['operation', 'surgeon', 'theatre'].map((k) => [k, quick[k].trim()]).filter(([, v]) => v));
      try {
        await api.post('/api/theatre/records', { pid: quick.pid, ...fields, waiting: true });
        toast(s.theatreOnBoard(free.find((x) => x.pid === quick.pid)?.patientName || quick.pid), 'success');
        Object.assign(quick, { pid: '', operation: '', surgeon: '', theatre: '' });
        load(); loadPatients();
      } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    };
    put(quickHost, h('div.card.or-quick',
      h('div.or-quick-head', h('b', tr('Put a patient on the theatres board', 'إدراج مريض جديد في صالات العمليات')),
        h('span.muted', tr('Added at once, waiting to start; issue items and start from the card', 'يُضاف فوراً للوحة لصرف المواد والتحكم بحالة العملية'))),
      h('div.or-quick-row', pick, opIn, sgIn, thIn, button(tr('Add to the theatres', 'إضافة للصالات'), { icon: 'add_rounded', onClick: add }))));
  }

  const kpiHost = h('div');
  const listHost = h('div');
  const filterHost = h('div');
  const count = (st) => (records || []).filter((r) => boardState(r) === st).length;
  function drawKpis() {
    if (!records) return;
    const tile = (label, value, tone, ic) => h(`div.or-kpi.${tone}`, h('div', h('div.or-kpi-label', label), h('div.or-kpi-value', String(value))), h('span.or-kpi-icon', icon(ic, 22)));
    put(kpiHost, h('div.or-kpis',
      tile(s.theatreKpiRunning, count('running'), 'green', 'monitor_heart_outlined'),
      tile(s.theatreKpiWaiting, count('waiting'), 'amber', 'hourglass_top_rounded'),
      tile(s.theatreKpiDone, count('done'), 'slate', 'task_alt_rounded'),
      tile(s.theatreKpiPieces, records.reduce((a, r) => a + pieces(r), 0), 'blue', 'inventory_2_outlined')));
  }
  function drawList() {
    if (!records) return;
    const qq = query.trim().toLowerCase();
    const list = records.filter((r) => (filter === 'all' || boardState(r) === filter) && (!qq || [nameOf(r), r.pid, r.operation, r.surgeon, r.theatre].some((v) => String(v || '').toLowerCase().includes(qq))));
    put(listHost, !records.length ? h('div', { style: { height: '320px' } }, emptyState('masks_outlined', s.noneInTheatre, s.noneInTheatreHint))
      : !list.length ? h('div', { style: { height: '200px' } }, emptyState('filter_alt_off_outlined', s.noMatches)) : h('div.or-grid', list.map(card)));
  }
  function drawFilters() {
    const filters = { all: tr('All patients', 'كل المرضى'), running: tr('Running', 'العمليات الجارية'), waiting: tr('Waiting', 'قيد الانتظار'), done: tr('Done', 'المكتملة') };
    const search = h('input', { type: 'text', placeholder: tr('Search by patient, operation or surgeon…', 'بحث باسم المريض أو العملية أو الجراح...'), value: query });
    search.addEventListener('input', () => { query = search.value; drawList(); });
    put(filterHost, h('div.card.or-filters',
      h('div.or-seg', Object.entries(filters).map(([k, label]) => h(`button${filter === k ? '.on' : ''}`, { type: 'button', onclick: () => { filter = k; drawFilters(); drawList(); } }, label, k !== 'all' && records ? (() => { const n = h('span.or-seg-n', String(count(k))); segCounts.set(k, n); return n; })() : null))),
      h('label.search-box', { style: { width: '320px', maxWidth: '100%' } }, icon('search_rounded'), search)));
  }
  function draw() {
    if (error && !records) return put(el, h('div.empty', s.couldNotLoad(error)));
    if (!records) return put(el, spinner());
    put(el, h('div.or-page',
      own && home && Object.keys(home.metrics || {}).length ? [dashTop({ title: greetingTitle(state.user.username), subtitle: `${s.roleLabel('Theatre')}  ·  ${s.longDate(new Date())}` }), metricCards(home.metrics, home.series || {}, home.alerts || 0)] : null,
      kpiHost, quickHost, filterHost, listHost,
      h('div', button(s.chargeRequest, { kind: 'outlined', icon: 'request_quote_outlined', onClick: () => import('../charges.js').then((m) => m.chargeRequestDialog()) }))));
    drawKpis(); drawQuick(); drawFilters(); drawList();
  }
  if (own) api.get('/api/home-stats').then((r) => { home = r; draw(); }).catch(() => {});
  draw();
  load();
  loadPatients();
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
// The program's "operations archive": a table of the saved forms.
function recordsPage(el, ctx) {
  let records = null;
  let total = 0;
  let hasMore = false;
  let error = null;
  let query = '';
  let t;
  const q = h('input', { type: 'text', placeholder: tr('Search by patient, form number, operation or surgeon…', 'ابحث باسم المريض، رقم الوصل، نوع العملية، أو اسم الجراح...') });
  q.addEventListener('input', () => { query = q.value; clearTimeout(t); t = setTimeout(load, 300); });
  const list = h('div');
  const csv = () => {
    downloadCsv('theatre-records', [tr('Form no.', 'رقم الوصل'), s.patientName, s.theatreOperation, s.theatreSurgeon, s.theatreRoom, s.theatreDate, s.theatreTime, tr('Items', 'المواد'), tr('Pieces', 'القطع'), tr('Issued', 'المصروفات')],
      records.map((r) => [r.number, nameOf(r), r.operation || '', r.surgeon || '', r.theatre || '', r.opDay || '', r.opTime || '', (r.items || []).length, pieces(r), (r.items || []).map((i) => `${i.name} (${i.count})`).join('، ')]));
    toast(s.csvSaved('theatre-records.csv'), 'success');
  };
  el.append(h('div.or-page', h('div.card.or-table-card',
    h('div.or-card-head2',
      h('div', h('b.or-h', tr('Saved operation forms', 'سجل استمارات العمليات المحفوظة')),
        h('div.muted', { style: { fontSize: '12px' } }, tr('Every ended operation with its items: open, reprint the A5 slip or export.', 'كافة استمارات المرضى المنتهية مع موادها: يمكن فتحها، إعادة طباعة الوصل، أو التصدير.'))),
      button(tr('Export (CSV)', 'تصدير Excel (CSV)'), { kind: 'outlined', small: true, icon: 'file_download_outlined', onClick: () => records?.length && csv() })),
    h('label.search-box', icon('search_rounded'), q), list)));
  async function load() {
    try { const p = await api.page('/api/theatre/records', { status: 'closed', q: query.trim() || null }, 0, 100); records = p.items; total = p.total; hasMore = p.hasMore; error = null; if (!query.trim()) setTabCount('theatre-records', total); } catch (e) { error = e.message; }
    draw();
  }
  async function more() {
    try { const p = await api.page('/api/theatre/records', { status: 'closed', q: query.trim() || null }, records.length, 100); records = records.concat(p.items); hasMore = p.hasMore; draw(); } catch (e) { error = e.message; draw(); }
  }
  function draw() {
    if (error && !records) return put(list, h('div.empty', s.couldNotLoad(error)));
    if (!records) return put(list, spinner());
    if (!records.length) return put(list, h('div', { style: { height: '280px' } }, emptyState('folder_open_outlined', s.noTheatreRecords)));
    const openIt = (r) => ctx.openScreen('theatre-record', { id: r.id, onClose: load });
    put(list, h('div.or-table-wrap', h('table.or-table',
      h('thead', h('tr', [tr('Form no.', 'رقم الوصل'), s.patientName, s.theatreOperation, tr('Surgeon / theatre', 'الجراح / الصالة'), tr('Date and time', 'التاريخ والوقت'), tr('Items issued', 'المواد المصروفة'), tr('Actions', 'الإجراءات')].map((x) => h('th', x)))),
      h('tbody', records.map((r) => h('tr.click', { onclick: () => openIt(r) },
        h('td', h('b.or-no-text', { dir: 'ltr' }, `#${r.number}`)),
        h('td', h('b', nameOf(r))),
        h('td', r.operation || '—'),
        h('td', r.surgeon ? s.drName(r.surgeon) : '—', r.theatre ? h('span.faint', ` (${r.theatre})`) : null),
        h('td.or-mono', { dir: 'ltr' }, `${r.opDay || ''} ${r.opTime || ''}`.trim()),
        h('td.or-mono', tr(`${(r.items || []).length} (${pieces(r)} pcs)`, `${(r.items || []).length} (${pieces(r)} قطعة)`)),
        h('td', h('div.or-row-acts',
          h('button.or-mini.open', { type: 'button', onclick: (e) => { e.stopPropagation(); openIt(r); } }, tr('Open', 'فتح')),
          h('button.or-mini.slip', { type: 'button', onclick: (e) => { e.stopPropagation(); previewTheatreForm(r); } }, tr('A5 slip', 'وصل A5'))))))))),
    h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(records.length, total)), hasMore ? button(s.loadMore, { kind: 'outlined', small: true, onClick: more }) : null));
  }
  draw();
  load();
}

// ------------------------------------------------------------ one record
// The program's "preparation form": the patient and team, the items
// table with − / count / + and a note per item, the signatures.
function recordPage(el, ctx) {
  let r = null;
  let error = null;
  let busy = false;
  let dirty = false;
  let supplies = [];
  api.get('/api/theatre/supplies').then((x) => { supplies = x; if (r) draw(); }).catch(() => {});
  const inputs = Object.fromEntries(HEADER_KEYS.map((k) => [k, h('input.box', { type: k === 'opDay' ? 'date' : k === 'opTime' ? 'time' : 'text' })]));
  Object.values(inputs).forEach((i) => i.addEventListener('input', () => { if (!dirty) { dirty = true; drawTop(); } }));
  const top = h('div');
  const body = h('div');
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.theatreFormTitle)), h('div.or-page', top, body));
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
    busy = true; drawTop();
    try { r = await fn(); error = null; if (fields) { HEADER_KEYS.forEach((k) => { inputs[k].value = r[k] || ''; }); dirty = false; } } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    busy = false;
    draw();
  }
  const saveFields = () => run(() => api.put(`/api/theatre/records/${r.id}`, Object.fromEntries(HEADER_KEYS.map((k) => [k, inputs[k].value.trim()]))), true);
  const editable = () => r && (isOpen(r) || state.user.role === 'Admin');
  function drawTop() {
    if (!r) return put(top);
    const ed = editable();
    const st = boardState(r);
    put(top, h('div.card.or-topbar',
      h('div.or-topbar-info',
        h(`span.or-pill.${st}`, h('span.or-dot'), st === 'done' ? tr('Ended form', 'استمارة منتهية') : st === 'waiting' ? tr('Waiting to start', 'بانتظار البدء') : tr('Active preparation form', 'استمارة تجهيز نشطة')),
        h('span.or-mono', { dir: 'ltr' }, `#${r.number}`),
        h('span.muted', { style: { fontSize: '12px' } }, [r.pid, r.roomNumber ? s.roomFloorShort(r.roomNumber, r.floor) : null, r.startedAt && !r.waiting ? s.theatreStartedAt(fmtDateTime(r.startedAt)) : null, r.endedAt ? `${s.theatreEnded} ${fmtDateTime(r.endedAt)}` : null].filter(Boolean).join('  ·  '))),
      h('div.or-topbar-acts',
        ed && dirty ? Object.assign(button(tr('Save the form', 'حفظ الاستمارة'), { icon: 'save_outlined', onClick: saveFields }), { disabled: busy }) : null,
        button(tr('A5 preview & print', 'معاينة وطباعة A5'), { kind: dirty ? 'outlined' : 'filled', icon: 'print_outlined', onClick: async () => { if (dirty && ed) await saveFields(); previewTheatreForm(r); } }),
        r.waiting && isOpen(r) ? Object.assign(h('button.btn', { type: 'button', style: { background: 'var(--success)', color: '#fff' }, onclick: () => run(() => api.post(`/api/theatre/records/${r.id}/start`, {})) }, icon('play_arrow_rounded', 18), h('span', s.theatreStart)), { disabled: busy }) : null,
        isOpen(r) && !r.waiting ? Object.assign(h('button.btn', { type: 'button', style: { background: 'var(--surgery)', color: '#fff' }, onclick: async () => {
          if (dirty) await saveFields();
          const d = await endSurgery(r);
          if (d) show(d, true);
        } }, icon('logout_rounded', 18), h('span', s.endSurgery)), { disabled: busy }) : null)),
      busy ? h('div.progress-line') : null);
  }
  async function addItem(name) {
    name = String(name || '').trim();
    if (!name) return;
    const known = supplies.some((x) => x.name.toLowerCase() === name.toLowerCase());
    await run(async () => {
      if (!known) { try { supplies = [...supplies, await api.post('/api/theatre/supplies', { name })]; } catch { /* already on the list, hidden */ } }
      return api.post(`/api/theatre/records/${r.id}/items`, { name, count: 1 });
    });
  }
  function draw() {
    if (!r) return put(body, error ? h('div.empty', s.couldNotLoad(error)) : spinner());
    const ed = editable();
    Object.values(inputs).forEach((i) => { i.readOnly = !ed; });
    const f = (label, child, req) => h('label.or-field', h('span', label, req ? ' *' : ''), child);
    const ro = (v) => h('input.box', { type: 'text', value: v || '', readOnly: true, tabIndex: -1 });
    const items = r.items || [];
    // Adding: type to search the list (Enter adds), or pick from the quick list, or add a new item.
    const dl = h('datalist', { id: `or-supplies-${r.id}` }, supplies.map((x) => h('option', { value: x.name })));
    const find = h('input.box', { type: 'text', list: dl.id, placeholder: tr('Search or pick a surgical item from the list…', 'ابحث أو اختر مادة جراحية من القائمة...') });
    find.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); addItem(find.value); } });
    find.addEventListener('change', () => { if (supplies.some((x) => x.name === find.value)) addItem(find.value); });
    const quickSel = h('select.box', h('option', { value: '' }, tr('-- Or pick from the quick list --', '-- أو اختر مباشرة من القائمة السريعة --')), supplies.map((x) => h('option', { value: x.name }, x.name)));
    quickSel.onchange = () => { const v = quickSel.value; quickSel.value = ''; addItem(v); };
    const stepper = (item) => {
      const n = h('input.or-step-n', { type: 'number', min: '1', value: String(item.count), disabled: !ed || busy });
      n.addEventListener('change', () => { const v = Math.max(1, Math.min(9999, parseInt(n.value, 10) || 1)); if (v !== item.count) run(() => api.put(`/api/theatre/records/${r.id}/items/${item.id}`, { count: v })); });
      return h('div.or-step',
        h('button', { type: 'button', disabled: !ed || busy || item.count <= 1, onclick: () => run(() => api.put(`/api/theatre/records/${r.id}/items/${item.id}`, { count: item.count - 1 })) }, '−'),
        n,
        h('button', { type: 'button', disabled: !ed || busy, onclick: () => run(() => api.put(`/api/theatre/records/${r.id}/items/${item.id}`, { count: item.count + 1 })) }, '+'));
    };
    const noteIn = (item) => {
      const i = h('input.box.dense', { type: 'text', value: item.note || '', placeholder: tr('Size, type, details…', 'قياس، نوع، تفاصيل...'), readOnly: !ed });
      i.addEventListener('change', () => { const v = i.value.trim(); if (v !== (item.note || '')) run(() => api.put(`/api/theatre/records/${r.id}/items/${item.id}`, { note: v || null })); });
      return i;
    };
    const grid = (pairs) => h('div.or-form-grid', pairs);
    put(body,
      h('div.card.or-sec',
        h('div.or-sec-head', h('b.or-h', `1. ${tr('Patient and operation details', 'بيانات المريض وتفاصيل العملية الجراحية')}`), h('span.muted', tr('The case details, to document the items and the slip', 'سجل بيانات الحالة بدقة لتوثيق المصروفات والوصل'))),
        grid([
          f(s.patientName, ro(nameOf(r)), true), f(tr('Form no.', 'رقم الوصل'), h('input.box.or-mono', { type: 'text', value: r.number, readOnly: true, tabIndex: -1, dir: 'ltr' })), f(s.theatreOperation, inputs.operation, true),
          f(s.theatreDate, inputs.opDay), f(s.theatreTime, inputs.opTime), f(s.theatreSurgeon, inputs.surgeon), f(s.theatreRoom, inputs.theatre),
          f(s.theatreAnaesthetist, inputs.anaesthetist), f(s.theatreAssistant, inputs.assistant), f(s.theatreWorkers, inputs.workers), f(s.theatreOrNurse, inputs.orNurse),
        ])),
      h('div.card.or-sec',
        h('div.or-sec-head', h('b.or-h', `2. ${tr('Surgical items and supplies', 'جدول المصروفات والمستلزمات الجراحية')}`),
          h('div.or-tags', h('span.or-tag.blue', tr(`Items: ${items.length}`, `عدد المواد: ${items.length}`)), h('span.or-tag.green', tr(`Pieces: ${pieces(r)}`, `مجموع القطع: ${pieces(r)}`)))),
        ed ? h('div.or-add-row', dl, h('label.search-box', icon('search_rounded'), find), quickSel,
          button(tr('Add as typed', 'إضافة مخصصة'), { icon: 'add_rounded', onClick: () => addItem(find.value) })) : null,
        h('div.or-table-wrap', h('table.or-table.or-items',
          h('thead', h('tr', h('th', { style: { width: '40px' } }, s.isArabic ? 'ت' : '#'), h('th', tr('Item (surgical supply)', 'المصروفات (المادة الجراحية)')), h('th', { style: { width: '150px' } }, tr('Count issued', 'العدد المصروف')), h('th', tr('Notes (size / type / details)', 'ملاحظات (القياس / النوع / التفاصيل)')), ed ? h('th', { style: { width: '56px' } }, s.delete) : null)),
          h('tbody', !items.length ? h('tr', h('td', { colSpan: 5, style: { textAlign: 'center', padding: '22px' } }, h('span.faint', s.theatreNoItems)))
            : items.map((item, i) => h('tr',
              h('td.faint', String(i + 1)),
              h('td', h('b', item.name)),
              h('td', stepper(item)),
              h('td', noteIn(item)),
              ed ? h('td', iconButton('delete_outline_rounded', { title: s.delete, onClick: () => run(() => api.del(`/api/theatre/records/${r.id}/items/${item.id}`)) })) : null)))))),
      h('div.card.or-sec',
        h('div.or-sec-head', h('b.or-h', tr('Signatures', 'التواقيع والاعتمادات الرسمية'))),
        h('div.or-form-grid.three', [['sigAnaesthetistAssistant', s.theatreSigAnaesthetistAssistant], ['sigOrganizer', s.theatreSigOrganizer], ['sigSurgeonAssistant', s.theatreSigSurgeonAssistant]].map(([k, l]) => f(l, inputs[k])))));
    drawTop();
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
  el.append(h('div.or-page', tools, list));
  async function load() { try { supplies = await api.get('/api/theatre/supplies', { includeInactive: 'true' }); } catch { supplies = []; } draw(); }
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
  // The program's catalog: one item per line. Saving adds the new lines,
  // hides the items taken out (old forms keep them) and shows again a
  // hidden item that is typed back.
  let text = null;
  async function saveText() {
    const lines = [...new Set(String(text || '').split(/\r?\n/).map((x) => x.trim()).filter((x) => x && x.length <= 100))];
    const want = new Set(lines.map((x) => x.toLowerCase()));
    const byName = new Map(supplies.map((x) => [x.name.toLowerCase(), x]));
    let added = 0; let hidden = 0; let shown = 0;
    try {
      for (const name of lines) {
        const had = byName.get(name.toLowerCase());
        if (!had) { await api.post('/api/theatre/supplies', { name }); added++; } else if (!had.active) { await api.put(`/api/theatre/supplies/${had.id}`, { active: true }); shown++; }
      }
      for (const x of supplies) if (x.active && !want.has(x.name.toLowerCase())) { await api.put(`/api/theatre/supplies/${x.id}`, { active: false }); hidden++; }
      toast(tr(`Saved: ${added} added, ${shown} shown again, ${hidden} hidden`, `تم الحفظ: أُضيف ${added}، أُعيد ${shown}، أُخفي ${hidden}`), 'success');
    } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
    text = null;
    load();
  }
  function draw() {
    put(tools, h('div.card.or-cat-head',
      h('div', h('b.or-h', tr('Surgical supplies catalog', 'دليل وإدارة المستلزمات والمصروفات الجراحية')),
        h('div.muted', { style: { fontSize: '12px' } }, tr('The items offered in the lists and on the board: edit, add, import and export.', 'تحكم في قائمة المواد المتاحة في القوائم المنسدلة والصرف المباشر (تعديل، إضافة، استيراد وتصدير).'))),
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px' } },
        admin ? h('button.btn.btn-outlined', { type: 'button', style: { color: '#B45309', borderColor: '#FCD34D', background: '#FFFBEB' }, onclick: restore }, icon('settings_backup_restore_rounded', 18), h('span', s.theatreRestoreDefaults)) : null,
        Object.assign(button(s.theatreExportItems, { kind: 'outlined', icon: 'file_download_outlined', onClick: () => { downloadCsv('theatre-items', [s.name, s.showInList], supplies.map((x) => [x.name, x.active ? 1 : 0])); toast(s.csvSaved('theatre-items.csv'), 'success'); } }), { disabled: !supplies }),
        Object.assign(button(s.theatreImportItems, { kind: 'outlined', icon: 'file_upload_outlined', onClick: importCsv }), { disabled: !supplies }),
        admin ? button(s.theatrePrintSettings, { kind: 'outlined', icon: 'print_outlined', onClick: printSettings }) : null)));
    if (!supplies) return put(list, spinner());
    const active = supplies.filter((x) => x.active);
    const hidden = supplies.filter((x) => !x.active);
    if (text == null) text = active.map((x) => x.name).join('\n');
    const lines = () => String(text).split(/\r?\n/).filter((x) => x.trim()).length;
    const badge = h('span.or-tag.blue', tr(`${lines()} items`, `${lines()} مادة`));
    const area = h('textarea.box.or-cat-area', { rows: 16, spellcheck: false }, text);
    area.addEventListener('input', () => { text = area.value; badge.textContent = tr(`${lines()} items`, `${lines()} مادة`); });
    put(list, h('div.card.or-sec',
      h('div.or-sec-head', h('b', tr('The items (one per line):', 'قائمة المواد (مادة واحدة في كل سطر):')), badge),
      area,
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
        button(tr('Save and update the catalog', 'حفظ وتحديث دليل المواد'), { icon: 'save_outlined', onClick: saveText }),
        h('span.muted', { style: { fontSize: '12px' } }, tr('An item taken out is hidden, not deleted: earlier forms keep it.', 'المادة المحذوفة من القائمة تُخفى ولا تُمسح، وتبقى في الاستمارات السابقة.'))),
      hidden.length ? h('div.or-hidden', h('span.muted', tr('Hidden items (tap to show again):', 'مواد مخفية (اضغط لإعادتها):')),
        hidden.map((x) => h('button.or-chip', { type: 'button', onclick: async () => { try { await api.put(`/api/theatre/supplies/${x.id}`, { active: true }); text = null; load(); } catch (e) { toast(s.couldNotSave(e.message), 'error'); } } }, icon('add_rounded', 14), x.name))) : null));
  }
  draw();
  load();
}
