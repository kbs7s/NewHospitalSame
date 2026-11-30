// The blood bank (BloodBankScreen): dashboard, bags, the daily check,
// crossmatches, requests; and its settings, log and import pages.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, fab, emptyState, spinner } from '../ui.js';
import { state } from '../state.js';
import { perms } from '../perms.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { workHome, dashTop, kpiGrid, kpi, dashCard, appAlert } from '../dash.js';
import { greetingTitle } from './admin_home.js';
import { chip } from '../kit.js';
import { downloadCsv } from '../csv.js';
import { serverErrorText } from '../server_errors.js';
import { isArabic } from '../i18n.js';
import {
  GROUPS, COMPONENTS, NEEDS_XM, CHECK_RESULTS, groupChip, bagTile, crossmatchTile, requestTile, bagDialog, addBagDialog,
  crossmatchDialog, issueDialog, issueCrossmatchDialog, emergencyDialog, inStock, stockLevelColor, dayStr,
} from '../blood.js';
import { printBloodStock, printBloodStockReport } from '../print/blood.js';

export function render(el, ctx) {
  if (ctx.name === 'blood-settings') return settingsPage(el, ctx);
  if (ctx.name === 'blood-log') return logPage(el, ctx);
  if (ctx.name === 'blood-import') return importPage(el, ctx);
  return bankPage(el, ctx);
}

const TABS = () => [
  [s.bloodTabDashboard, 'space_dashboard_outlined'], [s.bloodTabBags, 'inventory_2_outlined'], [s.bloodTabCheck, 'fact_check_outlined'],
  [s.bloodTabCrossmatch, 'link_rounded'], [s.bloodTabRequests, 'assignment_outlined'],
];
const pagePad = (...kids) => h('div', { style: { maxWidth: '1100px', margin: '0 auto', padding: '16px 16px 96px', width: '100%' } }, kids);
const sheetHead = (ctx, title, actions) => h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title), actions ? h('div.head-actions', actions) : null);

function bankPage(el, ctx) {
  let tab = 0;
  const band = h('div.band.with-tabs.compact');
  const body = h('div');
  const fabHost = h('div');
  if (ctx.layer) el.append(sheetHead(ctx, s.bloodBank));
  el.append(band, body, fabHost);
  const select = (i) => { tab = i; draw(); };
  const changed = () => draw();
  function draw() {
    put(band, h('div.band-tabs-row', h('div.band-tabs', TABS().map(([label, ic], i) => h(`button.band-tab${i === tab ? '.on' : ''}`, { type: 'button', onclick: () => select(i) }, icon(ic), h('span', label))))));
    put(fabHost);
    const view = h('div');
    put(body, view);
    [dashboardView, bagsView, checkView, crossmatchView, requestsView][tab](view, { changed, select, ctx, fabHost });
  }
  draw();
}

// ------------------------------------------------------------ dashboard
async function dashboardView(el, { changed, select, ctx }) {
  put(el, spinner());
  let d;
  try { d = await api.get('/api/blood/dashboard'); } catch (e) { return put(el, h('div.empty', s.couldNotLoad(e.message))); }
  const work = perms.canWorkBlood();
  const check = d.todayCheck;
  const stock = d.stock || {};
  const openRequests = Math.round(d.openRequests || 0);
  const act = async (fn) => { if (await fn()) changed(); };
  const scan = h('input', { type: 'text', placeholder: ' ' });
  scan.addEventListener('keydown', async (e) => {
    if (e.key !== 'Enter') return;
    const no = scan.value.trim();
    if (!no) return;
    let bag = null;
    try { bag = await api.get(`/api/blood/units/by-no/${encodeURIComponent(no)}`); } catch (x) { if (x.status !== 404 && !/404|not.?found/i.test(x.message)) { toast(s.actionFailed(x.message), 'error'); return; } }
    scan.value = '';
    let ok = false;
    if (!bag) { if (!work) return toast(s.bagNotFound(no)); ok = await addBagDialog(no); }
    else if (work && bag.usable && bag.status === 'available') ok = NEEDS_XM.includes(bag.component) ? await crossmatchDialog({ bag }) : await issueDialog(bag);
    else if (work && bag.status === 'reserved' && bag.crossmatch?.id != null) ok = await issueCrossmatchDialog(bag.crossmatch.id, bag.unitNo, bag.crossmatch.patientName);
    else await bagDialog(bag);
    if (ok) changed();
  });
  const showStock = () => dialog({ wide: true, content: () => stockMatrix(stock), actions: (close) => [button(s.close || 'Close', { kind: 'text', onClick: () => close() })] });
  put(el, workHome({
    summary: [
      dashTop({ title: greetingTitle(state.user.username), subtitle: `${s.bloodBank}  ·  ${s.longDate(new Date())}`, pillLabel: s.bagsInStock, pillValue: String(d.available) }),
      kpiGrid([
        kpi({ value: d.available, label: s.bagsInStock, onClick: () => select(1) }),
        kpi({ value: d.reserved, label: s.heldWaiting, onClick: () => select(3) }),
        kpi({ value: d.soon, label: s.expiringSoon, onClick: () => select(1) }),
        kpi({ value: openRequests, label: s.bloodTabRequests, onClick: () => select(4) }),
      ]),
    ],
    actionsTitle: s.deptWork,
    groups: [{
      actions: [
        ...(work ? [
          { label: s.addBag, icon: 'add_circle_outline_rounded', primary: true, add: true, onClick: () => act(() => addBagDialog()) },
          { label: s.newCrossmatch, icon: 'link_rounded', add: true, onClick: () => act(() => crossmatchDialog()) },
          { label: s.bloodEmergency, icon: 'emergency_rounded', color: 'var(--surgery)', onClick: () => act(() => emergencyDialog()) },
        ] : []),
        { label: s.todaysCheck, icon: 'fact_check_outlined', caption: !check ? s.checkNotDone : `${check.fridge} °C${check.freezer == null ? '' : ` · ${check.freezer} °C`}`, color: !check ? 'var(--surgery)' : 'var(--success)', onClick: () => select(2) },
        { label: s.bloodTabBags, icon: 'inventory_2_outlined', caption: `${s.bagsInStock}: ${d.available}`, onClick: () => select(1) },
        { label: s.bloodTabRequests, icon: 'assignment_outlined', badge: openRequests, onClick: () => select(4) },
        { label: s.bloodMatrix, icon: 'grid_on_rounded', onClick: showStock },
        { label: s.bloodPrintStock, icon: 'print_outlined', onClick: () => printBloodStock(stock) },
        { label: s.chargeRequest, icon: 'request_quote_outlined', onClick: () => import('../charges.js').then((m) => m.chargeRequestDialog()) },
      ],
    }],
    actionsFooter: h('div', h('label.field.has-prefix', h('span.field-prefix', icon('qr_code_scanner_rounded', 22)), scan, h('span.field-label', s.scanBox)),
      h('div.muted', { style: { fontSize: '12px', marginTop: '4px' } }, s.scanBoxHint)),
    notices: (d.alerts || []).map((a) => appAlert({ kind: a.kind === 'bad' ? 'error' : 'warning', icon: a.kind === 'bad' ? 'error_outline_rounded' : 'warning_amber_rounded', text: s.bloodAlert(a) })),
    listTitle: s.waitingCrossmatches, listIcon: 'link_rounded', listCount: (d.waiting || []).length,
    list: h('div',
      !(d.waiting || []).length ? h('div.faint', s.noWaiting) : d.waiting.map((x) => crossmatchTile(x, { onChanged: changed })),
      h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center', margin: '16px 0 8px' } }, icon('low_priority_rounded', 18, 'var(--warning)'), h('b', s.useFirst)),
      !(d.useFirst || []).length ? h('div.faint', s.noBags) : d.useFirst.map((u) => bagTile(u, { onChanged: changed, dense: true }))),
  }));
}

function stockMatrix(stock) {
  return dashCard({
    title: s.bloodMatrix, icon: 'grid_on_rounded', iconColor: 'var(--surgery)',
    child: h('div', { style: { overflowX: 'auto' } }, h('table.stock-matrix',
      h('tr', h('th', s.componentLabel), GROUPS.map((g) => h('th', { dir: 'ltr' }, g)), h('th', s.total)),
      COMPONENTS.map((comp) => {
        const row = stock[comp] || {};
        let total = 0;
        const cells = GROUPS.map((g) => {
          const cell = row[g] || {};
          const n = Math.round(cell.n || 0);
          total += n;
          const color = stockLevelColor(cell.level || 'ok');
          return h('td', h('div.stock-cell', { style: { color, background: `color-mix(in srgb, ${color} 12%, transparent)` } }, String(n)));
        });
        return h('tr', h('td.name', s.component(comp)), cells, h('td', h('b', String(total))));
      }))),
  });
}

// ------------------------------------------------------------ bags
function bagsView(el, { changed, fabHost }) {
  let status = 'stock';
  let group = '';
  let component = '';
  let q = '';
  let bags = null;
  let error = null;
  const work = perms.canWorkBlood();
  const list = h('div');
  const menu = (label, opts, value, onChange) => {
    const sel = h('select', opts.map(([v, t]) => h('option', { value: v }, t)));
    sel.value = value;
    sel.onchange = () => { onChange(sel.value); load(); };
    return h('label.field.field-select.dense', { style: { width: '170px' } }, sel, h('span.field-label', label), h('span.field-caret', icon('expand_more', 20)));
  };
  const search = h('input', { type: 'text', placeholder: ' ' });
  search.addEventListener('keydown', (e) => { if (e.key === 'Enter') { q = search.value.trim(); load(); } });
  const csvBtn = iconButton('table_view_outlined', { title: s.exportExcel, onClick: () => csv() });
  put(el, pagePad(
    h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'flex-end' } },
      h('label.field.has-prefix.dense', { style: { width: '220px' } }, h('span.field-prefix', icon('search_rounded', 22)), search, h('span.field-label', s.search)),
      menu(s.status, [['stock', s.bagsInStock], ...['available', 'reserved', 'expired', 'flagged', 'issued', 'discarded'].map((x) => [x, s.bagState(x)]), ['all', s.allStatuses]], status, (v) => { status = v; }),
      menu(s.bloodGroup, [['', s.allGroups], ...GROUPS.map((g) => [g, g])], group, (v) => { group = v; }),
      menu(s.componentLabel, [['', s.allComponents], ...COMPONENTS.map((c) => [c, s.component(c)])], component, (v) => { component = v; }),
      csvBtn,
      iconButton('print_outlined', { title: s.stockReport, onClick: stockPdf })),
    h('div', { style: { height: '12px' } }), list));
  if (work) put(fabHost, fab(s.addBag, 'add_rounded', async () => { if (await addBagDialog()) changed(); }));
  async function load() {
    try {
      const all = await api.get('/api/blood/units', { status: status === 'stock' ? null : status, group: group || null, component: component || null, q: q || null });
      bags = status === 'stock' ? all.filter(inStock) : all;
      error = null;
    } catch (e) { error = e.message; }
    draw();
  }
  function draw() {
    csvBtn.disabled = !bags || !bags.length;
    if (error) return put(list, h('div', s.couldNotLoad(error)));
    if (!bags) return put(list, spinner());
    if (!bags.length) return put(list, h('div', { style: { height: '260px' } }, emptyState('bloodtype_outlined', s.noBags)));
    put(list, bags.map((u) => bagTile(u, { onChanged: changed })), h('div.faint', { style: { fontSize: '12px' } }, String(bags.length)));
  }
  function csv() {
    const stamp = new Date().toISOString().split('.')[0].replace(/:/g, '-');
    downloadCsv(`blood-bags-${stamp}`, [s.unitNo, s.componentLabel, s.bloodGroup, s.status, s.expiryDate, s.collectedOn, s.volumeMl, s.placeLabel, s.sourceLabel, s.receivedOn, s.issuedLabel, s.wardLabel, s.receivedByNurse],
      bags.map((u) => [u.unitNo, s.component(u.component), u.group, s.bagState(u.state), u.expiry, u.collectedOn, u.volume, u.location, u.source, u.receivedOn,
        u.status === 'issued' ? `${u.issuedName || ''} ${u.issuedPid || ''} ${fmtDateTime(u.issuedAt)}` : '', u.issuedWard, u.issuedToNurse]));
    toast(s.csvSaved(`blood-bags-${stamp}.csv`), 'success');
  }
  async function stockPdf() {
    try {
      const all = (await api.get('/api/blood/units')).filter(inStock);
      const settings = await api.get('/api/blood/settings');
      printBloodStockReport(all, settings);
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }
  draw();
  load();
}

// ------------------------------------------------------------ daily check
async function checkView(el, { changed }) {
  put(el, spinner());
  let bags; let checks; let st = { fridgeMin: 2, fridgeMax: 6, freezerMax: -18 };
  try {
    bags = (await api.get('/api/blood/units')).filter(inStock);
    checks = await api.get('/api/blood/checks');
    try { st = { ...st, ...(await api.get('/api/blood/settings')) }; } catch { /* defaults */ }
  } catch (e) { return put(el, h('div.empty', s.couldNotLoad(e.message))); }
  const work = perms.canWorkBlood();
  const results = {};
  const today = checks.find((x) => x.day === dayStr());
  const num = (v) => { const t = String(v).trim().replace(',', '.').replace('−', '-'); return t === '' || isNaN(Number(t)) ? null : Number(t); };
  const fridge = h('input', { type: 'text', inputMode: 'decimal', dir: 'ltr', placeholder: ' ' });
  const freezer = h('input', { type: 'text', inputMode: 'decimal', dir: 'ltr', placeholder: ' ' });
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  const outFridge = (x) => x.fridge != null && (x.fridge < st.fridgeMin || x.fridge > st.fridgeMax);
  const outFreezer = (x) => x.freezer != null && x.freezer > st.freezerMax;
  const save = async (e) => {
    const f = num(fridge.value);
    if (f == null) { err.textContent = serverErrorText('fridge_required', {}, isArabic()) || 'fridge'; err.hidden = false; return; }
    const b = e.currentTarget;
    b.disabled = true;
    try {
      const r = await api.post('/api/blood/checks', { fridge: f, freezer: freezer.value.trim() ? num(freezer.value) : null, results: Object.entries(results).map(([unitId, result]) => ({ unitId: Number(unitId), result })) });
      toast(s.checkSaved(Math.round(r.bags), (r.problems || []).length), 'success');
      changed();
    } catch (x) { err.textContent = x.message; err.hidden = false; b.disabled = false; }
  };
  put(el, pagePad(
    h('div.muted', s.dailyCheckHint),
    h('div', { style: { height: '8px' } }),
    today ? h('div.card.blood-tile', { style: { background: 'var(--success-tint)', padding: '12px' } }, icon('check_circle_rounded', 24, 'var(--success)'), h('div', h('b', s.todaysCheck), h('div.muted', s.checkDoneBy(fmtDateTime(today.doneAt), today.doneBy))))
      : h('div.card.blood-tile', { style: { background: 'var(--surgery-tint)', padding: '12px' } }, icon('error_outline_rounded', 24, 'var(--surgery)'), h('b', s.checkNotDone)),
    work ? h('div', { style: { marginTop: '12px' } }, sectionCard({
      title: s.bloodTabCheck, icon: 'thermostat_rounded',
      children: [
        h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '16px' } },
          h('div', { style: { width: '220px' } }, h('label.field', fridge, h('span.field-label', s.fridgeTemp)), h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, `${st.fridgeMin} – ${st.fridgeMax} °C`)),
          h('div', { style: { width: '220px' } }, h('label.field', freezer, h('span.field-label', s.freezerTemp)), h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, s.freezerHint))),
        h('div', { style: { height: '12px' } }),
        !bags.length ? h('div.faint', s.noBags) : bags.map((u) => {
          const sel = h('select', CHECK_RESULTS.map((r) => h('option', { value: r }, s.checkResult(r))));
          sel.onchange = () => { if (sel.value === 'ok') delete results[u.id]; else results[u.id] = sel.value; };
          return h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', padding: '3px 0' } }, groupChip(u.group),
            h('span.ellipsis', { style: { flex: 1 } }, `${u.unitNo} · ${s.component(u.component)}`),
            h('label.field.field-select.dense', { style: { width: '170px' } }, sel, h('span.field-caret', icon('expand_more', 20))));
        }),
        err,
        h('div', { style: { textAlign: 'end', marginTop: '12px' } }, button(s.saveCheck, { icon: 'check_rounded', onClick: save })),
      ],
    })) : null,
    h('div', { style: { marginTop: '12px' } }, sectionCard({
      title: s.previousChecks, icon: 'history_rounded',
      children: !checks.length ? h('div.faint', s.noBloodYet) : checks.map((x) => h('div', { style: { padding: '6px 0' } },
        h('div', `${x.day}   `, h('span', { style: { color: outFridge(x) ? 'var(--surgery)' : null, fontWeight: outFridge(x) ? 800 : null } }, `${s.fridge} ${x.fridge ?? '-'} °C`),
          x.freezer != null ? h('span', { style: { color: outFreezer(x) ? 'var(--surgery)' : null, fontWeight: outFreezer(x) ? 800 : null } }, `  ·  ${s.freezer} ${x.freezer} °C`) : null),
        h('div.muted', { style: { fontSize: '12.5px' } }, [`${x.bags} ${s.bloodTabBags}`, (x.problems || []).length ? `${s.problemsLabel}: ${x.problems.map((p) => `${p.unitNo} ${s.checkResult(String(p.reason))}`).join(', ')}` : null, `${x.doneBy} · ${fmtDateTime(x.doneAt)}`].filter(Boolean).join('  ·  ')))),
    }))));
}

// ------------------------------------------------------------ crossmatches
async function crossmatchView(el, { changed }) {
  put(el, spinner());
  let all;
  try { all = await api.get('/api/blood/crossmatches'); } catch (e) { return put(el, h('div.empty', s.couldNotLoad(e.message))); }
  const waiting = all.filter((x) => x.status === 'reserved');
  put(el, pagePad(
    h('div.muted', s.xmHint),
    perms.canWorkBlood() ? h('div', { style: { marginTop: '8px' } }, button(s.newCrossmatch, { icon: 'add_rounded', onClick: async () => { if (await crossmatchDialog()) changed(); } })) : null,
    h('div', { style: { height: '12px' } }),
    sectionCard({ title: s.waitingCrossmatches, icon: 'link_rounded', children: !waiting.length ? h('div.faint', s.noWaiting) : waiting.map((x) => crossmatchTile(x, { onChanged: changed })) }),
    h('div', { style: { height: '12px' } }),
    sectionCard({ title: s.crossmatchHistory, icon: 'history_rounded', children: all.length === waiting.length ? h('div.faint', s.noBloodYet) : all.filter((x) => x.status !== 'reserved').map((x) => crossmatchTile(x, { onChanged: changed })) })));
}

// ------------------------------------------------------------ requests
function requestsView(el, { changed, ctx }) {
  let status = 'open';
  let list = null;
  let error = null;
  const host = h('div');
  const chips = h('div.chips');
  put(el, pagePad(chips, h('div', { style: { height: '12px' } }), host));
  const load = async () => {
    try { list = await api.get('/api/blood/requests', { status }); error = null; } catch (e) { error = e.message; }
    draw();
  };
  function draw() {
    put(chips, ['open', 'done', 'cancelled', 'all'].map((x) => chip(x === 'all' ? s.allStatuses : s.requestStatus(x), status === x, () => { status = x; list = null; draw(); load(); })));
    if (error) return put(host, h('div', s.couldNotLoad(error)));
    if (!list) return put(host, spinner());
    if (!list.length) return put(host, h('div', { style: { height: '240px' } }, emptyState('assignment_outlined', s.noRequests)));
    put(host, list.map((r) => requestTile(r, { onChanged: changed, openPatient: (pid) => ctx.openScreen('patient', { pid }) })));
  }
  draw();
  load();
}

// ------------------------------------------------------------ settings
function settingsPage(el, ctx) {
  let st = null;
  let minComponent = 'RBC';
  const fields = {};
  const fmt = (v) => (v == null ? '' : String(v));
  const f = (key, value) => (fields[key] ||= Object.assign(h('input', { type: 'text', dir: 'ltr', placeholder: ' ' }), { value: fmt(value) }));
  const num = (key, value, label) => h('label.field.dense', { style: { width: '150px' } }, f(key, value), h('span.field-label', label));
  const saveBtn = button(s.save, { kind: 'text', icon: 'check_rounded', onClick: () => save() });
  const body = h('div');
  el.append(sheetHead(ctx, s.bloodSettings, saveBtn), body);
  const minFor = (c, g) => Math.round(st?.minStock?.[c]?.[g] || 0);
  async function load() {
    try { st = await api.get('/api/blood/settings'); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); }
    draw();
  }
  async function save() {
    const i = (k, fb) => { const v = parseInt(fields[k]?.value.trim() ?? '', 10); return Number.isNaN(v) ? fb : v; };
    const d = (k, fb) => { const v = Number((fields[k]?.value.trim() ?? '').replace(',', '.').replace('−', '-')); return fields[k]?.value.trim() && !Number.isNaN(v) ? v : fb; };
    const changes = {
      shelfDays: Object.fromEntries(COMPONENTS.map((c) => [c, i(`shelf-${c}`, st.shelfDays?.[c] ?? 0)])),
      warnDays: Object.fromEntries(COMPONENTS.map((c) => [c, i(`warn-${c}`, st.warnDays?.[c] ?? 0)])),
      minStock: Object.fromEntries(COMPONENTS.map((c) => [c, Object.fromEntries(GROUPS.map((g) => [g, i(`min-${c}-${g}`, minFor(c, g))]))])),
      fridgeMin: d('fridgeMin', st.fridgeMin ?? 2), fridgeMax: d('fridgeMax', st.fridgeMax ?? 6), freezerMax: d('freezerMax', st.freezerMax ?? -18),
      xmValidHours: i('xmValidHours', st.xmValidHours ?? 72),
    };
    saveBtn.disabled = true;
    try { st = await api.put('/api/blood/settings', changes); toast(s.saved, 'success'); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    saveBtn.disabled = false;
  }
  function draw() {
    saveBtn.disabled = !st;
    if (!st) return put(body, spinner());
    const wrap = (...k) => h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '10px' } }, k);
    const minChips = h('div.chips', COMPONENTS.map((c) => chip(s.component(c), minComponent === c, () => { minComponent = c; draw(); })));
    put(body, pagePad(
      sectionCard({ title: s.shelfDays, icon: 'hourglass_empty_rounded', children: wrap(COMPONENTS.map((c) => num(`shelf-${c}`, st.shelfDays?.[c], s.component(c)))) }),
      h('div', { style: { height: '12px' } }),
      sectionCard({ title: s.warnDays, icon: 'notification_important_outlined', children: wrap(COMPONENTS.map((c) => num(`warn-${c}`, st.warnDays?.[c], s.component(c)))) }),
      h('div', { style: { height: '12px' } }),
      sectionCard({ title: s.minStockTitle, icon: 'inventory_outlined', children: [h('div.muted', { style: { fontSize: '12.5px', marginBottom: '6px' } }, s.minStockHint), minChips, h('div', { style: { height: '8px' } }), wrap(GROUPS.map((g) => num(`min-${minComponent}-${g}`, minFor(minComponent, g), g)))] }),
      h('div', { style: { height: '12px' } }),
      sectionCard({ title: s.fridge, icon: 'thermostat_rounded', children: wrap(num('fridgeMin', st.fridgeMin, s.fridgeMin), num('fridgeMax', st.fridgeMax, s.fridgeMax), num('freezerMax', st.freezerMax, s.freezerMax), num('xmValidHours', st.xmValidHours, s.xmValidHours)) })));
  }
  draw();
  load();
}

// ------------------------------------------------------------ log
function logPage(el, ctx) {
  let rows = null;
  let q = '';
  const list = h('div');
  const search = h('input.box', { type: 'text', placeholder: s.search, oninput: (e) => { q = e.target.value.toLowerCase(); draw(); } });
  el.append(sheetHead(ctx, s.bloodLog), pagePad(search, h('div', { style: { height: '8px' } }), list));
  const draw = () => {
    if (!rows) return put(list, spinner());
    const shown = rows.filter((r) => `${r.unitNo || ''} ${r.pid || ''} ${r.username} ${r.details || ''}`.toLowerCase().includes(q));
    if (!shown.length) return put(list, h('div', { style: { height: '240px' } }, emptyState('history_rounded', s.noBloodYet)));
    put(list, shown.map((r) => h('div.card.card-pad', { style: { marginBottom: '6px', padding: '8px 14px' } },
      h('b', [s.bloodAction(String(r.action)), r.unitNo, r.pid].filter(Boolean).join('  ·  ')),
      h('div.muted', { style: { fontSize: '12.5px', whiteSpace: 'pre-line' } }, [r.details || null, `${r.username} · ${fmtDateTime(r.at)}`].filter(Boolean).join('\n')))));
  };
  draw();
  api.get('/api/blood/log').then((r) => { rows = r; draw(); }).catch(() => { rows = []; draw(); });
}

// ------------------------------------------------------------ import
function importPage(el, ctx) {
  let data = null;
  let preview = null;
  let done = null;
  let file = null;
  let error = null;
  let busy = false;
  const body = h('div');
  el.append(sheetHead(ctx, s.bloodImport), body);
  const pick = () => {
    const input = h('input', { type: 'file', accept: '.json' });
    input.onchange = async () => {
      const f = input.files[0];
      if (!f) return;
      busy = true; error = null; preview = null; done = null; file = f.name; draw();
      try {
        try { data = JSON.parse(await f.text()); } catch { throw new Error(serverErrorText('blood_import_invalid', {}, isArabic()) || 'invalid'); }
        preview = await api.post('/api/blood/import', { data, dryRun: true });
      } catch (e) { error = e.message; }
      busy = false; draw();
    };
    input.click();
  };
  const run = async () => {
    busy = true; draw();
    try { done = await api.post('/api/blood/import', { data, dryRun: false }); preview = null; } catch (e) { error = e.message; }
    busy = false; draw();
  };
  function draw() {
    const p = done || preview;
    const line = (k, v) => h('div', { style: { display: 'flex', padding: '2px 0' } }, h('span', { style: { flex: 1 } }, k), h('b', String(v ?? 0)));
    const pickBtn = button(s.chooseBackupFile, { kind: 'outlined', icon: 'upload_file_rounded', onClick: pick });
    pickBtn.disabled = busy;
    put(body, pagePad(
      h('div.muted', s.bloodImportHint), h('div.muted', { style: { fontWeight: 700 } }, s.importNever),
      h('div', { style: { marginTop: '12px' } }, pickBtn),
      file ? h('div.muted', { style: { marginTop: '6px' } }, file) : null,
      error ? h('div', { style: { color: 'var(--surgery)', marginTop: '8px' } }, error) : null,
      p ? h('div', { style: { marginTop: '12px' } }, sectionCard({
        title: done ? s.saved : s.importPreviewTitle, icon: done ? 'check_circle_rounded' : 'preview_outlined',
        children: [
          line(s.bloodTabBags, p.units),
          ['available', 'reserved', 'issued', 'discarded'].map((st) => line(`   ${s.bagState(st)}`, p.statuses?.[st] ?? 0)),
          line(s.bagExistsSkipped, p.skippedExisting), line(s.invalidRows, p.invalid), line(s.bloodTabCheck, p.checks),
          line(s.bloodTabCrossmatch, p.crossmatches), line(s.patientsMatched, p.patientsMatched), line(s.patientsAsText, p.patientsAsText),
          preview ? h('div', { style: { textAlign: 'end', marginTop: '12px' } }, Object.assign(button(s.bloodImportNow, { icon: 'download_done_rounded', onClick: run }), { disabled: busy || (p.units === 0 && p.checks === 0) })) : null,
        ],
      })) : null));
  }
  draw();
}
