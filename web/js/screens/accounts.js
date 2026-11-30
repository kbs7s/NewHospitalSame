// Accounts (accounts_screens.dart): the accountant's home, one sheet
// (operations, catheter, endoscopy, fracture materials), the lists and
// dues, the settings, the old program's import and the log.
import { api, ApprovalPending } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, toast, emptyState, spinner } from '../ui.js';
import { state, can } from '../state.js';
import { sectionCard } from './patient_detail.js';
import { workHome, dashTop, kpiGrid, kpi, dashTable, dashTag } from '../dash.js';
import { greetingTitle } from './admin_home.js';
import { actionBar, bigButton, quickRecall, askReason, sentForApproval } from '../kit.js';
import { serverErrorText } from '../server_errors.js';
import { isArabic } from '../i18n.js';
import { downloadCsv } from '../csv.js';
import { ACC_KINDS, OPS_KEYS, OPS_STAFF_ORDER, accNum, accSettings, accSheet, accMoney, arabicAmountWords } from '../accounts.js';
import { printAccSheet, printAccList } from '../print/accounts.js';

const today = () => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
const isAdmin = () => state.user.role === 'Admin';
const head = (ctx, title, actions) => h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title), actions ? h('div.head-actions', actions) : null);
const grid = (children, width = 220) => h('div.acc-grid', { style: { '--w': `${width}px` } }, children);

export function render(el, ctx) {
  switch (ctx.name) {
    case 'acc-sheet': return sheetPage(el, ctx);
    case 'acc-list': return listPage(el, ctx);
    case 'acc-settings': return settingsPage(el, ctx);
    case 'acc-import': return importPage(el, ctx);
    case 'acc-log': return logPage(el, ctx);
    default: return homePage(el, ctx);
  }
}

// ------------------------------------------------------------ home
function homePage(el, ctx) {
  let home = null;
  const n = (v) => Math.round(Number(v) || 0);
  const go = (name, params = {}) => ctx.openScreen(name, { ...params, onClose: load });
  async function load() {
    try { home = await api.get('/api/accounts/home'); } catch { /* older server */ }
    draw();
  }
  function draw() {
    const hm = home;
    const kindAll = (k) => n(hm?.byKind?.[k]?.all);
    const count = (k, fallback) => (hm ? s.dashSheetsCount(kindAll(k)) : fallback);
    const act = (title, hint, ic, onClick, extra = {}) => ({ label: title, caption: hint, icon: ic, onClick, ...extra });
    const trend = () => {
      const diff = n(hm.month) - n(hm.lastMonth);
      if (diff === 0) return h('span', s.dashSameAsLastMonth);
      return h('span', h('span', { style: { color: diff > 0 ? 'var(--success)' : 'var(--surgery)', fontWeight: 700 } }, diff > 0 ? `▲ +${diff}` : `▼ ${diff}`), `  ${s.dashVsLastMonth}`);
    };
    put(el, workHome({
      summary: [
        dashTop({ title: greetingTitle(state.user.username), subtitle: `${s.accounts}  ·  ${s.longDate(new Date())}`, pillLabel: hm ? s.dashMonthAmount : null, pillValue: hm ? accMoney(Number(hm.monthAmount) || 0) : null }),
        hm ? kpiGrid([
          kpi({ value: n(hm.today), label: s.dashSheetsToday, detail: s.dashLive }),
          kpi({ value: n(hm.week), label: s.dashThisWeek, detail: s.dashSinceSaturday }),
          kpi({ value: n(hm.month), label: s.dashThisMonth, detail: trend() }),
          kpi({ value: n(hm.all), label: s.dashArchive, detail: s.dashAllSaved }),
        ]) : null,
      ],
      actionsTitle: s.deptWork,
      groups: [
        { title: s.accOperations, actions: [
          act(s.accOpsSheet, count('ops', s.accOpsSheetHint), 'receipt_long_outlined', () => go('acc-sheet', { kind: 'ops' }), { primary: true, add: true }),
          act(s.accStats, s.accStatsHint, 'table_rows_outlined', () => go('acc-list', { kind: 'ops' })),
          act(s.accDoctors, s.accDoctorsHint, 'medical_services_outlined', () => go('acc-list', { kind: 'ops', mode: 'mal' })),
          act(s.accStaff, s.accStaffHint, 'groups_outlined', () => go('acc-list', { kind: 'ops', mode: 'h' })),
        ] },
        { title: s.accCathEndo, actions: [
          act(s.accKind('cath'), count('cath', s.accNewSheetHint), 'monitor_heart_outlined', () => go('acc-sheet', { kind: 'cath' }), { add: true }),
          act(s.accKind('endo'), count('endo', s.accNewSheetHint), 'visibility_outlined', () => go('acc-sheet', { kind: 'endo' }), { add: true }),
          act(s.accKindList('cath'), s.accListHint, 'table_rows_outlined', () => go('acc-list', { kind: 'cath' })),
          act(s.accKindList('endo'), s.accListHint, 'table_rows_outlined', () => go('acc-list', { kind: 'endo' })),
        ] },
        { title: s.accFracture, actions: [
          act(s.accSuppNew, count('supp', s.accSuppNewHint), 'healing_outlined', () => go('acc-sheet', { kind: 'supp' }), { add: true }),
          act(s.accKindList('supp'), s.accListHint, 'table_rows_outlined', () => go('acc-list', { kind: 'supp' })),
        ] },
        { title: s.accSystem, actions: [
          act(s.accSystem, s.accSettingsHint, 'tune_rounded', () => go('acc-settings')),
          ...(isAdmin() ? [
            act(s.accImport, s.accImportHint, 'upload_file_rounded', () => go('acc-import')),
            act(s.accLog, s.accLogHint, 'history_rounded', () => go('acc-log')),
          ] : []),
        ] },
      ],
      listTitle: s.dashRecentSheets, listIcon: 'history_rounded',
      list: !hm ? spinner() : dashTable({
        columns: [s.dashKind, s.dashNumber, s.date, s.patientName, s.total], flex: [3, 2, 3, 4, 3], numeric: [4], empty: s.dashNoData,
        rows: (hm.recent || []).map((r) => ({
          onClick: () => go('acc-sheet', { kind: String(r.kind), number: n(r.number) }),
          cells: [dashTag(s.accKind(String(r.kind))), h('b', { style: { color: 'var(--brand-strong)' } }, String(r.number)), String(r.date || ''), h('span.ellipsis', { style: { fontWeight: 600 } }, String(r.patient || '')), accMoney(Number(r.total) || 0)],
        })),
      }),
    }));
  }
  draw();
  load();
}

// ------------------------------------------------------------ one sheet
function sheetPage(el, ctx) {
  const kind = ctx.params.kind;
  let st = accSettings();
  let suggest = {};
  let editing = null;
  let pid = null;
  let busy = false;
  let error = null;
  let loading = true;
  const t = {};
  const amounts = {};
  let lines = [];
  const dates = {};
  const body = h('div', spinner());
  el.append(head(ctx, s.accKind(kind)), body);

  const fmtNum = (v) => (Number.isInteger(v) ? String(v) : String(v));
  const inputOf = (k) => (t[k] ||= h('input', { type: 'text', placeholder: ' ' }));
  const fields = () => {
    const n = (k) => accNum(inputOf(k).value);
    const f = { number: parseInt(inputOf('number').value.trim(), 10) || null, ...(pid ? { pid } : {}), date: dates.date, patient: inputOf('patient').value.trim() };
    if (kind === 'ops') Object.assign(f, { tableNo: inputOf('tableNo').value.trim(), job: inputOf('job').value.trim(), opName: inputOf('opName').value.trim(), surgeon: inputOf('surgeon').value.trim(), anesth: inputOf('anesth').value.trim(), din: dates.din, dout: dates.dout, days: n('days'), amounts: Object.fromEntries(OPS_KEYS.map((k) => [k, accNum(amounts[k]?.value)])), perc: n('perc') });
    if (kind === 'cath' || kind === 'endo') Object.assign(f, { entryDate: dates.entryDate, diag: inputOf('diag').value.trim(), doc: inputOf('doc').value.trim(), anesth: inputOf('anesth').value.trim(), note: inputOf('note').value.trim(), amounts: Array.from({ length: 9 }, (_, i) => accNum(amounts[i]?.value)) });
    if (kind === 'supp') Object.assign(f, { doc: inputOf('doc').value.trim(), mob: inputOf('mob').value.trim(), note: inputOf('note').value.trim(), items: lines.filter((l) => l.name.value.trim() || accNum(l.price.value) !== 0).map((l) => ({ name: l.name.value.trim(), price: accNum(l.price.value) })) });
    return f;
  };
  const preview = () => accSheet({ ...fields(), kind, number: parseInt(inputOf('number').value, 10) || 0 });

  async function start(number) {
    loading = true; draw();
    try {
      st = accSettings(await api.get('/api/accounts/settings'));
      try { suggest = await api.get('/api/accounts/suggest'); } catch { suggest = {}; }
      const sh = number != null ? accSheet(await api.get(`/api/accounts/sheets/${kind}/${number}`)) : null;
      const next = sh ? null : (await api.get(`/api/accounts/sheets/${kind}/next`)).number;
      fill(sh, next);
    } catch (e) { error = e.message; }
    loading = false;
    draw();
  }
  function fill(sh, next) {
    const d = today();
    editing = sh?.number ?? null;
    pid = sh?.pid ?? null;
    error = null;
    inputOf('number').value = String(sh?.number ?? next ?? '');
    for (const k of ['tableNo', 'patient', 'job', 'opName', 'surgeon', 'anesth', 'diag', 'doc', 'mob']) inputOf(k).value = sh?.text(k) ?? '';
    inputOf('note').value = sh ? sh.text('note') : (kind === 'supp' ? s.accDefaultNoteSupp : s.accDefaultNoteCs);
    inputOf('days').value = String(sh?.data.days ?? 0);
    inputOf('perc').value = fmtNum(Number(sh?.data.perc ?? st.perc));
    Object.assign(dates, { date: sh?.date || d, din: sh?.text('din') || d, dout: sh?.text('dout') || d, entryDate: sh?.text('entryDate') || d });
    const keys = kind === 'ops' ? OPS_KEYS : Array.from({ length: 9 }, (_, i) => String(i));
    for (const k of keys) { (amounts[k] ||= h('input', { type: 'text', dir: 'ltr', inputMode: 'decimal', placeholder: ' ' })).value = sh ? fmtNum(sh.amount(k)) : '0'; }
    lines = (sh?.items || []).map((it) => newLine(it.name, fmtNum(it.price)));
    if (!lines.length) lines.push(newLine('', '0'));
  }
  function newLine(name, price) {
    return { name: h('input', { type: 'text', placeholder: ' ', value: name, list: 'acc-materials' }), price: h('input', { type: 'text', dir: 'ltr', inputMode: 'decimal', placeholder: ' ', value: price }) };
  }

  const missing = () => {
    const f = fields();
    const need = kind === 'ops' ? ['patient', 'opName', 'surgeon'] : ['patient', 'doc'];
    if (need.some((k) => !String(f[k] ?? '')) || (kind === 'supp' && preview().total <= 0)) return serverErrorText('acc_fields_required', {}, isArabic());
    return null;
  };
  async function save() {
    const miss = missing();
    if (miss) { error = miss; refresh(); return null; }
    busy = true; error = null; refresh();
    try {
      const f = fields();
      const saved = editing == null ? await api.post(`/api/accounts/sheets/${kind}`, f) : await api.put(`/api/accounts/sheets/${kind}/${editing}`, f);
      toast(s.accSaved, 'success');
      return accSheet(saved);
    } catch (e) {
      if (e instanceof ApprovalPending) { sentForApproval(); ctx.close(); return null; }
      error = e.message; return null;
    } finally { busy = false; refresh(); }
  }
  async function fromPatient() {
    const { pickBloodPatient } = await import('../blood.js');
    const p = await pickBloodPatient();
    if (!p) return;
    try {
      const f = await api.get(`/api/accounts/prefill/${encodeURIComponent(p.pid)}`);
      pid = p.pid;
      inputOf('patient').value = String(f.patient ?? p.pName ?? '');
      if (kind === 'ops') {
        for (const k of ['job', 'opName', 'surgeon', 'anesth']) if (f[k] != null) inputOf(k).value = String(f[k]);
        if (f.din != null) dates.din = String(f.din);
        if (f.dout != null) dates.dout = String(f.dout);
        if (f.days != null) inputOf('days').value = String(f.days);
      } else {
        const doctor = f.doctor ?? f.surgeon;
        if (doctor != null) inputOf('doc').value = String(doctor);
        if (kind !== 'supp') { if (f.anesth != null) inputOf('anesth').value = String(f.anesth); if (f.din != null) dates.entryDate = String(f.din); }
      }
      draw();
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }
  const recall = async (v) => {
    const n = parseInt(String(v).trim(), 10);
    if (Number.isNaN(n)) return;
    try { fill(accSheet(await api.get(`/api/accounts/sheets/${kind}/${n}`)), null); draw(); } catch { toast(s.accNoSheet(n), 'warning'); }
  };
  const days = () => {
    const a = new Date(`${dates.din}T00:00`); const b = new Date(`${dates.dout}T00:00`);
    if (!isNaN(a) && !isNaN(b)) inputOf('days').value = String(Math.max(0, Math.round((b - a) / 864e5)));
  };

  // live pieces
  const live = { kpis: h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px' } }), words: h('div.acc-words', { dir: 'rtl' }), error: h('div', { style: { color: 'var(--surgery)', marginTop: '8px' } }), bar: h('div') };
  const kpiBox = (label, v, tone, red) => h('div.acc-kpi', { style: { '--tone': tone } }, h('div.acc-kpi-label', label), h('div', h('b', { dir: 'ltr', style: { color: red ? 'var(--surgery)' : null } }, accMoney(v)), h('span.muted', ` ${s.iqdShort}`)));
  function refresh() {
    if (loading) return;
    const p = preview();
    const c = p.calc;
    put(live.kpis, kind === 'ops'
      ? [kpiBox(s.accT1, c.T1, 'var(--success)'), kpiBox(s.accT2, c.T2, 'var(--text-muted)'), kpiBox(s.accCC, c.CC, '#B45309', true), kpiBox(s.accT4, c.T4, '#2563EB', true), kpiBox(s.accT3, c.T3, 'var(--success)')]
      : kpiBox(kind === 'supp' ? s.accT1 : s.accSum, p.total, 'var(--brand)'));
    const words = arabicAmountWords(p.total);
    live.words.textContent = `${s.accInWords}: ${words || '—'}`;
    live.error.textContent = error || '';
    live.error.hidden = !error;
    put(live.bar, actionBar([
      bigButton(s.accNew, 'add_rounded', { filled: false, disabled: busy, onClick: () => start(null) }),
      bigButton(s.save, 'save_outlined', { color: 'var(--save)', disabled: busy, onClick: async () => { if (await save()) start(null); } }),
      bigButton(s.saveAndPrint, 'print_outlined', { filled: false, color: 'var(--print)', disabled: busy, onClick: async () => { const sh = await save(); if (sh) { printAccSheet(sh, st); start(null); } } }),
      editing != null && isAdmin() ? h('button.btn.btn-outlined.big-btn', { type: 'button', style: { color: 'var(--surgery)' }, onclick: async () => {
        const why = await askReason({ title: s.accDeleteSheet, action: s.delete });
        if (!why) return;
        try { await api.post(`/api/accounts/sheets/${kind}/${editing}/delete`, { reason: why }); start(null); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
      } }, icon('delete_outline_rounded', 19), h('span', s.accDeleteSheet)) : null,
    ], quickRecall(s.quickRecall, s.accSerial, recall)));
  }

  function draw() {
    if (loading) return put(body, error ? h('div.empty', s.couldNotLoad(error)) : spinner());
    const opts = (k) => suggest[k] || [];
    const lbl = (input, label, k) => {
      if (k) input.setAttribute('list', `acc-sug-${k}`);
      return h('label.field.dense', input, h('span.field-label', label), k ? h('datalist', { id: `acc-sug-${k}` }, opts(k).slice(0, 200).map((o) => h('option', { value: o }))) : null);
    };
    const dateField = (k, label, after) => {
      const i = h('input', { type: 'date', value: dates[k] || '', placeholder: ' ' });
      i.onchange = () => { dates[k] = i.value; after?.(); };
      return h('label.field.dense', i, h('span.field-label', label));
    };
    const money = (k, label) => { const i = amounts[k]; i.oninput = refresh; return h('label.field.dense', i, h('span.field-label', label)); };
    inputOf('number').readOnly = editing != null;
    inputOf('perc').oninput = refresh;
    const person = grid([
      lbl(inputOf('number'), kind === 'supp' ? 'تسلسل المريض' : s.accSerial),
      dateField('date', s.date),
      kind === 'ops' ? lbl(inputOf('tableNo'), s.accTableNo) : null,
      kind === 'cath' || kind === 'endo' ? dateField('entryDate', s.accEntryDate) : null,
      lbl(inputOf('patient'), s.name, 'patient'),
      ...(kind === 'ops' ? [
        lbl(inputOf('job'), s.accJob, 'job'), lbl(inputOf('opName'), s.accOpName, 'opName'), lbl(inputOf('surgeon'), s.accSurgeon, 'surgeon'), lbl(inputOf('anesth'), s.accAnesth, 'anesth'),
        dateField('din', s.accDin, () => { days(); }), dateField('dout', s.accDout, () => { days(); draw(); }), lbl(inputOf('days'), s.accDays),
      ] : []),
      ...(kind === 'cath' || kind === 'endo' ? [lbl(inputOf('diag'), s.accDiag, 'diag'), lbl(inputOf('doc'), s.accDoc, 'doc'), lbl(inputOf('anesth'), s.accAnesth, 'anesth')] : []),
      ...(kind === 'supp' ? [lbl(inputOf('doc'), s.accSender, 'doc'), lbl(inputOf('mob'), s.accMobile)] : []),
    ].filter(Boolean));
    let money2;
    if (kind === 'ops') money2 = grid([...OPS_KEYS.map((k) => money(k, st.opsLabel(k))), lbl(inputOf('perc'), s.accPerc)]);
    else if (kind === 'cath' || kind === 'endo') money2 = grid(Array.from({ length: 9 }, (_, i) => money(String(i), st.csLabels(kind)[i])));
    else {
      money2 = h('div',
        h('datalist', { id: 'acc-materials' }, st.materials.map((m) => h('option', { value: m }))),
        lines.map((l, i) => {
          l.price.oninput = refresh;
          l.name.oninput = refresh;
          return h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center', marginBottom: '6px' } },
            h('span.muted', { style: { width: '26px' } }, String(i + 1)),
            h('label.field.dense', { style: { flex: 3 } }, l.name, h('span.field-label', s.accMaterial)),
            h('label.field.dense', { style: { flex: 2 } }, l.price, h('span.field-label', s.accAmount)),
            iconButton('close_rounded', { title: s.delete, onClick: () => { lines.splice(i, 1); if (!lines.length) lines.push(newLine('', '0')); draw(); } }));
        }),
        button(s.accAddLine, { kind: 'text', icon: 'add_rounded', onClick: () => { lines.push(newLine('', '0')); draw(); } }));
    }
    put(body, h('div', { style: { maxWidth: '1080px', margin: '0 auto', padding: '16px', display: 'flex', flexDirection: 'column', gap: '12px' } },
      live.bar,
      editing != null ? h('div', { style: { color: 'var(--warning)', fontWeight: 700 } }, `${s.accEditing} · ${s.accSerial} ${editing}`) : null,
      sectionCard({
        title: s.accKind(kind), icon: 'person_outline_rounded',
        trailing: button(s.accFromPatient, { kind: 'text', icon: 'person_search_outlined', small: true, onClick: fromPatient }),
        children: [person, kind !== 'ops' ? h('div', { style: { marginTop: '10px' } }, lbl(inputOf('note'), s.notes)) : null],
      }),
      sectionCard({
        title: kind === 'ops' ? s.accAmountsTitle : kind === 'supp' ? s.accMaterialsTitle : s.accFeesTitle, icon: 'payments_outlined',
        children: [money2, h('div', { style: { height: '12px' } }), live.kpis, h('div', { style: { height: '10px' } }), live.words],
      }),
      live.error));
    refresh();
  }
  start(ctx.params.number ?? null);
}

// ------------------------------------------------------------ the lists
function listPage(el, ctx) {
  const kind = ctx.params.kind;
  const mode = ctx.params.mode || 'all';
  let all = null;
  let st = accSettings();
  let error = null;
  const filters = {};
  const title = () => (kind === 'ops'
    ? ({ mal: `${s.accDoctors} — ${s.accKindList('ops').split('—').pop().trim()}`, h: s.accStaff })[mode] || s.accKindList('ops')
    : s.accKindList(kind));
  const printBtn = iconButton('print_outlined', { title: s.accPrintList, onClick: () => printList() });
  const csvBtn = can('csv_export') ? iconButton('table_view_outlined', { title: s.exportExcel, onClick: () => csv() }) : null;
  const filterBox = h('div');
  const tableHost = h('div');
  el.append(head(ctx, title(), [printBtn, csvBtn]), h('div', { style: { maxWidth: '1400px', margin: '0 auto', padding: '16px', width: '100%' } }, filterBox, h('div', { style: { height: '8px' } }), tableHost));

  const specs = () => (kind === 'ops'
    ? [['number', s.accSerial], ['patient', s.name], ['surgeon', s.accSurgeon], ['anesth', s.accAnesth], ['tableNo', s.accTableNo], mode === 'h' ? ['job', s.accJob] : ['opName', s.accOpName]]
    : kind === 'supp' ? [['number', s.accSerial], ['patient', s.name], ['doc', s.accSender], ['item', s.accMaterial]]
      : [['patient', s.name], ['doc', s.accDoc], ['anesth', s.accAnesth], ['diag', s.accDiag]]);
  const label = (k) => ({ number: s.accSerial, patient: s.name, opName: s.accOpName, date: s.date, tableNo: s.accTableNo, surgeon: s.accSurgeon, anesth: s.accAnesth, job: s.accJob, entryDate: s.accEntryDate, diag: s.accDiag, doc: kind === 'supp' ? s.accSender : s.accDoc, name: s.accMaterial })[k] || k;
  const col = (key, lbl, money = false) => ({ key, label: lbl, money });
  const cols = () => {
    const base = ['number', 'patient', 'opName', 'date', 'tableNo', 'surgeon', 'anesth'];
    if (kind === 'ops') {
      if (mode === 'mal') return [...base.map((k) => col(k, label(k))), col('T1', s.accT1, true), col('AA', st.opsLabel('AA'), true), col('C', st.opsLabel('C'), true)];
      if (mode === 'h') return [...['number', 'patient', 'date', 'tableNo', 'surgeon', 'anesth', 'job'].map((k) => col(k, label(k))), col('T1', s.accT1, true), col('T2', s.accT2, true), ...OPS_STAFF_ORDER.map((k) => col(k, st.opsLabel(k), true)), col('CC', s.accCC, true)];
      return base.map((k) => col(k, label(k)));
    }
    if (kind === 'supp') return [...['number', 'patient', 'name', 'date', 'doc'].map((k) => col(k, label(k))), col('price', s.accAmount, true)];
    return [...['number', 'date', 'entryDate', 'patient', 'diag', 'doc', 'anesth'].map((k) => col(k, label(k))), ...Array.from({ length: 9 }, (_, i) => col(String(i), st.csLabels(kind)[i], true)), col('total', s.accSum, true)];
  };
  const rowsOf = () => {
    const from = filters.from || ''; const to = filters.to || '';
    return (all || []).filter((sh) => (!from || sh.date >= from) && (!to || sh.date <= to)
      && Object.entries(filters).every(([k, v]) => !String(v).trim() || ['from', 'to', 'item'].includes(k) || (k === 'number' ? String(sh.number) === String(v).trim() : sh.text(k).includes(String(v).trim()))));
  };
  const table = (cs) => {
    const item = (filters.item || '').trim();
    const out = [];
    for (const sh of rowsOf()) {
      if (kind === 'supp') {
        for (const it of sh.items) {
          if (item && !it.name.includes(item)) continue;
          out.push({ sheet: sh, cells: { number: sh.number, patient: sh.patient, name: it.name, date: sh.date, doc: sh.text('doc'), price: it.price } });
        }
      } else out.push({ sheet: sh, cells: Object.fromEntries(cs.map((c) => [c.key, c.money ? sh.value(c.key) : c.key === 'number' ? sh.number : sh.text(c.key)])) });
    }
    return out;
  };
  const cellText = (c, r) => (c.money ? accMoney(r[c.key]) : String(r[c.key] ?? ''));
  const filterText = () => [
    ...specs().filter(([k]) => (filters[k] || '').trim()).map(([k, l]) => `${l}: ${filters[k].trim()}`),
    filters.from ? `${s.accFrom}: ${filters.from}` : null, filters.to ? `${s.accTo}: ${filters.to}` : null,
  ].filter(Boolean).join(' — ');
  const summary = (sheets, key, amount) => {
    const m = new Map();
    for (const r of sheets) {
      const k = r.text(key).trim() || '—';
      const e = m.get(k) || [0, 0];
      m.set(k, [e[0] + 1, e[1] + r.value(amount)]);
    }
    const list = [...m.entries()].sort((a, b) => b[1][1] - a[1][1]);
    return [...list.map(([k, [c, v]]) => [k, String(c), accMoney(v)]), ['المجموع', String(list.reduce((a, e) => a + e[1][0], 0)), accMoney(list.reduce((a, e) => a + e[1][1], 0))]];
  };

  async function load() {
    try {
      st = accSettings(await api.get('/api/accounts/settings'));
      all = (await api.get(`/api/accounts/sheets/${kind}`)).map(accSheet);
    } catch (e) { error = e.message; }
    drawFilters();
    drawTable();
  }
  function drawFilters() {
    if (!all) return put(filterBox);
    const fields = specs().map(([k, l]) => {
      const i = h('input', { type: 'text', placeholder: ' ', value: filters[k] || '' });
      i.oninput = () => { filters[k] = i.value; drawTable(); };
      return h('label.field.dense', i, h('span.field-label', l));
    });
    const date = (k, l) => { const i = h('input', { type: 'date', placeholder: ' ', value: filters[k] || '' }); i.onchange = () => { filters[k] = i.value; drawTable(); }; return h('label.field.dense', i, h('span.field-label', l)); };
    put(filterBox, h('div.card.card-pad', grid([...fields, date('from', s.accFrom), date('to', s.accTo)], 190),
      h('div', { style: { display: 'flex', alignItems: 'center', gap: '12px', marginTop: '8px' } },
        button(s.accAll, { kind: 'text', onClick: () => { for (const k of Object.keys(filters)) delete filters[k]; drawFilters(); drawTable(); } }),
        h('b.muted.acc-count'))));
  }
  function drawTable() {
    printBtn.disabled = !all;
    if (error) return put(tableHost, h('div.empty', s.couldNotLoad(error)));
    if (!all) return put(tableHost, spinner());
    const cs = cols();
    const rows = table(cs);
    if (csvBtn) csvBtn.disabled = !rows.length;
    const count = kind === 'supp' ? s.accLines(rows.length) : s.accCount(rows.length);
    const countEl = filterBox.querySelector('.acc-count');
    if (countEl) countEl.textContent = count;
    const sums = Object.fromEntries(cs.filter((c) => c.money).map((c) => [c.key, rows.reduce((a, r) => a + r.cells[c.key], 0)]));
    if (!rows.length) return put(tableHost, h('div', { style: { height: '200px' } }, emptyState('table_rows_outlined', s.accNoData)));
    const sheets = [...new Map(rows.map((r) => [r.sheet.number, r.sheet])).values()];
    const summaryCard = (t, data) => h('div.card.card-pad', { style: { width: '420px', maxWidth: '100%' } }, h('b', { style: { color: 'var(--brand)' } }, t),
      h('table.data-table', h('tr', [s.accName, s.accOpsCount, s.accDue].map((x) => h('th', x))), data.map((r, i) => h(`tr${i === data.length - 1 ? '.totals' : ''}`, h('td', r[0]), h('td', { style: { textAlign: 'center' } }, r[1]), h('td', { dir: 'ltr', style: { textAlign: 'end' } }, r[2])))));
    put(tableHost,
      h('div.card', { style: { overflowX: 'auto' } }, h('table.data-table',
        h('thead', h('tr', cs.map((c) => h('th', { style: { textAlign: c.money ? 'end' : null } }, c.label)))),
        h('tbody',
          rows.map((r) => h('tr.click', { onclick: () => ctx.openScreen('acc-sheet', { kind, number: r.sheet.number, onClose: load }) }, cs.map((c) => h('td', { dir: c.money ? 'ltr' : null, style: { textAlign: c.money ? 'end' : null } }, cellText(c, r.cells))))),
          h('tr.totals', { style: { background: 'var(--brand-soft)' } }, cs.map((c, i) => h('td', { dir: c.money ? 'ltr' : null, style: { textAlign: c.money ? 'end' : null } }, c.money ? accMoney(sums[c.key]) : i === 0 ? s.accSum : '')))))),
      h('div.faint', { style: { fontSize: '12px', padding: '6px 0' } }, s.accTapToOpen),
      kind === 'ops' && mode === 'mal' ? [h('b', { style: { fontSize: '16px' } }, s.accDuesSummary), h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '12px', marginTop: '6px' } },
        summaryCard(s.accBySurgeon, summary(sheets, 'surgeon', 'AA')), summaryCard(s.accByAnesth, summary(sheets, 'anesth', 'C')))] : null);
  }
  function printList() {
    const cs = cols();
    const rows = table(cs);
    const sums = Object.fromEntries(cs.filter((c) => c.money).map((c) => [c.key, rows.reduce((a, r) => a + r.cells[c.key], 0)]));
    const sheets = [...new Map(rows.map((r) => [r.sheet.number, r.sheet])).values()];
    const count = kind === 'supp' ? s.accLines(rows.length) : s.accCount(rows.length);
    printAccList({
      title: title(), filters: filterText(), headers: cs.map((c) => c.label), numeric: cs.map((c) => c.money),
      rows: rows.map((r) => cs.map((c) => cellText(c, r.cells))),
      totals: cs.map((c, i) => (c.money ? accMoney(sums[c.key]) : i === 0 ? count : '')),
      extra: kind === 'ops' && mode === 'mal' ? [[s.accBySurgeon, summary(sheets, 'surgeon', 'AA')], [s.accByAnesth, summary(sheets, 'anesth', 'C')]] : [],
    });
  }
  function csv() {
    const cs = cols();
    const rows = table(cs);
    const sums = Object.fromEntries(cs.filter((c) => c.money).map((c) => [c.key, rows.reduce((a, r) => a + r.cells[c.key], 0)]));
    const name = `accounts-${kind}-${mode}-${new Date().toISOString().split('.')[0].replace(/:/g, '-')}`;
    downloadCsv(name, cs.map((c) => c.label), [...rows.map((r) => cs.map((c) => (c.money ? r.cells[c.key] : cellText(c, r.cells)))), cs.map((c, i) => (c.money ? sums[c.key] : i === 0 ? s.accSum : ''))]);
    toast(s.csvSaved(`${name}.csv`), 'success');
  }
  drawTable();
  load();
}

// ------------------------------------------------------------ settings
function settingsPage(el, ctx) {
  let st = null;
  const f = {};
  const saveBtn = button(s.save, { kind: 'text', icon: 'check_rounded', onClick: () => save() });
  saveBtn.disabled = true;
  const body = h('div', spinner());
  el.append(head(ctx, s.accSystem, saveBtn), body);
  const input = (k, v, label) => { const i = (f[k] ||= h('input', { type: 'text', placeholder: ' ', value: v })); return h('label.field.dense', i, h('span.field-label', label)); };
  api.get('/api/accounts/settings').then((j) => {
    st = accSettings(j);
    saveBtn.disabled = false;
    const materials = (f.materials = h('textarea', { rows: 8, placeholder: ' ' }));
    materials.value = st.materials.join('\n');
    put(body, h('div', { style: { maxWidth: '1000px', margin: '0 auto', padding: '16px', display: 'flex', flexDirection: 'column', gap: '12px' } },
      sectionCard({ title: s.accOpsLabels, icon: 'receipt_long_outlined', children: grid([...OPS_KEYS.map((k) => input(`ops-${k}`, st.opsLabel(k), k)), input('perc', String(st.perc), s.accPerc)]) }),
      ['cath', 'endo'].map((kind) => sectionCard({ title: kind === 'cath' ? s.accCathLabels : s.accEndoLabels, icon: 'list_alt_rounded', children: grid(Array.from({ length: 9 }, (_, i) => input(`${kind}-${i}`, st.csLabels(kind)[i], `S${i + 1}`))) })),
      sectionCard({ title: s.accMaterialsList, icon: 'healing_outlined', children: h('label.field.multiline', materials) })));
  }).catch((e) => toast(s.couldNotLoad(e.message), 'error'));
  async function save() {
    saveBtn.disabled = true;
    try {
      const saved = await api.put('/api/accounts/settings', {
        opsLabels: Object.fromEntries(OPS_KEYS.map((k) => [k, f[`ops-${k}`]?.value.trim() ?? st.opsLabel(k)])),
        cathLabels: Array.from({ length: 9 }, (_, i) => f[`cath-${i}`]?.value.trim() ?? st.cathLabels[i]),
        endoLabels: Array.from({ length: 9 }, (_, i) => f[`endo-${i}`]?.value.trim() ?? st.endoLabels[i]),
        materials: (f.materials?.value ?? st.materials.join('\n')).split('\n').map((m) => m.trim()).filter(Boolean),
        perc: accNum(f.perc?.value ?? String(st.perc)),
      });
      st = accSettings(saved);
      toast(s.saved, 'success');
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    saveBtn.disabled = false;
  }
}

// ------------------------------------------------------------ import
function importPage(el, ctx) {
  let data = null; let preview = null; let done = null; let file = null; let error = null; let busy = false;
  const body = h('div');
  el.append(head(ctx, s.accImport), body);
  const pick = () => {
    const input = h('input', { type: 'file', accept: '.json' });
    input.onchange = async () => {
      const fl = input.files[0];
      if (!fl) return;
      busy = true; error = null; preview = null; done = null; file = fl.name; draw();
      try {
        try { data = JSON.parse(await fl.text()); } catch { throw new Error(serverErrorText('acc_import_invalid', {}, isArabic()) || 'invalid'); }
        delete data.users;
        preview = await api.post('/api/accounts/import', { data, dryRun: true });
      } catch (e) { error = e.message; }
      busy = false; draw();
    };
    input.click();
  };
  const run = async () => {
    busy = true; draw();
    try { done = await api.post('/api/accounts/import', { data, dryRun: false }); preview = null; } catch (e) { error = e.message; }
    busy = false; draw();
  };
  function draw() {
    const p = done || preview;
    const line = (k, v) => h('div', { style: { display: 'flex', padding: '2px 0' } }, h('span', { style: { flex: 1 } }, k), h('b', String(v ?? 0)));
    const pickBtn = button(s.chooseBackupFile, { kind: 'outlined', icon: 'upload_file_rounded', onClick: pick });
    pickBtn.disabled = busy;
    put(body, h('div', { style: { maxWidth: '900px', margin: '0 auto', padding: '16px' } },
      h('div.muted', s.accImportHint), h('div.muted', { style: { fontWeight: 700 } }, s.accImportNever),
      h('div', { style: { marginTop: '12px' } }, pickBtn),
      file ? h('div.muted', file) : null,
      error ? h('div', { style: { color: 'var(--surgery)', marginTop: '8px' } }, error) : null,
      p ? h('div', { style: { marginTop: '12px' } }, sectionCard({
        title: done ? s.saved : s.importPreviewTitle, icon: done ? 'check_circle_rounded' : 'preview_outlined',
        children: [
          ACC_KINDS.map((k) => [line(s.accKind(k), p[k]), (p.clashes?.[k] || []).length ? h('div', { style: { color: 'var(--warning)', fontSize: '12.5px' } }, s.accClashes(p.clashes[k].join('، '))) : null]),
          p.settings === true ? line(s.accImportSettings, s.yes) : null,
          preview ? h('div', { style: { textAlign: 'end', marginTop: '12px' } }, Object.assign(button(s.bloodImportNow, { icon: 'download_done_rounded', onClick: run }), { disabled: busy })) : null,
        ],
      })) : null));
  }
  draw();
}

// ------------------------------------------------------------ log
function logPage(el, ctx) {
  const body = h('div', spinner());
  el.append(head(ctx, s.accLog), body);
  const changes = (r) => {
    const b = r.before; const a = r.after;
    if (!b || !a || typeof b !== 'object' || typeof a !== 'object') return '';
    const flat = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? Object.entries(v).filter(([, x]) => x !== 0).map(([k, x]) => `${k}=${x}`).join(' ') : String(v));
    return [...new Set([...Object.keys(b), ...Object.keys(a)])].filter((k) => JSON.stringify(b[k]) !== JSON.stringify(a[k])).map((k) => `${k}: ${flat(b[k])} → ${flat(a[k])}`).join('\n');
  };
  api.get('/api/accounts/log').then((rows) => {
    if (!rows.length) return put(body, h('div', { style: { height: '60vh' } }, emptyState('history_rounded', s.accNoData)));
    put(body, h('div', { style: { maxWidth: '900px', margin: '0 auto', padding: '16px' } }, rows.map((r) => h('div.card.card-pad', { style: { marginBottom: '6px', padding: '8px 14px' } },
      h('b', [s.accAction(String(r.action)), r.kind ? s.accKind(String(r.kind)) : null, r.number != null ? `#${r.number}` : null].filter(Boolean).join('  ·  ')),
      h('div.muted', { style: { fontSize: '12.5px', whiteSpace: 'pre-line' } }, [r.action === 'edit' ? changes(r) : '', r.reason ? `${s.reason}: ${r.reason}` : '', `${r.username} · ${fmtDateTime(r.at)}`].filter(Boolean).join('\n'))))));
  }).catch(() => put(body, h('div', { style: { height: '60vh' } }, emptyState('history_rounded', s.accNoData))));
}
