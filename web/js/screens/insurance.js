// Health insurance (insurance_screens.dart): the home, the case form with
// its live receipt, one case, the day's list, search, reports, the price
// list, settings, the check, the bin, the import and the log.
import { api, ApprovalPending } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, emptyState, spinner, confirmDialog } from '../ui.js';
import { state, can } from '../state.js';
import { sectionCard } from './patient_detail.js';
import { workHome, dashTop, kpiGrid, kpi, dashCard, linkButton, topBars, appAlert, requestTable } from '../dash.js';
import { greetingTitle } from './admin_home.js';
import { actionBar, bigButton, quickRecall, sentForApproval, chip } from '../kit.js';
import { serverErrorText } from '../server_errors.js';
import { isArabic } from '../i18n.js';
import { downloadCsv } from '../csv.js';
import { previewOf } from '../print/engine.js';
import { printInsList } from '../print/insurance.js';
import {
  STATUSES, UPLOADED, CANCELLED, PAPER_PRESETS, WA_PLACEHOLDERS, paperOf, insDigits, insNum, insShares, insMoney, insDate, today, addDays,
  insSettings, hospitalFor, waPhone, waText, statusTone, statusTag, caseTile, totalsBar, receiptPage, fitReceipt, printReceipt,
} from '../insurance.js';

const isAdmin = () => state.user.role === 'Admin';
const user = () => state.user.username;
const head = (ctx, title, actions) => (ctx.layer ? h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title), actions ? h('div.head-actions', actions) : null) : null);
const pad = (...kids) => h('div', { style: { maxWidth: '1200px', margin: '0 auto', padding: '16px', width: '100%', display: 'flex', flexDirection: 'column', gap: '12px' } }, kids);
const caseOf = (j) => ({ ...j, number: Math.round(j.number || 0), total: Number(j.total || 0), dirShare: Number(j.dirShare || 0), patientShare: Number(j.patientShare || 0), changeKind: j.pendingChange?.kind ?? null, changeBy: j.pendingChange?.requestedBy ?? null });
const casesOf = (r) => ({ cases: (r.cases || []).map(caseOf), matched: Math.round(r.matched || 0), totals: r.totals || {} });

async function printAndMark(c, st) {
  printReceipt(c, st, user());
  try { await api.post(`/api/insurance/cases/${c.number}/printed`, {}); } catch { /* best effort */ }
}
async function whatsapp(c, st) {
  const phone = waPhone(c.phone);
  if (!phone) { toast(s.insBadPhone, 'warning'); return null; }
  const w = window.open(`https://wa.me/${phone}?text=${encodeURIComponent(waText(st.waTemplate, c, hospitalFor(st)))}`, '_blank', 'noopener');
  if (w === null) { /* a blocked window still opened the link in most browsers */ }
  try { return caseOf(await api.post(`/api/insurance/cases/${c.number}/whatsapp`, {})); } catch { return null; }
}
const csvHeaders = ['قيد ضمان رقم', 'التاريخ', 'الرقم الصحي', 'اسم المريض', 'المؤمن له', 'الهاتف', 'الطبيب', 'العملية', 'المبلغ الكلي', 'نسبة المديرية', 'المديرية', 'المريض يدفع', 'المختبر + التخطيط', 'الحالة', 'ملاحظات', 'المستخدم'];
const csvRow = (k) => [k.number, k.date, k.healthNo, k.name, k.insured, k.phone, k.doctor, k.operation, k.total, k.dirPct, k.dirShare, k.patientShare, k.labFee, k.status, k.notes, k.createdBy];
function exportCsv(name, cases) { downloadCsv(name, csvHeaders, cases.map(csvRow)); toast(s.fileSaved(`${name}.csv`), 'success'); }

export function render(el, ctx) {
  const pages = {
    'ins-case-form': formPage, 'ins-case': casePage, 'ins-today': todayPage, 'ins-search': searchPage, 'ins-reports': reportsPage,
    'ins-catalog': catalogPage, 'ins-settings': settingsPage, 'ins-check': checkPage, 'ins-trash': trashPage, 'ins-import': importPage, 'ins-log': logPage,
  };
  return (pages[ctx.name] || homePage)(el, ctx);
}

// ------------------------------------------------------------ home
function homePage(el, ctx) {
  let hm = null;
  let error = null;
  const go = (name, params = {}) => ctx.openScreen(name, { ...params, onClose: load });
  async function load() {
    try { hm = await api.get('/api/insurance/home'); error = null; } catch (e) { error = e.message; }
    draw();
  }
  function draw() {
    const pairs = (l, k) => (l || []).map((e) => [String(e[k]), Math.round(e.count)]);
    const days = pairs(hm?.days, 'date').map(([, n]) => n);
    const trend = () => {
      if (days.length < 2) return null;
      const diff = days[days.length - 1] - days[days.length - 2];
      if (diff === 0) return h('span', s.dashSameAsYesterday);
      return h('span', h('span', { style: { color: diff > 0 ? 'var(--success)' : 'var(--surgery)', fontWeight: 700 } }, diff > 0 ? `▲ +${diff}` : `▼ ${diff}`), `  ${s.dashVsYesterday}`);
    };
    const t = hm?.today || {};
    const m = hm?.month || {};
    const noWa = Math.round(hm?.alerts?.noWhatsapp || 0);
    const review = Math.round(hm?.alerts?.needsReview || 0);
    put(el, workHome({
      summary: [
        dashTop({ title: greetingTitle(user()), subtitle: `${s.healthInsurance}  ·  ${s.longDate(new Date())}`, pillLabel: hm ? s.dashCasesToday : null, pillValue: hm ? String(t.count || 0) : null }),
        hm ? kpiGrid([
          kpi({ value: t.count || 0, label: s.dashCasesToday, detail: trend() }),
          kpi({ value: insMoney(t.total || 0), label: s.dashTodayAmount, detail: `${s.insDirectorate}: ${insMoney(t.dirShare || 0)}  ·  ${s.insPatientsPay}: ${insMoney(t.patientShare || 0)}` }),
          kpi({ value: m.count || 0, label: s.dashCasesMonth, detail: m.cancelled ? `${s.insCancelledCount}: ${m.cancelled}` : null }),
          kpi({ value: insMoney(m.total || 0), label: s.dashMonthAmountIns, detail: `${s.insLab}: ${insMoney(m.labFee || 0)}` }),
        ]) : null,
        hm ? dashCard({
          title: s.insTopThisMonth, icon: 'leaderboard_outlined',
          child: h('div', h('div.muted', { style: { fontWeight: 800, fontSize: '13px', marginBottom: '8px' } }, s.insDoctors), topBars(pairs(hm.topDoctors, 'name'), s.insNoData),
            h('div.muted', { style: { fontWeight: 800, fontSize: '13px', margin: '8px 0' } }, s.insOperations), topBars(pairs(hm.topOperations, 'name'), s.insNoData)),
        }) : null,
      ],
      actionsTitle: s.deptWork,
      groups: [
        { actions: [
          { label: s.insNewCase, icon: 'add_circle_outline_rounded', primary: true, add: true, onClick: () => go('ins-case-form') },
          { label: s.insTodayList, icon: 'today_outlined', onClick: () => go('ins-today') },
          { label: s.insSearch, icon: 'manage_search_rounded', onClick: () => go('ins-search') },
          { label: s.insReports, icon: 'insights_outlined', onClick: () => go('ins-reports') },
          { label: s.insCatalog, icon: 'sell_outlined', onClick: () => go('ins-catalog') },
          { label: s.insSettings, icon: 'tune_rounded', onClick: () => go('ins-settings') },
          { label: s.chargeRequest, icon: 'request_quote_outlined', onClick: () => import('../charges.js').then((x) => x.chargeRequestDialog()) },
        ] },
        ...(isAdmin() ? [{ title: s.adminTools, actions: [
          { label: s.insCheck, icon: 'rule_rounded', onClick: () => go('ins-check') },
          { label: s.insTrash, icon: 'delete_sweep_outlined', onClick: () => go('ins-trash') },
          { label: s.insImport, icon: 'upload_file_rounded', onClick: () => go('ins-import') },
          { label: s.insLog, icon: 'history_rounded', onClick: () => go('ins-log') },
        ] }] : []),
      ],
      notices: [
        noWa > 0 ? appAlert({ kind: 'warning', icon: 'chat_outlined', text: s.insNoWhatsappAlert(noWa), action: s.insShow, onAction: () => go('ins-today', { onlyNoWhatsapp: true }) }) : null,
        review > 0 ? appAlert({ kind: 'error', icon: 'error_outline_rounded', text: s.insReviewAlert(review), action: s.insCheck, onAction: () => go('ins-check') }) : null,
      ],
      listTitle: s.insRecent, listIcon: 'history_rounded', listAction: linkButton(s.insAllCases, () => go('ins-search')),
      list: !hm ? (error ? h('div', { style: { color: 'var(--surgery)' } }, error) : spinner()) : requestTable({
        nameHeader: s.patientName, timeHeader: s.date, typeHeader: s.insOperation, statusHeader: s.status, empty: s.insNoCases,
        rows: (hm.recent || []).map(caseOf).map((k) => ({ name: k.name, sub: `${s.insCaseTitle(k.number)} · ${insMoney(k.total)}`, time: insDate(k.date), type: k.operation || '—', status: k.status, tone: statusTone(k.status), onClick: () => go('ins-case', { number: k.number }) })),
      }),
    }));
  }
  draw();
  load();
}

// ------------------------------------------------------------ the case form
function formPage(el, ctx) {
  const editing0 = ctx.params.editing ? caseOf(ctx.params.editing) : null;
  const copyOf = ctx.params.copyOf ? caseOf(ctx.params.copyOf) : null;
  const FIELDS = ['healthNo', 'name', 'insured', 'phone', 'doctor', 'operation', 'total', 'dirPct', 'labFee', 'notes'];
  const inp = Object.fromEntries(FIELDS.map((k) => [k, h('input', { type: 'text', placeholder: ' ', dir: ['healthNo', 'phone', 'total', 'dirPct', 'labFee'].includes(k) ? 'ltr' : null })]));
  let date = today();
  let status = UPLOADED;
  let pid = null;
  let editing = editing0?.number ?? null;
  let next = null;
  let st = insSettings();
  let catalog = [];
  let sug = { doctors: [], operations: [], names: [] };
  let previous = null;
  let lastForOp = null;
  let error = null;
  let busy = false;
  const plainNum = (v) => insMoney(v).replace(/,/g, '');

  const fill = (k) => {
    if (!k) return;
    Object.assign(inp.healthNo, { value: k.healthNo || '' }); inp.name.value = k.name || ''; inp.insured.value = k.insured || ''; inp.phone.value = k.phone || '';
    inp.doctor.value = k.doctor || ''; inp.operation.value = k.operation || '';
    inp.total.value = k.total ? plainNum(k.total) : ''; inp.labFee.value = k.labFee == null ? '' : plainNum(k.labFee);
    pid = k.pid || null;
    if (editing0) { date = k.date; status = k.status; inp.notes.value = k.notes || ''; inp.dirPct.value = k.dirPct == null ? '' : insMoney(k.dirPct); }
  };
  const fromPatient = (p) => {
    pid = p.pid; inp.name.value = p.pName || '';
    if (p.phone) inp.phone.value = p.phone;
    if (p.healthNumber) inp.healthNo.value = p.healthNumber;
    if (p.doctorName) inp.doctor.value = p.doctorName;
  };
  fill(editing0 || copyOf);
  if (ctx.params.patient) fromPatient(ctx.params.patient);

  const record = () => {
    const total = insNum(inp.total.value);
    const pct = inp.dirPct.value.trim() ? insNum(inp.dirPct.value) : st.dirPct;
    const sh = insShares(total, pct);
    const has = !!inp.total.value.trim();
    return {
      number: editing ?? next ?? 0, date, healthNo: insDigits(inp.healthNo.value).trim(), pid, name: inp.name.value.trim(), insured: inp.insured.value.trim(),
      phone: insDigits(inp.phone.value).trim(), doctor: inp.doctor.value.trim(), operation: inp.operation.value.trim(), status, total, dirPct: pct,
      dirShare: has ? sh.dir : 0, patientShare: has ? sh.patient : 0, labFee: inp.labFee.value.trim() ? insNum(inp.labFee.value) : null, notes: inp.notes.value.trim(),
    };
  };
  const payload = (r) => ({ date: r.date, healthNo: r.healthNo, ...(r.pid ? { pid: r.pid } : {}), name: r.name, insured: r.insured, phone: r.phone, doctor: r.doctor, operation: r.operation, status: r.status, total: r.total, dirPct: r.dirPct, labFee: r.labFee, notes: r.notes });

  async function load() {
    try {
      const [a, b, c, d] = await Promise.all([api.get('/api/insurance/settings'), api.get('/api/insurance/catalog'), api.get('/api/insurance/suggest'), editing == null ? api.get('/api/insurance/cases/next') : Promise.resolve({ number: editing })]);
      st = insSettings(a); catalog = b; sug = { doctors: (c.doctors || []).map(String), operations: (c.operations || []).map(String), names: (c.names || []).map(String) }; next = Math.round(d.number);
      if (!inp.dirPct.value) inp.dirPct.value = insMoney(st.dirPct);
      if (editing == null && !inp.insured.value) inp.insured.value = 'نفسه';
    } catch (e) { error = e.message; }
    draw();
  }
  async function lookUpName() {
    const name = inp.name.value.trim();
    if (!name || editing != null) { previous = null; refresh(); return; }
    try { const r = await api.get('/api/insurance/suggest', { name }); previous = r.previous ? caseOf(r.previous) : null; refresh(); } catch { /* none */ }
  }
  async function operationChosen() {
    const name = inp.operation.value.trim();
    const item = catalog.find((x) => x.name === name);
    if (item && !inp.total.value.trim()) {
      inp.total.value = plainNum(item.total);
      if (item.labFee != null && !inp.labFee.value.trim()) inp.labFee.value = plainNum(item.labFee);
    }
    if (!name) { lastForOp = null; refresh(); return; }
    try { const r = await api.get('/api/insurance/suggest', { operation: name }); const last = r.lastForOperation?.total; lastForOp = last == null ? null : insMoney(last); } catch { /* none */ }
    refresh();
  }
  function newForm() {
    for (const k of FIELDS) inp[k].value = '';
    date = today(); status = UPLOADED; pid = null; editing = null; previous = null; lastForOp = null; error = null;
    inp.dirPct.value = insMoney(st.dirPct); inp.insured.value = 'نفسه';
    api.get('/api/insurance/cases/next').then((r) => { next = Math.round(r.number); refresh(); }).catch(() => {});
    draw();
    inp.healthNo.focus();
  }
  async function save(after) {
    const r = record();
    if (!r.name) { error = s.insNameRequired; refresh(); return; }
    if (!inp.total.value.trim() || r.total <= 0) { error = s.insTotalRequired; refresh(); return; }
    busy = true; error = null; refresh();
    try {
      const saved = caseOf(editing == null ? await api.post('/api/insurance/cases', payload(r)) : await api.put(`/api/insurance/cases/${editing}`, payload(r)));
      toast(editing == null ? s.insSavedNew(saved.number) : s.insSavedEdit, 'success');
      if (after === 'print') await printAndMark(saved, st);
      if (after === 'whatsapp') await whatsapp(saved, st);
      if (editing != null || copyOf) { busy = false; if (ctx.layer) ctx.close(saved); return; }
      busy = false;
      newForm();
      inp.name.focus();
    } catch (e) {
      busy = false;
      if (e instanceof ApprovalPending) { sentForApproval(); if (ctx.layer) ctx.close(); return; }
      error = e.message; refresh();
    }
  }
  async function recall(v) {
    const n = parseInt(String(v).trim(), 10);
    if (Number.isNaN(n)) return;
    try { await api.get(`/api/insurance/cases/${n}`); } catch { toast(s.insRecallMissing(String(v)), 'warning'); return; }
    ctx.openScreen('ins-case', { number: n });
  }
  // Enter moves to the next field, as the program does.
  FIELDS.forEach((k, i) => inp[k].addEventListener('keydown', (e) => {
    if (e.key !== 'Enter') return;
    e.preventDefault();
    if (k === 'operation') operationChosen();
    const nx = inp[FIELDS[i + 1]];
    if (nx) { nx.focus(); nx.select(); } else el.querySelector('[data-save-print]')?.focus();
  }));
  inp.name.addEventListener('blur', lookUpName);
  inp.operation.addEventListener('change', operationChosen);
  FIELDS.forEach((k) => inp[k].addEventListener('input', () => refresh()));
  const onKey = (e) => {
    if (e.ctrlKey && e.key.toLowerCase() === 's') { e.preventDefault(); if (!busy) save('none'); }
    else if (e.key === 'F2') { e.preventDefault(); e.stopPropagation(); newForm(); }
  };
  document.addEventListener('keydown', onKey, true);

  const live = { number: h('b', { dir: 'ltr' }), dir: h('b', { dir: 'ltr' }), patient: h('b', { dir: 'ltr' }), preview: h('div'), previous: h('div'), error: h('div', { style: { color: 'var(--surgery)' } }), totalHint: h('div.muted', { style: { fontSize: '12px' } }), linked: h('div') };
  function refresh() {
    const r = record();
    live.number.textContent = r.number ? String(r.number) : '—';
    live.dir.textContent = inp.total.value.trim() ? insMoney(r.dirShare) : '—';
    live.patient.textContent = inp.total.value.trim() ? insMoney(r.patientShare) : '—';
    live.totalHint.textContent = lastForOp ? s.insLastTotal(lastForOp) : '';
    put(live.previous, previous ? appAlert({ kind: 'info', icon: 'person_outline', text: s.insPreviousPatient(previous.number, insDate(previous.date), previous.phone), action: s.insUseDetails, onAction: () => {
      inp.healthNo.value = previous.healthNo; inp.insured.value = previous.insured; inp.phone.value = previous.phone; pid = pid || previous.pid; previous = null; refresh(); inp.doctor.focus();
    } }) : null);
    put(live.linked, pid ? h('div', { style: { display: 'flex', alignItems: 'center', gap: '4px', color: 'var(--success)', fontSize: '12.5px' } }, icon('link_rounded', 16), s.insLinkedTo(pid), button(s.insUnlink, { kind: 'text', small: true, onClick: () => { pid = null; refresh(); } })) : null);
    live.error.textContent = error || '';
    const pg = receiptPage(r, st, user());
    put(live.preview, previewOf(pg));
    fitReceipt(pg);
    el.querySelectorAll('[data-busy]').forEach((b) => { b.disabled = busy; });
  }
  function draw() {
    const lbl = (k, label, opts) => {
      if (opts) inp[k].setAttribute('list', `ins-${k}-list`);
      return h('label.field.dense', inp[k], h('span.field-label', label), opts ? h('datalist', { id: `ins-${k}-list` }, opts.slice(0, 300).map((o) => h('option', { value: o }))) : null);
    };
    const ro = (label, valueEl) => h('div.ins-ro', h('span.muted', label), valueEl);
    const dateInput = h('input', { type: 'date', value: date, placeholder: ' ' });
    dateInput.onchange = () => { date = dateInput.value || today(); refresh(); };
    const statusSel = h('select', STATUSES.map((x) => h('option', { value: x }, x)));
    statusSel.value = status;
    statusSel.onchange = () => { status = statusSel.value; refresh(); };
    const g = (...kids) => h('div.acc-grid', { style: { '--w': '220px' } }, kids);
    const form = sectionCard({
      title: editing != null ? s.insEditCase(editing) : copyOf ? s.insCopyCase : s.insNewCase, icon: 'assignment_outlined',
      children: [
        h('b', { style: { color: 'var(--brand)' } }, s.insPatientPart),
        h('div', { style: { height: '8px' } }),
        g(ro(s.insNumberAuto, live.number), h('label.field.dense', dateInput, h('span.field-label', s.date)), lbl('healthNo', s.insHealthNo),
          h('div', { style: { display: 'flex', gap: '4px', alignItems: 'center' } }, h('div', { style: { flex: 1 } }, lbl('name', s.patientName, sug.names)),
            iconButton('person_search_outlined', { title: s.choosePatient, onClick: async () => { const { pickBloodPatient } = await import('../blood.js'); const p = await pickBloodPatient(); if (p) { fromPatient(p); refresh(); } } })),
          h('div', { style: { display: 'flex', gap: '4px', alignItems: 'center' } }, h('div', { style: { flex: 1 } }, lbl('insured', s.insInsured)), button('نفسه', { kind: 'text', small: true, onClick: () => { inp.insured.value = 'نفسه'; refresh(); } })),
          lbl('phone', s.insPhoneWhatsapp)),
        live.previous, live.linked,
        h('div', { style: { height: '14px' } }),
        h('b', { style: { color: 'var(--brand)' } }, s.insOperationPart),
        h('div', { style: { height: '8px' } }),
        g(lbl('doctor', s.doctor, sug.doctors), lbl('operation', s.insOperation, sug.operations),
          h('label.field.field-select.dense', statusSel, h('span.field-label', s.status), h('span.field-caret', icon('expand_more', 20)))),
        h('div.ins-money', h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', marginBottom: '10px' } }, h('span.title-bar', { style: { background: 'var(--brand)' } }), h('b', s.insMoneyBox)),
          h('div.acc-grid', { style: { '--w': '170px' } }, h('div', lbl('total', s.insTotal), live.totalHint), lbl('dirPct', s.insDirPct), ro(s.insDirectorate, live.dir), ro(s.insPatientPays, live.patient), lbl('labFee', s.insLab))),
        h('div', { style: { height: '10px' } }),
        lbl('notes', s.notes),
        live.error,
      ],
    });
    const bar = actionBar([
      editing == null ? bigButton(`${s.insNewCase}  (F2)`, 'restart_alt_rounded', { filled: false, onClick: newForm }) : null,
      (() => { const b = bigButton(`${s.insSaveOnly}  (Ctrl+S)`, 'save_outlined', { color: 'var(--save)', onClick: () => save('none') }); b.dataset.busy = '1'; return b; })(),
      (() => { const b = bigButton(s.insSavePrint, 'print_rounded', { filled: false, color: 'var(--print)', onClick: () => save('print') }); b.dataset.busy = '1'; b.dataset.savePrint = '1'; return b; })(),
      (() => { const b = bigButton(s.insSaveWhatsapp, 'chat_rounded', { filled: false, color: 'var(--whatsapp, #25D366)', onClick: () => save('whatsapp') }); b.dataset.busy = '1'; return b; })(),
    ], editing != null ? null : quickRecall(s.quickRecall, s.insRecallHint, recall));
    const preview = sectionCard({ title: s.insReceiptPreview, icon: 'receipt_outlined', children: live.preview });
    const wide = window.innerWidth >= 1100;
    put(el, head(ctx, editing != null ? s.insEditCase(editing) : s.insNewCase), pad(bar,
      wide ? h('div', { style: { display: 'flex', gap: '12px', alignItems: 'flex-start' } }, h('div', { style: { flex: 3, minWidth: 0 } }, form), h('div', { style: { flex: 2, minWidth: 0 } }, preview)) : [form, preview]));
    refresh();
  }
  draw();
  load();
  return () => document.removeEventListener('keydown', onKey, true);
}

// ------------------------------------------------------------ one case
function casePage(el, ctx) {
  const number = ctx.params.number;
  let k = null;
  let st = insSettings();
  let error = null;
  async function load() {
    try { const [a, b] = await Promise.all([api.get(`/api/insurance/cases/${number}`), api.get('/api/insurance/settings')]); k = caseOf(a); st = insSettings(b); } catch (e) { error = e.message; }
    draw();
  }
  async function setStatus(v) {
    try { k = caseOf(await api.post(`/api/insurance/cases/${number}/status`, { status: v })); toast(s.insStatusChanged, 'success'); draw(); } catch (e) { if (e instanceof ApprovalPending) { sentForApproval(); load(); } else toast(e.message, 'error'); }
  }
  async function del() {
    if (!(await confirmDialog(s.insDeleteTitle, s.insDeleteBody(k.number, k.name), { ok: s.delete, danger: true }))) return;
    try { await api.post(`/api/insurance/cases/${number}/delete`, {}); toast(s.insDeleted); ctx.close(true); } catch (e) { toast(e.message, 'error'); }
  }
  function draw() {
    if (!k) return put(el, head(ctx, s.insCaseTitle(number)), error ? h('div.empty', error) : spinner());
    const kv = (key, v) => h('div', { style: { width: '230px', padding: '4px 0' } }, h('div.muted', { style: { fontSize: '12px' } }, key), h('b', v || '—'));
    const canUse = ['Admin', 'Insurance'].includes(state.user.role);
    const sel = h('select', STATUSES.map((x) => h('option', { value: x }, x)));
    sel.value = k.status;
    sel.disabled = !canUse || !!k.changeKind;
    sel.onchange = () => setStatus(sel.value);
    const pg = receiptPage(k, st, user());
    const prev = previewOf(pg);
    fitReceipt(pg);
    put(el, head(ctx, s.insCaseTitle(k.number)), pad(
      sectionCard({
        title: k.name, icon: 'assignment_ind_outlined', trailing: h('label.field.field-select.dense', { style: { width: '170px' } }, sel, h('span.field-caret', icon('expand_more', 20))),
        children: [
          h('div', { style: { display: 'flex', flexWrap: 'wrap' } },
            kv(s.date, insDate(k.date)), kv(s.insHealthNo, k.healthNo), kv(s.insInsured, k.insured), kv(s.phone, k.phone), kv(s.doctor, k.doctor), kv(s.insOperation, k.operation),
            kv(s.insTotal, insMoney(k.total)), kv(`${s.insDirectorate}${k.dirPct == null ? '' : ` (${insMoney(k.dirPct)}%)`}`, insMoney(k.dirShare)), kv(s.insPatientPays, insMoney(k.patientShare)),
            kv(s.insLab, insMoney(k.labFee)), kv(s.notes, k.notes), kv(s.insEnteredBy, k.createdBy || ''),
            kv(s.insLastEdit, k.updatedAt ? `${fmtDateTime(k.updatedAt)} · ${k.updatedBy || ''}` : ''), kv(s.insLastPrint, k.printedAt ? fmtDateTime(k.printedAt) : ''), kv(s.insLastWhatsapp, k.waAt ? fmtDateTime(k.waAt) : '')),
          k.needsReview ? appAlert({ kind: 'error', icon: 'error_outline_rounded', text: s.insNeedsReviewNote }) : null,
          k.changeKind ? appAlert({ kind: 'warning', icon: 'hourglass_top_rounded', text: s.insChangeWaitingBanner(k.changeKind, k.changeBy || '') }) : null,
        ],
      }),
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px' } },
        button(s.insPrintReceipt, { icon: 'print_rounded', onClick: async () => { await printAndMark(k, st); load(); } }),
        can('insurance_whatsapp') ? Object.assign(h('button.btn', { type: 'button', style: { background: 'var(--whatsapp, #25D366)', color: '#fff' }, onclick: async () => { const x = await whatsapp(k, st); if (x) { k = x; draw(); } } }, icon('chat_rounded', 19), h('span', s.insWhatsapp)), { disabled: !k.phone }) : null,
        button(s.insCopyMessage, { kind: 'outlined', icon: 'copy_rounded', onClick: async () => { try { await navigator.clipboard.writeText(waText(st.waTemplate, k, hospitalFor(st))); toast(s.insMessageCopied, 'success'); } catch (e) { toast(s.actionFailed(e.message), 'error'); } } }),
        Object.assign(button(s.edit, { kind: 'outlined', icon: 'edit_outlined', onClick: () => ctx.openScreen('ins-case-form', { editing: k, onClose: load }) }), { disabled: !!k.changeKind }),
        button(s.insDuplicate, { kind: 'outlined', icon: 'copy_all_outlined', onClick: () => ctx.openScreen('ins-case-form', { copyOf: k }) }),
        isAdmin() ? h('button.btn.btn-outlined', { type: 'button', style: { color: 'var(--surgery)' }, onclick: del }, icon('delete_outline_rounded', 19), h('span', s.delete)) : null),
      sectionCard({ title: s.insReceiptPreview, icon: 'receipt_outlined', children: h('div', { style: { maxWidth: '640px' } }, prev) })));
  }
  draw();
  load();
}

// ------------------------------------------------------------ the day's list
function todayPage(el, ctx) {
  let date = today();
  let l = null;
  let error = null;
  const only = !!ctx.params.onlyNoWhatsapp;
  async function load() {
    try { l = casesOf(await api.get('/api/insurance/cases', { from: date, to: date, sort: 'number', dir: 'asc', limit: '2000' })); error = null; } catch (e) { error = e.message; }
    draw();
  }
  const move = (n) => { date = n === 0 ? today() : addDays(date, n); l = null; draw(); load(); };
  function draw() {
    const shown = !l ? [] : only ? l.cases.filter((k) => k.phone && !k.waAt && k.status !== CANCELLED) : l.cases;
    const dateInput = h('input.box', { type: 'date', value: date, style: { width: '170px' } });
    dateInput.onchange = () => { if (dateInput.value) { date = dateInput.value; load(); } };
    put(el, head(ctx, s.insTodayList), pad(
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '6px', alignItems: 'center' } },
        iconButton(isArabic() ? 'chevron_right_rounded' : 'chevron_left_rounded', { title: s.insPrevDay, onClick: () => move(-1) }),
        h('b', { dir: 'ltr', style: { fontSize: '17px' } }, insDate(date)), dateInput,
        iconButton(isArabic() ? 'chevron_left_rounded' : 'chevron_right_rounded', { title: s.insNextDay, onClick: () => move(1) }),
        button(s.today, { kind: 'text', onClick: () => move(0) }),
        Object.assign(button(s.printLabel, { kind: 'outlined', icon: 'print_outlined', onClick: () => printInsList(s.insDayTitle(insDate(date)), l.cases) }), { disabled: !l })),
      error ? h('div', { style: { color: 'var(--surgery)' } }, error) : null,
      !l && !error ? spinner() : null,
      l ? [totalsBar(l.totals),
        only ? h('b', { style: { color: 'var(--warning)' } }, s.insOnlyNoWhatsapp) : null,
        !shown.length ? h('div', { style: { height: '240px' } }, emptyState('inbox_outlined', s.insNoCasesDay))
          : sectionCard({ title: s.insCasesN(shown.length), icon: 'list_alt_rounded', children: shown.map((k) => caseTile(k, () => ctx.openScreen('ins-case', { number: k.number, onClose: load }))) })] : null));
  }
  draw();
  load();
}

// ------------------------------------------------------------ search
function searchPage(el, ctx) {
  const f = { q: '', from: '', to: '', status: '', doctor: '', operation: '' };
  let limit = 100;
  let l = null;
  let error = null;
  let seq = 0;
  let sug = { doctors: [], operations: [] };
  const listHost = h('div');
  const filtersHost = h('div');
  const q = h('input', { type: 'text', placeholder: s.insSearchHint });
  let t;
  q.addEventListener('input', () => { clearTimeout(t); t = setTimeout(() => { f.q = q.value; limit = 100; load(); }, 250); });
  el.append(...[head(ctx, s.insSearch), pad(h('label.search-box', icon('search_rounded'), q), filtersHost, listHost)].filter(Boolean));
  const query = (lim) => ({ ...Object.fromEntries(Object.entries(f).filter(([, v]) => String(v).trim()).map(([k, v]) => [k, String(v).trim()])), limit: String(lim ?? limit) });
  async function load() {
    const me = ++seq;
    try { const r = casesOf(await api.get('/api/insurance/cases', query())); if (me === seq) { l = r; error = null; } } catch (e) { if (me === seq) error = e.message; }
    if (me === seq) drawList();
  }
  function drawFilters() {
    const date = (k, label) => { const i = h('input', { type: 'date', placeholder: ' ', value: f[k] }); i.onchange = () => { f[k] = i.value; limit = 100; load(); }; return h('label.field.dense', { style: { width: '160px' } }, i, h('span.field-label', label)); };
    const pick = (k, label, opts) => { const sel = h('select', h('option', { value: '' }, s.filterAll), opts.map((o) => h('option', { value: o }, o))); sel.value = f[k]; sel.onchange = () => { f[k] = sel.value; limit = 100; load(); }; return h('label.field.field-select.dense', { style: { width: '180px' } }, sel, h('span.field-label', label), h('span.field-caret', icon('expand_more', 20))); };
    put(filtersHost, h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
      date('from', s.dateFrom), date('to', s.dateTo), pick('status', s.status, STATUSES), pick('doctor', s.doctor, sug.doctors), pick('operation', s.insOperation, sug.operations),
      button(s.clear, { kind: 'text', onClick: () => { Object.keys(f).forEach((k) => { f[k] = ''; }); q.value = ''; drawFilters(); load(); } }),
      button('CSV', { kind: 'outlined', icon: 'table_view_outlined', onClick: async () => { const all = casesOf(await api.get('/api/insurance/cases', query(5000))); exportCsv(`daman-${today()}`, all.cases); } })));
  }
  function drawList() {
    if (error) return put(listHost, h('div', { style: { color: 'var(--surgery)' } }, error));
    if (!l) return put(listHost, spinner());
    put(listHost, totalsBar(l.totals), h('div', { style: { height: '12px' } }), sectionCard({
      title: s.insRecordsN(l.matched), icon: 'list_alt_rounded',
      children: [!l.cases.length ? h('div.muted', s.insNoCases) : null, l.cases.map((k) => caseTile(k, () => ctx.openScreen('ins-case', { number: k.number, onClose: load }))),
        l.matched > l.cases.length ? h('div', { style: { textAlign: 'center' } }, button(s.loadMore, { kind: 'text', onClick: () => { limit += 200; load(); } })) : null],
    }));
  }
  api.get('/api/insurance/suggest').then((r) => { sug = { doctors: (r.doctors || []).map(String), operations: (r.operations || []).map(String) }; drawFilters(); }).catch(() => {});
  drawFilters();
  drawList();
  load();
  setTimeout(() => q.focus(), 50);
}

// ------------------------------------------------------------ reports
function reportsPage(el, ctx) {
  let range = 'month';
  let exclude = true;
  let from; let to;
  let r = null;
  let error = null;
  const setRange = (x) => {
    const d = new Date();
    const t = today();
    const ymd = (dd) => `${dd.getFullYear()}-${String(dd.getMonth() + 1).padStart(2, '0')}-${String(dd.getDate()).padStart(2, '0')}`;
    range = x;
    if (x === 'today') [from, to] = [t, t];
    if (x === 'week') [from, to] = [addDays(t, -6), t];
    if (x === 'month') [from, to] = [ymd(new Date(d.getFullYear(), d.getMonth(), 1)), t];
    if (x === 'lastmonth') [from, to] = [ymd(new Date(d.getFullYear(), d.getMonth() - 1, 1)), ymd(new Date(d.getFullYear(), d.getMonth(), 0))];
    if (x === 'year') [from, to] = [`${d.getFullYear()}-01-01`, t];
    load();
  };
  async function load() {
    r = null; draw();
    try { r = await api.get('/api/insurance/report', { from, to, excludeCancelled: exclude ? '1' : '0' }); error = null; } catch (e) { error = e.message; }
    draw();
  }
  const cases = async () => casesOf(await api.get('/api/insurance/cases', { from, to, sort: 'number', dir: 'asc', limit: '5000' })).cases.filter((k) => !exclude || k.status !== CANCELLED);
  function group(title, key, label) {
    const rows = r.groups?.[key] || r[key] || [];
    return sectionCard({
      title, icon: 'table_rows_outlined',
      children: !rows.length ? h('div.muted', s.insNoData) : h('div', { style: { overflowX: 'auto' } }, h('table.data-table',
        h('tr', [title, s.insCount, s.insTotal, s.insDirectorate, s.insPatientPays, s.insLab].map((x, i) => h('th', { style: { textAlign: i ? 'end' : null } }, x))),
        rows.map((g) => h('tr', h('td', g.key ? (label ? label(g.key) : g.key) : s.insUnknown), [String(g.count), insMoney(g.total), insMoney(g.dirShare), insMoney(g.patientShare), insMoney(g.labFee)].map((v) => h('td', { style: { textAlign: 'end' } }, v)))))),
    });
  }
  function draw() {
    const ranges = { today: s.today, week: s.insLast7Days, month: s.insThisMonth, lastmonth: s.insLastMonth, year: s.insThisYear };
    const dateChip = (isFrom) => { const i = h('input.box', { type: 'date', value: isFrom ? from : to, style: { width: '160px' } }); i.onchange = () => { if (!i.value) return; range = 'custom'; if (isFrom) from = i.value; else to = i.value; load(); }; return h('label', { style: { display: 'inline-flex', alignItems: 'center', gap: '4px' } }, h('span.muted', isFrom ? s.dateFrom : s.dateTo), i); };
    const report = r ? { totals: r.totals || {}, groups: { byDoctor: r.byDoctor || [], byOperation: r.byOperation || [], byStatus: r.byStatus || [] } } : null;
    put(el, head(ctx, s.insReports), pad(
      r ? totalsBar(r.totals || {}) : null,
      h('div.chips', { style: { alignItems: 'center' } },
        Object.entries(ranges).map(([k, v]) => chip(v, range === k, () => setRange(k))), dateChip(true), dateChip(false),
        Object.assign(button(s.printLabel, { kind: 'outlined', icon: 'print_outlined', onClick: async () => printInsList(s.insReportTitle(insDate(from), insDate(to)), await cases(), { report, excludeCancelled: exclude }) }), { disabled: !r }),
        Object.assign(button('CSV', { kind: 'outlined', icon: 'table_view_outlined', onClick: async () => exportCsv(`daman-report-${today()}`, await cases()) }), { disabled: !r }),
        chip(s.insExcludeCancelled, exclude, () => { exclude = !exclude; load(); })),
      error ? h('div', { style: { color: 'var(--surgery)' } }, error) : null,
      !r && !error ? spinner() : null,
      r ? [group(s.insByDoctor, 'byDoctor'), group(s.insByOperation, 'byOperation'), (r.byStatus || []).length ? group(s.insByStatus, 'byStatus') : null, group(s.insByDay, 'byDay', insDate), group(s.insByUser, 'byUser')] : null));
  }
  setRange('month');
}

// ------------------------------------------------------------ price list
function catalogPage(el, ctx) {
  let items = null;
  const name = h('input', { type: 'text', placeholder: ' ' });
  const total = h('input', { type: 'text', placeholder: ' ', dir: 'ltr' });
  const lab = h('input', { type: 'text', placeholder: ' ', dir: 'ltr' });
  const list = h('div');
  const change = async (fn) => { try { await fn(); } catch (e) { if (e instanceof ApprovalPending) sentForApproval(); else toast(e.message, 'error'); } };
  const load = async () => { try { items = await api.get('/api/insurance/catalog'); } catch (e) { toast(e.message, 'error'); items = []; } draw(); };
  const save = async () => {
    if (!name.value.trim()) return;
    await change(() => api.put('/api/insurance/catalog', { name: name.value.trim(), total: insNum(total.value), labFee: lab.value.trim() ? insNum(lab.value) : null }));
    name.value = ''; total.value = ''; lab.value = '';
    load();
  };
  el.append(...[head(ctx, s.insCatalog), pad(h('div.muted', s.insCatalogHint),
    h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
      h('label.field.dense', { style: { width: '260px' } }, name, h('span.field-label', s.insOperation)),
      h('label.field.dense', { style: { width: '140px' } }, total, h('span.field-label', s.insTotal)),
      h('label.field.dense', { style: { width: '140px' } }, lab, h('span.field-label', s.insLab)),
      button(s.save, { onClick: save })), list)].filter(Boolean));
  function draw() {
    if (!items) return put(list, spinner());
    if (!items.length) return put(list, h('div.muted', s.insCatalogEmpty));
    put(list, items.map((it) => h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '6px' }, onclick: (e) => { if (e.target.closest('.icon-btn')) return; name.value = it.name; total.value = insMoney(it.total).replace(/,/g, ''); lab.value = it.labFee == null ? '' : insMoney(it.labFee).replace(/,/g, ''); } },
      h('div', { style: { flex: 1 } }, h('b', it.name), h('div.muted', { style: { fontSize: '12.5px' } }, `${s.insTotal}: ${insMoney(it.total)}${it.labFee == null ? '' : ` · ${s.insLab}: ${insMoney(it.labFee)}`}`)),
      iconButton('delete_outline_rounded', { title: s.delete, onClick: async () => { await change(() => api.post('/api/insurance/catalog/delete', { name: it.name })); load(); } }))));
  }
  draw();
  load();
}

// ------------------------------------------------------------ settings
function settingsPage(el, ctx) {
  const KEYS = ['hospital', 'receiptTitle', 'dirPct', 'paperW', 'paperH', 'fontSize', 'copies', 'waTemplate'];
  const inp = Object.fromEntries(KEYS.map((k) => [k, k === 'waTemplate' ? h('textarea', { rows: 10, placeholder: ' ' }) : h('input', { type: 'text', placeholder: ' ' })]));
  const admin = isAdmin();
  let loaded = false;
  const preview = h('div', { style: { maxWidth: '640px' } });
  const presets = h('div.chips', { style: { alignItems: 'center' } });
  const sample = () => ({ number: 776, date: today(), healthNo: '473259', name: 'سجى', insured: 'نفسه', phone: '07701234567', doctor: 'لميعة', operation: 'قيصرية ثالثة', status: UPLOADED, total: 1106, dirPct: 85, dirShare: 940.1, patientShare: 166, labFee: 200, notes: '' });
  const current = () => insSettings({
    hospital: inp.hospital.value, receiptTitle: inp.receiptTitle.value, dirPct: insNum(inp.dirPct.value),
    paperW: Math.min(300, Math.max(50, insNum(inp.paperW.value))), paperH: Math.min(300, Math.max(50, insNum(inp.paperH.value))),
    fontSize: Math.min(24, Math.max(6, insNum(inp.fontSize.value))), copies: Math.min(5, Math.max(1, Math.round(insNum(inp.copies.value)))), waTemplate: inp.waTemplate.value,
  });
  const show = (st) => {
    inp.hospital.value = st.hospital; inp.receiptTitle.value = st.receiptTitle; inp.dirPct.value = insMoney(st.dirPct); inp.paperW.value = insMoney(st.paperW);
    inp.paperH.value = insMoney(st.paperH); inp.fontSize.value = insMoney(st.fontSize); inp.copies.value = String(st.copies); inp.waTemplate.value = st.waTemplate;
  };
  const refresh = () => {
    const st = current();
    const pg = receiptPage(sample(), st, user());
    put(preview, previewOf(pg));
    fitReceipt(pg);
    put(presets, h('b.muted', s.insPaperSize), PAPER_PRESETS.map(([id, w, hh]) => chip(s.insPaperPreset(id), paperOf(st.paperW, st.paperH) === id, () => { inp.paperW.value = insMoney(w); inp.paperH.value = insMoney(hh); refresh(); })),
      chip(s.insPaperPreset('custom'), paperOf(st.paperW, st.paperH) === 'custom', () => {}));
  };
  KEYS.forEach((k) => inp[k].addEventListener('input', refresh));
  if (!admin) ['hospital', 'receiptTitle', 'dirPct', 'waTemplate'].forEach((k) => { inp[k].disabled = true; });
  const field = (k, label, width, hint) => h('label.field.dense', { style: { width } }, inp[k], h('span.field-label', label), hint ? h('div.muted', { style: { fontSize: '12px' } }, hint) : null);
  const save = async () => {
    try {
      const st = insSettings(await api.put('/api/insurance/settings', {
        ...(admin ? { hospital: inp.hospital.value.trim(), receiptTitle: inp.receiptTitle.value.trim(), dirPct: insNum(inp.dirPct.value), waTemplate: inp.waTemplate.value } : {}),
        paperW: insNum(inp.paperW.value), paperH: insNum(inp.paperH.value), fontSize: insNum(inp.fontSize.value), copies: Math.round(insNum(inp.copies.value)),
      }));
      show(st); refresh(); toast(s.saved, 'success');
    } catch (e) { toast(e.message, 'error'); }
  };
  el.append(...[head(ctx, s.insSettings), pad(
    sectionCard({ title: s.insReceiptSettings, icon: 'receipt_long_outlined', children: [
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '10px' } },
        field('hospital', s.insReceiptHospital, '300px', s.insReceiptHospitalHint), field('receiptTitle', s.insReceiptTitle, '300px'), field('dirPct', s.insDirPctDefault, '160px'),
        h('div', { style: { width: '100%' } }, presets),
        field('paperW', s.insPaperW, '140px'), field('paperH', s.insPaperH, '140px'), field('fontSize', s.insFontSize, '140px'), field('copies', s.insCopies, '140px')),
      !admin ? h('div.muted', { style: { marginTop: '8px' } }, s.insClerkSettingsNote) : null] }),
    sectionCard({ title: s.insWhatsappText, icon: 'chat_outlined', children: [
      h('label.field.multiline', { style: { maxWidth: '640px' } }, inp.waTemplate, h('span.field-label', s.insWhatsappTemplate)),
      h('div.chips', { style: { marginTop: '6px' } }, WA_PLACEHOLDERS.map((p) => Object.assign(h('button.chip', { type: 'button', onclick: () => {
        const ta = inp.waTemplate; const at = ta.selectionStart ?? ta.value.length; ta.value = ta.value.slice(0, at) + p + ta.value.slice(at); refresh();
      } }, p), { disabled: !admin }))),
      h('div.muted', { style: { fontSize: '12.5px', marginTop: '6px' } }, s.insWhatsappNeverSent)] }),
    h('div', { style: { display: 'flex', gap: '8px' } }, button(s.save, { onClick: save }), button(s.insTestPrint, { kind: 'outlined', icon: 'print_outlined', onClick: () => printReceipt(sample(), current(), user()) })),
    sectionCard({ title: s.insReceiptPreview, icon: 'preview_outlined', children: preview }))].filter(Boolean));
  api.get('/api/insurance/settings').then((j) => { show(insSettings(j)); loaded = true; refresh(); }).catch((e) => toast(e.message, 'error'));
  return () => { loaded = false; };
}

// ------------------------------------------------------------ the check
function checkPage(el, ctx) {
  let items = null;
  let undoable = 0;
  let busy = false;
  const load = async () => {
    try { const m = await api.get('/api/insurance/check'); items = (m.cases || []).map((e) => ({ kase: caseOf(e.case), fix: e.fix || null })); undoable = Math.round(m.undoable || 0); } catch (e) { toast(e.message, 'error'); }
    draw();
  };
  const run = async (fn, done) => { busy = true; draw(); try { toast(done(await fn()), 'success'); } catch (e) { toast(e.message, 'error'); } busy = false; load(); };
  const why = (fix) => (fix.why?.patientPct != null ? s.insWhyPatientPct(String(fix.why.patientPct)) : s.insWhyDefaultPct(insMoney(fix.why?.defaultPct)));
  function draw() {
    const fixable = (items || []).filter((e) => e.fix).length;
    put(el, head(ctx, s.insCheck), pad(
      h('div.muted', s.insCheckHint),
      h('div', { style: { display: 'flex', gap: '8px', flexWrap: 'wrap' } },
        Object.assign(button(s.insFixAll(fixable), { icon: 'auto_fix_high_rounded', onClick: async () => { if (await confirmDialog('', s.insFixAllConfirm(fixable))) run(async () => Math.round((await api.post('/api/insurance/check/apply', { all: true })).fixed), s.insFixedN); } }), { disabled: busy || !fixable }),
        Object.assign(button(s.insUndoFixes(undoable), { kind: 'outlined', icon: 'undo_rounded', onClick: async () => { if (await confirmDialog('', s.insUndoConfirm(undoable))) run(async () => Math.round((await api.post('/api/insurance/check/undo', {})).undone), s.insUndoneN); } }), { disabled: busy || !undoable })),
      !items ? spinner() : !items.length ? appAlert({ kind: 'success', icon: 'check_circle_outline_rounded', text: s.insAllAmountsOk }) : items.map((e) => h('div.card.card-pad', { style: { display: 'flex', gap: '8px', alignItems: 'center' } },
        h('div', { style: { flex: 1 } }, h('b', `${e.kase.number} · ${e.kase.name}`),
          h('div.muted', { style: { fontSize: '12.5px', whiteSpace: 'pre-line' } }, `${s.insTotal} ${insMoney(e.kase.total)} · ${s.insDirectorate} ${insMoney(e.kase.dirShare)} · ${s.insPatientPays} ${insMoney(e.kase.patientShare)}\n${!e.fix ? s.insFixByHand : `→ ${s.insDirectorate} ${insMoney(e.fix.dirShare)} / ${s.insPatientPays} ${insMoney(e.fix.patientShare)} (${why(e.fix)})`}`)),
        e.fix ? Object.assign(button(s.insApply, { kind: 'text', onClick: () => run(async () => Math.round((await api.post('/api/insurance/check/apply', { numbers: [e.kase.number] })).fixed), s.insFixedN) }), { disabled: busy }) : null,
        button(s.edit, { kind: 'text', onClick: () => ctx.openScreen('ins-case-form', { editing: e.kase, onClose: load }) })))));
  }
  draw();
  load();
}

// ------------------------------------------------------------ the bin
function trashPage(el, ctx) {
  let items = null;
  const load = async () => { try { items = (await api.get('/api/insurance/trash')).map(caseOf); } catch (e) { toast(e.message, 'error'); items = []; } draw(); };
  function draw() {
    put(el, head(ctx, s.insTrash), !items ? spinner() : !items.length ? h('div', { style: { height: '60vh' } }, emptyState('delete_outline_rounded', s.insTrashEmpty))
      : pad(items.map((k) => h('div.card.list-tile', h('div', { style: { flex: 1 } }, h('b', `${k.number} · ${k.name}`), h('div.muted', { style: { fontSize: '12.5px' } }, s.insDeletedBy(fmtDateTime(k.deletedAt), k.deletedBy || ''))),
        button(s.insRestore, { kind: 'text', icon: 'restore_rounded', onClick: async () => { await api.post(`/api/insurance/trash/${k.number}/restore`, {}); toast(s.insRestored(k.number), 'success'); load(); } })))));
  }
  draw();
  load();
}

// ------------------------------------------------------------ import
function importPage(el, ctx) {
  let data = null; let preview = null; let done = null; let file = null; let error = null; let busy = false; let withSettings = true;
  const pick = () => {
    const input = h('input', { type: 'file', accept: '.json' });
    input.onchange = async () => {
      const fl = input.files[0];
      if (!fl) return;
      busy = true; error = null; preview = null; done = null; file = fl.name; draw();
      try {
        try { data = JSON.parse(await fl.text()); } catch { throw new Error(serverErrorText('ins_import_invalid', {}, isArabic()) || 'invalid'); }
        delete data.users; delete data.audit;
        preview = await api.post('/api/insurance/import', { data, dryRun: true, withSettings: false });
      } catch (e) { error = e.message; }
      busy = false; draw();
    };
    input.click();
  };
  const run = async () => { busy = true; draw(); try { done = await api.post('/api/insurance/import', { data, dryRun: false, withSettings }); preview = null; } catch (e) { error = e.message; } busy = false; draw(); };
  function draw() {
    const p = done || preview;
    const line = (k, v) => h('div', { style: { display: 'flex', padding: '2px 0' } }, h('span', { style: { flex: 1 } }, k), h('b', v == null ? '—' : String(v)));
    const cb = h('input', { type: 'checkbox' });
    cb.checked = withSettings;
    cb.onchange = () => { withSettings = cb.checked; };
    put(el, head(ctx, s.insImport), pad(
      h('div.muted', s.insImportHint), h('div.muted', { style: { fontWeight: 700 } }, s.insImportNever),
      h('div', Object.assign(button(s.chooseBackupFile, { kind: 'outlined', icon: 'upload_file_rounded', onClick: pick }), { disabled: busy })),
      file ? h('div.muted', file) : null,
      error ? h('div', { style: { color: 'var(--surgery)' } }, error) : null,
      p ? sectionCard({
        title: done ? s.saved : s.importPreviewTitle, icon: done ? 'check_circle_rounded' : 'preview_outlined',
        children: [
          line(s.insImportCases, p.cases), line(done ? s.insImported : s.insToImport, done ? p.imported : p.toImport), line(s.insImportExisting, p.existing),
          line(s.insImportInvalid, p.invalid), line(s.insImportLinked, p.linked), line(s.insImportCatalog, p.catalog),
          line(s.importDates, p.dateFrom == null ? null : `${insDate(p.dateFrom)} – ${insDate(p.dateTo)}`), line(s.insImportNeedsReview, p.needsReview), line(s.insImportNext, p.nextNumber),
          preview && p.hasSettings === true ? h('label.check-row', cb, h('span', s.insImportSettings)) : null,
          preview ? h('div', { style: { textAlign: 'end', marginTop: '12px' } }, Object.assign(button(s.bloodImportNow, { icon: 'download_done_rounded', onClick: run }), { disabled: busy })) : null,
        ],
      }) : null));
  }
  draw();
}

// ------------------------------------------------------------ log
function logPage(el, ctx) {
  put(el, head(ctx, s.insLog), spinner());
  api.get('/api/insurance/log').then((rows) => {
    put(el, head(ctx, s.insLog), !rows.length ? h('div', { style: { height: '60vh' } }, emptyState('history_rounded', s.insLogEmpty))
      : pad(h('div.card', rows.map((r) => h('div', { style: { padding: '8px 14px', borderBottom: '1px solid var(--divider)' } },
        h('div', `${s.insLogAction(String(r.action))}${r.number == null ? '' : ` · ${r.number}`}`), h('div.muted', { style: { fontSize: '12.5px' } }, `${fmtDateTime(r.at)} · ${r.username}`))))));
  }).catch(() => put(el, head(ctx, s.insLog), h('div', { style: { height: '60vh' } }, emptyState('history_rounded', s.insLogEmpty))));
}
