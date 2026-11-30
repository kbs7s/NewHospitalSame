// Letters (letters_screens.dart): the list with its views, a new outgoing
// letter with the live A4 preview, registering an incoming letter, and one
// letter with its scans, versions and history.
import { api } from '../api.js';
import { s, fmtDate, fmtDateTime, isArabic } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, fab, emptyState, spinner, confirmDialog } from '../ui.js';
import { state, can } from '../state.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { chip } from '../kit.js';
import { downloadCsv } from '../csv.js';
import { previewOf } from '../print/engine.js';
import { printTable } from '../print/money.js';
import { letterPreviewPage, printLetter } from '../print/letter.js';
import {
  LETTER_TYPES, LETTER_FORMS, DEFAULT_SUBJECTS, isTable, typeIcon, letterDate, letterBody, canUseLetters, canEditLetter, canCancelLetter,
  letterTone, letterStatusText, letterTile, printedDate, loadLetterSettings, printChoices, pickPatientForLetter,
} from '../letters.js';

const tr = (en, ar) => (isArabic() ? ar : en);

// ---- Templates with fields (the HTML program's custom document types):
// {{Field name}} becomes an input; [[male|female]] follows the patient's sex.
export const templateFields = (body) => [...new Set([...String(body || '').matchAll(/\{\{\s*([^{}]+?)\s*\}\}/g)].map((m) => m[1]))];
export const templateUsesSex = (body) => /\[\[[^\[\]|]*\|[^\[\]]*\]\]/.test(String(body || ''));
export function templateText(body, values, female) {
  return String(body || '')
    .replace(/\[\[([^\[\]|]*)\|([^\[\]]*)\]\]/g, (_, m, f) => (female ? f : m))
    .replace(/\{\{\s*([^{}]+?)\s*\}\}/g, (_, k) => {
      const v = String(values[k] ?? '').trim();
      return /^\d{4}-\d{2}-\d{2}$/.test(v) ? letterDate(v) : v || '(   )';
    });
}
const tplKind = (label) => (/تاريخ|date/i.test(label) ? 'date' : /وقت|ساعة|time/i.test(label) ? 'time' : 'text');
const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const head = (ctx, title, actions) => (ctx.layer ? h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title), actions ? h('div.head-actions', actions) : null) : null);

export function render(el, ctx) {
  if (ctx.name === 'letter') return viewPage(el, ctx);
  if (ctx.name === 'letter-out') return outgoingPage(el, ctx);
  if (ctx.name === 'letter-in') return incomingPage(el, ctx);
  return listPage(el, ctx);
}

/** The scan picker (PDF and pictures). */
function pickScans() {
  return new Promise((resolve) => {
    const input = h('input', { type: 'file', accept: '.pdf,.jpg,.jpeg,.png', multiple: true });
    input.onchange = () => resolve([...input.files]);
    input.click();
  });
}
async function uploadScan(id, file) {
  const r = await fetch(`${api.base}/api/letters/${id}/attachments`, {
    method: 'POST', body: file,
    headers: { Authorization: `Bearer ${api.token}`, 'Content-Type': 'application/octet-stream', 'X-File-Name': encodeURIComponent(file.name), 'X-App-Platform': 'web' },
  });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(data.error || `HTTP ${r.status}`);
  return data;
}

function patientChip(p, { onPick, onClear } = {}) {
  return sectionCard({
    title: s.aboutPatient, icon: 'person_outline_rounded',
    trailing: onPick ? button(s.choosePatient, { kind: 'text', icon: 'person_search_outlined', small: true, onClick: onPick }) : null,
    children: !p ? h('div.faint', s.noPatientChosen) : h('div', { style: { display: 'flex', alignItems: 'center' } },
      h('div', { style: { flex: 1 } }, h('b', p.pName || p.pid),
        h('div.muted', { style: { fontSize: '12.5px' } }, [`${s.patientId}: ${p.pid}`, p.pAge ? s.ageYears(p.pAge) : null, p.pSex ? s.sexLabel(p.pSex) : null, p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : null].filter(Boolean).join('  ·  '))),
      onClear ? iconButton('close_rounded', { title: s.cancel, onClick: onClear }) : null),
  });
}

// ------------------------------------------------------------ the list
function listPage(el, ctx) {
  let view = ctx.params.view || 'today';
  let type = '';
  let from = '';
  let to = '';
  let items = [];
  let total = 0;
  let pages = 0;
  let loading = true;
  let error = null;
  let stats = null;
  const q = h('input', { type: 'text', placeholder: s.searchLettersHint });
  q.addEventListener('keydown', (e) => { if (e.key === 'Enter') load(); });
  const statsHost = h('div');
  const bar = h('div');
  const body = h('div');
  el.append(...[head(ctx, s.letters), h('div', { style: { maxWidth: '1200px', margin: '0 auto', padding: '16px 16px 96px', width: '100%', display: 'flex', flexDirection: 'column', gap: '10px' } }, statsHost, bar, body), fab(s.add, 'add_rounded', newLetter)].filter(Boolean));
  const open = (l) => ctx.openScreen('letter', { id: l.id, onClose: load });

  function query(page, pageSize = 50) {
    const now = new Date();
    const dayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const outgoing = ['today', 'all', 'sick'].includes(view);
    const iso = (d) => d.toISOString();
    return {
      direction: outgoing ? 'outgoing' : view === 'drafts' ? null : 'incoming',
      status: view === 'drafts' ? 'draft' : null,
      unanswered: view === 'unanswered' ? 'true' : null,
      letterType: view === 'sick' ? 'sick_leave' : view === 'all' ? type || null : null,
      from: view === 'today' ? iso(dayStart) : view === 'all' && from ? iso(new Date(`${from}T00:00`)) : null,
      to: view === 'today' ? iso(new Date(dayStart.getTime() + 864e5)) : view === 'all' && to ? iso(new Date(new Date(`${to}T00:00`).getTime() + 864e5)) : null,
      q: q.value.trim() || null, page: String(page), pageSize: String(pageSize),
    };
  }
  async function load() {
    loading = true; error = null; draw();
    api.get('/api/letters/stats').then((x) => { stats = x; drawStats(); }).catch(() => {});
    try { const d = await api.get('/api/letters', query(1)); items = d.items; total = d.total; pages = 1; } catch (e) { error = e.message; }
    loading = false; draw();
  }
  async function more() {
    try { const d = await api.get('/api/letters', query(pages + 1)); items = items.concat(d.items); total = d.total; pages++; draw(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }
  function drawStats() {
    if (!stats) return put(statsHost);
    const cells = [[s.letterStatsAll, stats.all], [s.letterStatsToday, stats.today], [s.letterStatsMonth, stats.month], ...LETTER_TYPES.map((t) => [s.letterTypeLabel(t), stats.byType?.[t] ?? 0])];
    put(statsHost, h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px' } }, cells.map(([label, v], i) => h('div.letter-stat', { class: i === 0 ? 'first' : '' }, h('b', String(v ?? 0)), h('span', label)))));
  }
  async function everything() {
    const all = [];
    for (let page = 1; ; page++) {
      const d = await api.get('/api/letters', query(page, 200));
      all.push(...d.items);
      if (!d.items.length || all.length >= d.total) return all;
    }
  }
  function table(letters) {
    const day = (l) => ymd(printedDate(l));
    if (view === 'sick') {
      return [[s.letterNumberField, s.letterDate, s.letterPatientName, s.employer, s.letterFieldLabel('job'), s.letterFieldLabel('admissionDate'), s.letterFieldLabel('dischargeDate'), s.letterFieldLabel('doctor'), s.period],
        letters.map((l) => [l.number, day(l), l.patientName, l.correspondent, l.fields?.job, l.fields?.admissionDate, l.fields?.dischargeDate, l.fields?.doctor, l.fields?.periodText])];
    }
    return [[s.letterNumberField, s.letterDate, s.allTypes, s.recipient, s.letterSubject, s.letterPatientName, s.writer, s.status],
      letters.map((l) => [l.number, day(l), l.direction === 'incoming' ? s.incomingLetters : s.letterTypeLabel(l.letterType), l.correspondent, l.subject, l.patientName, l.writerName || l.createdBy, s.documentStatus(l.status)])];
  }
  const viewTitle = () => ({ today: s.todayLetters, sick: s.sickLeaves, incoming: s.incomingLetters, unanswered: s.unansweredLetters, drafts: s.draftLetters })[view] || s.allLetters;
  async function exportAs(what) {
    try {
      const [headers, rows] = table(await everything());
      const d = new Date();
      const name = `letters_${view}_${ymd(d).replace(/-/g, '')}_${String(d.getHours()).padStart(2, '0')}${String(d.getMinutes()).padStart(2, '0')}`;
      if (what === 'csv') { downloadCsv(name, headers, rows); toast(s.fileSaved(`${name}.csv`), 'success'); } else printTable(viewTitle(), headers, rows);
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }
  async function newLetter() {
    const choice = await dialog({
      content: (close) => h('div', { style: { display: 'flex', flexDirection: 'column', minWidth: '320px' } },
        LETTER_TYPES.map((t) => h('button.menu-item', { type: 'button', onclick: () => close(t) }, icon(({ medical_report: 'medical_information_outlined', confirmation: 'verified_outlined', sick_leave: 'sick_outlined', birth: 'child_friendly_outlined' })[t] || 'outbox_outlined', 22), h('span', s.letterTypeLabel(t)))),
        h('button.menu-item', { type: 'button', onclick: () => close('incoming') }, icon('move_to_inbox_outlined', 22), h('span', s.registerIncoming)),
        h('button.menu-item', { type: 'button', onclick: () => close('patient') }, icon('person_search_outlined', 22), h('span', s.letterForPatient))),
    });
    if (!choice) return;
    if (choice === 'incoming') return ctx.openScreen('letter-in', { onClose: load });
    if (choice === 'patient') { const p = await pickPatientForLetter(); if (p) ctx.openScreen('letter-out', { patient: p, onClose: load }); return; }
    ctx.openScreen('letter-out', { initialType: choice, onClose: load });
  }
  function draw() {
    const views = [['today', s.todayLetters], ['all', s.allLetters], ['sick', s.sickLeaves], ['incoming', s.incomingLetters], ['unanswered', s.unansweredLetters], ['drafts', s.draftLetters]];
    const typeSel = h('select', h('option', { value: '' }, s.allTypes), LETTER_TYPES.map((t) => h('option', { value: t }, s.letterTypeLabel(t))));
    typeSel.value = type;
    typeSel.onchange = () => { type = typeSel.value; load(); };
    const date = (val, set) => { const i = h('input.box', { type: 'date', value: val, style: { width: '150px' } }); i.onchange = () => { set(i.value); load(); }; return i; };
    const menu = iconButton('ios_share_rounded', { title: s.exportOrPrint, onClick: async () => {
      const what = await dialog({ content: (close) => h('div', { style: { display: 'flex', flexDirection: 'column' } }, h('button.menu-item', { type: 'button', onclick: () => close('csv') }, s.exportExcel), h('button.menu-item', { type: 'button', onclick: () => close('pdf') }, s.exportPdf)) });
      if (what) exportAs(what);
    } });
    put(bar, h('div.chips', views.map(([v, l]) => chip(l, view === v, () => { view = v; load(); }))),
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center', marginTop: '8px' } },
        h('label.search-box', { style: { maxWidth: '320px' } }, icon('search_rounded'), q),
        view === 'all' ? [h('label.field.field-select.dense', { style: { width: '200px' } }, typeSel, h('span.field-caret', icon('expand_more', 20))), date(from, (v) => { from = v; }), date(to, (v) => { to = v; }),
          from || to ? iconButton('close_rounded', { title: s.clear, onClick: () => { from = ''; to = ''; load(); } }) : null] : null,
        iconButton('tune_rounded', { title: s.letterPrintSettings, onClick: () => ctx.openScreen('letter-settings', { printOnly: state.user.role !== 'Admin' }) }),
        menu,
        total > 0 ? h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(items.length, total)) : null));
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (loading && !items.length) return put(body, spinner());
    if (!items.length) return put(body, h('div', { style: { height: '50vh' } }, emptyState('mail_outline_rounded', s.noLetters, s.lettersHint)));
    const moreBtn = items.length < total ? h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(items.length, total)), button(s.loadMore, { kind: 'outlined', small: true, onClick: more })) : null;
    if (view === 'sick' && window.innerWidth >= 1000) {
      const [headers, rows] = table(items);
      put(body, h('div.card', { style: { overflowX: 'auto' } }, h('table.data-table', h('thead', h('tr', headers.map((x) => h('th', x)))),
        h('tbody', items.map((l, i) => h('tr.click', { onclick: () => open(l) }, rows[i].map((v, k) => h('td', { style: { whiteSpace: 'normal' } }, k === 5 || k === 6 ? letterDate(v) : (v ?? '')))))))), moreBtn);
      return;
    }
    put(body, items.map((l) => letterTile(l, () => open(l))), moreBtn);
  }
  draw();
  load();
}

// ------------------------------------------------------------ incoming
function incomingPage(el, ctx) {
  const f = { from: '', ref: '', date: '', subject: '', notes: '' };
  let patient = null;
  const files = [];
  let busy = false;
  const inp = (k, label, opts = {}) => {
    const i = opts.multiline ? h('textarea', { rows: 3, placeholder: ' ' }) : h('input', { type: opts.type || 'text', placeholder: ' ', max: opts.max });
    i.value = f[k];
    i.addEventListener('input', () => { f[k] = i.value; });
    return h(`label.field${opts.multiline ? '.multiline' : ''}`, i, h('span.field-label', label));
  };
  async function register() {
    if (!f.from.trim() || !f.subject.trim()) { toast(s.required, 'warning'); return; }
    if (!(await confirmDialog(s.registerLetterQ, s.registerLetterHint, { ok: s.register }))) return;
    busy = true; draw();
    try {
      let letter = await api.post('/api/letters', { direction: 'incoming', correspondent: f.from.trim(), theirReference: f.ref.trim(), ...(f.date ? { letterDate: f.date } : {}), subject: f.subject.trim(), notes: f.notes.trim(), ...(patient ? { pid: patient.pid } : {}) });
      for (const file of files) letter = await uploadScan(letter.id, file);
      toast(s.letterRegistered(letter.number || ''), 'success');
      const onClose = ctx.params.onClose;
      ctx.params.onClose = null;
      ctx.close();
      ctx.openScreen('letter', { id: letter.id, onClose });
    } catch (e) { busy = false; draw(); toast(s.actionFailed(e.message), 'error'); }
  }
  function draw() {
    const reg = button(s.register, { icon: 'move_to_inbox_outlined', onClick: register });
    reg.disabled = busy;
    put(el, head(ctx, s.registerIncoming, reg), h('div', { style: { maxWidth: '760px', margin: '0 auto', padding: '20px', display: 'flex', flexDirection: 'column', gap: '14px', width: '100%' } },
      inp('from', `${s.correspondentFrom} *`),
      h('div', { style: { display: 'flex', gap: '12px' } }, h('div', { style: { flex: 1 } }, inp('ref', s.theirReference)), h('div', { style: { flex: 1 } }, inp('date', s.letterDate, { type: 'date', max: ymd(new Date()) }))),
      inp('subject', `${s.letterSubject} *`), inp('notes', s.letterNotes, { multiline: true }),
      patientChip(patient, { onPick: async () => { const p = await pickPatientForLetter(); if (p) { patient = p; draw(); } }, onClear: patient ? () => { patient = null; draw(); } : null }),
      sectionCard({
        title: s.scans, icon: 'attach_file_rounded',
        trailing: button(s.addScan, { kind: 'text', icon: 'add_rounded', small: true, onClick: async () => { files.push(...(await pickScans())); draw(); } }),
        children: files.map((file, i) => h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', padding: '4px 0' } }, icon('description_outlined', 22), h('div', { style: { flex: 1 } }, h('div', file.name), h('div.muted', `${Math.ceil(file.size / 1024)} KB`)), iconButton('close_rounded', { onClick: () => { files.splice(i, 1); draw(); } }))),
      }),
      busy ? spinner() : null));
  }
  draw();
}

// ------------------------------------------------------------ outgoing
export function outgoingPage(el, ctx) {
  // ctx.embed (the letters workspace): no page head, the toolbar on top, and
  // after saving the letter stays in the workspace (embed.saved).
  const embed = ctx.embed || null;
  const e = ctx.params.existing || null;
  const r = ctx.params.replyTo || null;
  const src = e || ctx.params.copyOf || null;
  let letter = e;
  let type = src?.letterType || ctx.params.initialType || (r ? 'free' : 'medical_report');
  let language = src?.language || 'ar';
  const v = {
    number: e?.number || '', to: src?.correspondent || r?.correspondent || '', subject: src?.subject ?? (r ? r.subject : DEFAULT_SUBJECTS[type]),
    patientName: src?.patientName || ctx.params.patient?.pName || '', body: src?.body || '', signName: src?.signatoryName || '', signTitle: src?.signatoryTitle || '',
    notes: src?.notes || '', date: e?.letterDate || ymd(new Date()), cc: src?.fields?.cc || '', att: src?.fields?.att || '',
  };
  const field = {};
  const sex = {};
  const touchedSex = new Set();
  for (const forms of Object.values(LETTER_FORMS)) for (const fd of forms) {
    if (fd.kind === 'sex' || fd.kind === 'babySex') sex[fd.key] ??= src?.fields?.[fd.key] ?? (fd.initial && type === 'birth' ? fd.initial : 'M');
    else field[fd.key] ??= src?.fields?.[fd.key] ?? (!src && fd.kind === 'choice' ? fd.options[0] : '');
  }
  let patient = ctx.params.patient || (src?.pid ? { pid: src.pid, pName: src.patientName } : r?.pid ? { pid: r.pid, pName: r.patientName } : null);
  let bodyEdited = !!(src && src.body);
  // A template with fields in use (free letters): its text, name and values.
  let tpl = src?.fields?.tplBody ? { name: src.fields.tplName || '', body: src.fields.tplBody } : null;
  const tplVals = {};
  for (const [k, x] of Object.entries(src?.fields || {})) if (k.startsWith('tpl:')) tplVals[k.slice(4)] = x;
  let busy = false;
  let checkRequired = false;
  let settings = {};
  let suggestions = {};
  const editingIssued = () => letter?.status === 'issued';

  const fieldValues = () => {
    const out = { ...(e && e.letterType === type ? e.fields || {} : {}) };
    for (const fd of LETTER_FORMS[type]) {
      if (fd.kind === 'sex' || fd.kind === 'babySex') out[fd.key] = sex[fd.key];
      else if (String(field[fd.key] || '').trim()) out[fd.key] = String(field[fd.key]).trim();
    }
    if (isTable(type) && v.body.trim()) out.diagnosis = v.body.trim();
    for (const k of Object.keys(out)) if (k.startsWith('tpl:') || k === 'tplBody' || k === 'tplName') delete out[k];
    if (type === 'free' && tpl) {
      out.tplName = tpl.name; out.tplBody = tpl.body;
      if (templateUsesSex(tpl.body)) out.patientSex = sex.patientSex;
      for (const k of templateFields(tpl.body)) if (String(tplVals[k] ?? '').trim()) out[`tpl:${k}`] = String(tplVals[k]).trim();
    }
    if (v.cc.trim()) out.cc = v.cc.trim(); else delete out.cc;
    if (v.att.trim()) out.att = v.att.trim(); else delete out.att;
    return out;
  };
  const fillFromPatient = (p) => {
    if (p.pName) v.patientName = p.pName;
    if (p.pSex === 'M' || p.pSex === 'F') sex.patientSex = p.pSex;
    const day = (t) => (t && t.length >= 10 ? t.slice(0, 10) : null);
    if (day(p.timeIn) && !field.admissionDate) field.admissionDate = day(p.timeIn);
    if (day(p.timeOut) && !field.dischargeDate) field.dischargeDate = day(p.timeOut);
    if (p.pWork && !field.job) field.job = p.pWork;
    if (p.location && !field.address) field.address = p.location;
    if (p.doctorName && !field.doctor) field.doctor = p.doctorName;
  };
  if (ctx.params.patient) fillFromPatient(ctx.params.patient);
  const refill = () => {
    if (type !== 'free') v.body = letterBody(type, v.patientName, fieldValues());
    else if (tpl) v.body = templateText(tpl.body, tplVals, sex.patientSex === 'F');
  };
  if (!bodyEdited) refill();
  const values = () => ({
    language, letterType: type, fields: fieldValues(), patientName: v.patientName.trim(), correspondent: v.to.trim(), subject: v.subject.trim(), body: v.body.trim(),
    signatoryName: v.signName.trim(), signatoryTitle: v.signTitle.trim(), notes: v.notes.trim(), ...(/^\d{4}-\d{2}-\d{2}$/.test(v.date.trim()) ? { letterDate: v.date.trim() } : {}),
    pid: patient?.pid ?? null, ...(!letter || letter.status === 'draft' ? { replyToId: e?.replyToId ?? r?.id ?? null } : {}),
  });
  const draftLetter = () => ({
    id: letter?.id || 0, number: editingIssued() ? letter.number : (v.number.trim() || null), direction: 'outgoing', status: editingIssued() ? 'issued' : 'draft',
    language, letterType: type, subject: v.subject.trim(), body: v.body, correspondent: v.to.trim(), patientName: v.patientName.trim(), pid: patient?.pid,
    signatoryName: v.signName.trim(), signatoryTitle: v.signTitle.trim(), letterDate: /^\d{4}-\d{2}-\d{2}$/.test(v.date.trim()) ? v.date.trim() : letter?.letterDate,
    fields: fieldValues(), writerName: letter?.writerName || state.user.username, createdBy: letter?.createdBy || '', replyTo: r ? { id: r.id, number: r.number } : null,
  });

  const missing = () => !v.to.trim() || !v.subject.trim() || !v.body.trim();
  async function saveIssued() {
    if (editingIssued()) return (letter = await api.put(`/api/letters/${letter.id}`, values()));
    const number = v.number.trim();
    let allowDuplicate = false;
    for (;;) {
      try {
        if (!letter) return (letter = await api.post('/api/letters', { direction: 'outgoing', ...values(), issue: true, ...(number ? { number } : {}), ...(allowDuplicate ? { allowDuplicateNumber: true } : {}) }));
        await api.put(`/api/letters/${letter.id}`, values());
        return (letter = await api.post(`/api/letters/${letter.id}/issue`, { ...(number ? { number } : {}), ...(allowDuplicate ? { allowDuplicateNumber: true } : {}) }));
      } catch (x) {
        if (x.code !== 'letter_number_taken' || allowDuplicate) throw x;
        const p = x.params || {};
        const ok = await confirmDialog(s.numberTakenTitle(number), p.type ? s.numberTakenBy(s.letterTypeLabel(p.type), p.who || '') : s.numberTakenBody, { ok: s.saveAnyway });
        if (!ok) return null;
        allowDuplicate = true;
      }
    }
  }
  async function run(fn) { busy = true; refreshButtons(); try { await fn(); } catch (x) { toast(s.actionFailed(x.message), 'error'); } busy = false; refreshButtons(); }
  async function saveAndPrint() {
    checkRequired = true;
    if (missing()) { draw(); return; }
    await run(async () => {
      let saved = await saveIssued();
      if (!saved) return;
      if (saved.status === 'draft') saved = letter = await api.post(`/api/letters/${saved.id}/issue`, {});
      printLetter(saved, settings, printChoices);
      toast(s.documentIssued(saved.number || ''), 'success');
      if (embed) { embed.saved(saved); return; }
      const onClose = ctx.params.onClose;
      ctx.params.onClose = null;
      ctx.close();
      ctx.openScreen('letter', { id: saved.id, onClose });
    });
  }
  // Save to the archive (issued, with its number) without printing.
  async function saveArchive() {
    checkRequired = true;
    if (missing()) { draw(); return; }
    await run(async () => {
      let saved = await saveIssued();
      if (!saved) return;
      if (saved.status === 'draft') saved = letter = await api.post(`/api/letters/${saved.id}/issue`, {});
      toast(s.documentIssued(saved.number || ''), 'success');
      if (embed) embed.saved(saved);
    });
  }
  async function saveDraft() {
    checkRequired = false;
    await run(async () => {
      letter = letter ? await api.put(`/api/letters/${letter.id}`, values()) : await api.post('/api/letters', { direction: 'outgoing', ...values() });
      toast(s.draftSaved, 'success');
    });
  }
  async function openTemplates() {
    let list;
    try { list = await api.get('/api/letters/templates'); } catch (x) { toast(s.couldNotLoad(x.message), 'error'); return; }
    const chosen = await dialog({
      title: s.letterTemplates, wide: true,
      content: (close) => {
        const host = h('div');
        const drawList = () => put(host, !list.length ? h('div.faint', { style: { padding: '32px', textAlign: 'center', fontWeight: 700 } }, s.noLetterTemplates)
          : list.map((t) => h('div.card.card-pad', { style: { marginBottom: '8px', display: 'flex', gap: '8px', alignItems: 'flex-start' } },
            h('div', { style: { flex: 1, cursor: 'pointer' }, onclick: () => close(t) }, h('b', t.name), h('div.muted', { style: { whiteSpace: 'pre-line', fontSize: '12.5px', maxHeight: '4.5em', overflow: 'hidden' } }, t.body)),
            button(s.letterInsert, { small: true, onClick: () => close(t) }),
            iconButton('delete_outline_rounded', { title: s.delete, onClick: async () => { try { await api.del(`/api/letters/templates/${t.id}`); list = list.filter((x) => x !== t); drawList(); } catch (x) { toast(s.actionFailed(x.message), 'error'); } } }))));
        drawList();
        return h('div', h('div.muted', { style: { fontSize: '12.5px', marginBottom: '8px' } }, s.letterTemplatesHint), host);
      },
      actions: (close) => [button(s.closePane, { kind: 'text', onClick: () => close(null) })],
    });
    if (!chosen) return;
    if (type !== 'free') setType('free');
    if (chosen.subject && (!v.subject.trim() || v.subject.trim() === (DEFAULT_SUBJECTS[type] || ''))) v.subject = chosen.subject;
    if (templateFields(chosen.body).length || templateUsesSex(chosen.body)) {
      tpl = { name: chosen.name, body: chosen.body };
      bodyEdited = false;
      refill();
    } else {
      tpl = null;
      v.body = chosen.body;
      bodyEdited = true;
    }
    draw();
    toast(s.letterTemplateInserted, 'success');
  }
  async function saveAsTemplate() {
    if (!v.body.trim()) return toast(s.letterWriteFirst, 'warning');
    const name = h('input', { type: 'text', placeholder: ' ' });
    const ok = await dialog({ title: s.letterSaveAsTemplate, content: () => h('label.field', name, h('span.field-label', s.letterTemplateName)), actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })] });
    if (!ok || !name.value.trim()) return;
    try { await api.post('/api/letters/templates', { name: name.value.trim(), body: v.body.trim(), subject: v.subject.trim() }); toast(s.letterTemplateSaved, 'success'); } catch (x) { toast(s.actionFailed(x.message), 'error'); }
  }
  function setType(t) {
    const oldDefault = DEFAULT_SUBJECTS[type] || '';
    if (!v.subject.trim() || v.subject.trim() === oldDefault) v.subject = DEFAULT_SUBJECTS[t] || '';
    type = t;
    if (t !== 'free') tpl = null;
    if (!touchedSex.has('doctorSex')) sex.doctorSex = t === 'birth' ? 'F' : 'M';
    if (!bodyEdited) refill();
    draw();
  }
  let lookupTimer;
  function reportNumberChanged() {
    if (type !== 'confirmation') return;
    clearTimeout(lookupTimer);
    const n = String(field.reportNumber || '').trim();
    if (!/^\d+$/.test(n)) return;
    lookupTimer = setTimeout(async () => {
      try {
        const found = await api.get(`/api/letters/by-number/${encodeURIComponent(n)}`);
        if (!found) return;
        if (!field.reportDate) field.reportDate = String(found.letterDate || '');
        if (!v.patientName.trim()) v.patientName = String(found.patientName || '');
        if (typeof found.patientSex === 'string') sex.patientSex = found.patientSex;
        if (!bodyEdited) refill();
        draw();
        toast(s.reportFound(n));
      } catch { /* none */ }
    }, 500);
  }
  const suggestList = async (key) => {
    if (suggestions[key]) return suggestions[key];
    try { suggestions[key] = await api.get('/api/letters/suggestions', { field: key }); } catch { suggestions[key] = []; }
    return suggestions[key];
  };

  // live pieces
  const previewHost = h('div');
  const toolbarHost = h('div');
  const buttonsHost = h('div', { style: { display: 'flex', gap: '8px' } });
  function refreshPreview() {
    const pg = letterPreviewPage(draftLetter(), settings, { ...printChoices, qr: printChoices.qr ?? settings.qrDefault ?? false });
    put(previewHost, previewOf(pg));
  }
  if (embed) embed.register({ draft: () => draftLetter(), settings: () => settings, saveArchive: () => saveArchive(), saveAndPrint: () => saveAndPrint(), isIssued: () => editingIssued() });
  function refreshButtons() {
    if (embed) return drawEmbedBar();
    const draftBtn = editingIssued() ? null : button(s.saveDraft, { kind: 'text', onClick: saveDraft });
    const printBtn = button(s.saveAndPrint, { icon: 'print_outlined', onClick: saveAndPrint });
    [draftBtn, printBtn].forEach((b) => { if (b) b.disabled = busy; });
    put(buttonsHost, iconButton('visibility_outlined', { title: s.preview, onClick: () => previewHost.scrollIntoView({ behavior: 'smooth' }) }), draftBtn, printBtn);
  }
  // ---- The workspace's toolbar: the letter types, a template, clear, save.
  const embedBar = h('div.ltr-editbar');
  function drawEmbedBar() {
    if (!embed) return;
    const pills = h('div.ltr-type-pills', LETTER_TYPES.map((x) => h(`button.ltr-pill${type === x ? '.on' : ''}`, { type: 'button', disabled: editingIssued() && x !== type, onclick: () => setType(x) }, icon(typeIcon(x), 17), h('span', s.letterTypeLabel(x)))));
    const tplBtn = button(s.letterTemplates, { kind: 'outlined', icon: 'auto_awesome_outlined', small: true, onClick: openTemplates });
    const clearBtn = button(tr('Clear form', 'تفريغ النموذج'), { kind: 'outlined', icon: 'cleaning_services_outlined', small: true, onClick: async () => {
      if ((v.body.trim() || v.to.trim()) && !(await confirmDialog(tr('Clear form', 'تفريغ النموذج'), tr('What you typed in this letter will be cleared.', 'سيتم مسح البيانات المكتوبة في هذا الكتاب.'), { ok: tr('Clear', 'تفريغ'), danger: true }))) return;
      embed.reset(type);
    } });
    const draftBtn = editingIssued() ? null : button(s.saveDraft, { kind: 'text', onClick: saveDraft });
    const archiveBtn = button(editingIssued() ? s.save : tr('Save to archive', 'حفظ في الأرشيف'), { kind: 'save', icon: 'save_outlined', onClick: saveArchive });
    const printBtn = button(tr('Save and print A4', 'حفظ وطباعة A4'), { icon: 'print_outlined', onClick: saveAndPrint });
    [draftBtn, archiveBtn, printBtn].forEach((b) => { if (b) b.disabled = busy; });
    put(embedBar, h('div.card.ltr-toolbar',
      h('div.ltr-toolbar-row', pills),
      h('div.ltr-toolbar-row',
        editingIssued() ? h('span.badge.tone-warning', `${s.editLetter} ${letter?.number || ''}`) : null,
        tplBtn, clearBtn, h('span', { style: { flex: 1 } }), draftBtn, archiveBtn, printBtn)));
  }

  function drawToolbar() {
    const qr = printChoices.qr ?? settings.qrDefault ?? false;
    const size = printChoices.fontSize ?? settings.fontSize ?? 16;
    const spacing = printChoices.lineSpacing ?? settings.lineSpacing ?? 'normal';
    const tick = (checked, onChange, label) => { const cb = h('input', { type: 'checkbox' }); cb.checked = checked; cb.onchange = () => { onChange(cb.checked); drawToolbar(); refreshPreview(); }; return h('label.check-row', { style: { border: 0, padding: '0 6px' } }, cb, h('span.muted', { style: { fontSize: '12.5px', fontWeight: 600 } }, label)); };
    const spacingSel = h('select.box.dense', ['narrow', 'normal', 'wide'].map((x) => h('option', { value: x }, s.letterSpacingLabel(x))));
    spacingSel.value = spacing;
    spacingSel.onchange = () => { printChoices.lineSpacing = spacingSel.value; refreshPreview(); };
    put(toolbarHost, h('div.card', { style: { padding: '6px 12px', display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
      h('span', { style: { display: 'inline-flex', gap: '6px', alignItems: 'center' } }, icon('print_outlined', 18, 'var(--brand)'), h('b', s.letterPreviewTitle)),
      tick(printChoices.preprinted, (x) => { printChoices.preprinted = x; }, s.preprintedPaper),
      tick(qr, (x) => { printChoices.qr = x; }, s.letterQrCode),
      h('span', { style: { display: 'inline-flex', alignItems: 'center' } }, h('span.muted', { style: { fontSize: '12.5px' } }, s.letterFontQuick),
        Object.assign(iconButton('remove_rounded', { onClick: () => { printChoices.fontSize = size - 1; drawToolbar(); refreshPreview(); } }), { disabled: size <= 11 }),
        h('b', String(size)),
        Object.assign(iconButton('add_rounded', { onClick: () => { printChoices.fontSize = size + 1; drawToolbar(); refreshPreview(); } }), { disabled: size >= 24 })),
      spacingSel));
  }

  function draw() {
    const req = (val) => (checkRequired && !String(val).trim() ? h('div', { style: { color: 'var(--surgery)', fontSize: '12px' } }, s.required) : null);
    const text = (key, label, opts = {}) => {
      const i = opts.multiline ? h('textarea', { rows: opts.rows || 3, placeholder: ' ', dir: opts.dir }) : h('input', { type: 'text', placeholder: ' ', readOnly: opts.readOnly, dir: opts.dir });
      i.value = (opts.obj || v)[key] ?? '';
      i.addEventListener('input', () => {
        (opts.obj || v)[key] = i.value;
        if (key === 'body' && !opts.obj) bodyEdited = true;
        if ((opts.obj === field || key === 'patientName') && !bodyEdited) { refill(); const b = el.querySelector('[data-body]'); if (b) b.value = v.body; }
        if (opts.obj === field && key === 'reportNumber') reportNumberChanged();
        refreshPreview();
      });
      if (opts.suggest) {
        const id = `ltr-sug-${opts.suggest}`;
        i.setAttribute('list', id);
        const dl = h('datalist', { id });
        suggestList(opts.suggest).then((list) => put(dl, list.map((o) => h('option', { value: o }))));
        return h(`label.field${opts.multiline ? '.multiline' : ''}`, i, h('span.field-label', label), dl);
      }
      if (key === 'body' && !opts.obj) i.dataset.body = '1';
      return h(`label.field${opts.multiline ? '.multiline' : ''}`, i, h('span.field-label', label));
    };
    const fieldWidget = (fd) => {
      const label = s.letterFieldLabel(fd.key);
      if (fd.kind === 'sex' || fd.kind === 'babySex') {
        const seg = h('div.segmented');
        const opts = [['M', s.male], ['F', s.female], ...(fd.kind === 'babySex' ? [['twins', s.twins]] : [])];
        const drawSeg = () => put(seg, ...opts.map(([val, l]) => h(`button.seg${sex[fd.key] === val ? '.on' : ''}`, { type: 'button', onclick: () => { sex[fd.key] = val; touchedSex.add(fd.key); if (!bodyEdited) { refill(); const b = el.querySelector('[data-body]'); if (b) b.value = v.body; } drawSeg(); refreshPreview(); } }, l)));
        drawSeg();
        return h('div', h('div.muted', { style: { fontSize: '13px', marginBottom: '6px' } }, label), seg);
      }
      if (fd.kind === 'choice') {
        const cur = field[fd.key] || '';
        const options = [...fd.options, ...(cur && !fd.options.includes(cur) ? [cur] : [])];
        const sel = h('select', options.map((o) => h('option', { value: o }, o)));
        sel.value = cur;
        sel.onchange = () => { field[fd.key] = sel.value; if (!bodyEdited) { refill(); const b = el.querySelector('[data-body]'); if (b) b.value = v.body; } refreshPreview(); };
        return h('label.field.field-select', sel, h('span.field-label', label), h('span.field-caret', icon('expand_more', 20)));
      }
      if (fd.kind === 'date' || fd.kind === 'time') {
        const i = h('input', { type: fd.kind, placeholder: ' ', value: field[fd.key] || '' });
        i.addEventListener('input', () => { field[fd.key] = i.value; if (!bodyEdited) { refill(); const b = el.querySelector('[data-body]'); if (b) b.value = v.body; } refreshPreview(); });
        return h('label.field', i, h('span.field-label', label));
      }
      return text(fd.key, label, { obj: field, suggest: fd.suggest, multiline: fd.kind === 'longText' });
    };
    const fields = LETTER_FORMS[type];
    const reply = r ? { number: r.number, subject: r.subject } : e?.replyTo;
    const dateInput = h('input', { type: 'date', placeholder: ' ', value: v.date });
    dateInput.onchange = () => { v.date = dateInput.value; refreshPreview(); };
    const langSeg = h('div.segmented');
    const drawLang = () => put(langSeg, ...[['ar', s.arabicLanguage], ['en', s.englishLanguage]].map(([val, l]) => h(`button.seg${language === val ? '.on' : ''}`, { type: 'button', onclick: () => { language = val; drawLang(); refreshPreview(); } }, l)));
    drawLang();
    const bodyField = text('body', `${isTable(type) ? s.letterFieldLabel('diagnosis') : s.letterBody} *`, { multiline: true, rows: 10, dir: language === 'ar' ? 'rtl' : 'ltr' });
    const form = h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } },
      editingIssued() ? h('div.muted', s.editLetterHint) : null,
      reply ? h('b', { style: { color: 'var(--brand)' } }, `${s.inReplyTo}: ${reply.number || ''} — ${reply.subject || ''}`) : null,
      embed ? null : sectionCard({ title: s.letterChooseType, icon: 'layers_outlined', children: h('div.chips', LETTER_TYPES.map((t) => chip(s.letterTypeLabel(t), type === t, () => setType(t), typeIcon(t)))) }),
      sectionCard({
        title: embed ? `${tr('Details', 'بيانات')}: ${s.letterTypeLabel(type)}` : s.letterSectionHeader, icon: embed ? typeIcon(type) : 'tag_rounded', trailing: h('span.faint', { style: { fontSize: '11.5px' } }, s.letterAutoNumber),
        children: [
          h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '12px' } },
            h('div', { style: { width: '140px' } }, text('number', s.letterNumberField, { readOnly: editingIssued(), dir: 'ltr' })),
            h('label.field', { style: { width: '170px' } }, dateInput, h('span.field-label', s.letterDateField)),
            h('div', { style: { width: '200px' } }, text('att', s.letterAttachments))),
          !editingIssued() ? h('div.faint', { style: { fontSize: '12px', marginTop: '4px' } }, s.letterNumberHint) : null,
          h('div', { style: { height: '12px' } }), text('to', `${s.correspondentTo} *`, { suggest: 'correspondent' }), req(v.to),
          h('div', { style: { height: '12px' } }), text('subject', `${s.letterSubject} *`), req(v.subject),
          h('div', { style: { height: '12px' } }),
          patientChip(patient, { onPick: async () => { const p = await pickPatientForLetter(); if (p) { patient = p; fillFromPatient(p); if (!bodyEdited) refill(); draw(); } }, onClear: patient ? () => { patient = null; draw(); } : null }),
        ],
      }),
      type === 'free' && tpl ? (() => {
        const labels = templateFields(tpl.body);
        const input = (k) => {
          const kind = tplKind(k);
          const i = h('input', { type: kind, placeholder: ' ' });
          i.value = tplVals[k] || '';
          i.addEventListener('input', () => { tplVals[k] = i.value; if (!bodyEdited) { refill(); const b = el.querySelector('[data-body]'); if (b) b.value = v.body; } refreshPreview(); });
          return h('label.field', i, h('span.field-label', k));
        };
        const sexSeg = templateUsesSex(tpl.body) ? (() => {
          const seg = h('div.segmented');
          const drawSeg = () => put(seg, ...[['M', s.male], ['F', s.female]].map(([val, l]) => h(`button.seg${sex.patientSex === val ? '.on' : ''}`, { type: 'button', onclick: () => { sex.patientSex = val; drawSeg(); if (!bodyEdited) { refill(); const b = el.querySelector('[data-body]'); if (b) b.value = v.body; } refreshPreview(); } }, l)));
          drawSeg();
          return h('div', h('div.muted', { style: { fontSize: '13px', marginBottom: '6px' } }, s.letterFieldLabel('patientSex')), seg);
        })() : null;
        return sectionCard({
          title: `${tr('Template', 'النموذج')}: ${tpl.name}`, icon: 'auto_awesome_outlined',
          trailing: button(tr('Stop using it', 'إلغاء النموذج'), { kind: 'text', small: true, onClick: () => { tpl = null; draw(); } }),
          children: [h('div.acc-grid', { style: { '--w': '240px' } }, sexSeg, labels.map(input)),
            h('div.faint', { style: { fontSize: '12px', marginTop: '6px' } }, tr('The letter text fills in from these fields; you can still edit it below.', 'يتم إنشاء نص الكتاب تلقائياً من هذه الحقول، ويمكنك تعديله يدوياً أدناه.'))],
        });
      })() : null,
      type !== 'free' ? sectionCard({
        title: s.letterSectionDetails(s.letterTypeLabel(type)), icon: 'person_outline_rounded', trailing: h('span', { style: { color: 'var(--brand)', fontSize: '11.5px', fontWeight: 700 } }, s.letterSmartText),
        children: [text('patientName', type === 'birth' ? s.letterMotherName : s.letterPatientName), h('div', { style: { height: '12px' } }), h('div.acc-grid', { style: { '--w': '240px' } }, fields.map(fieldWidget))],
      }) : null,
      sectionCard({
        title: s.letterSectionBody, icon: 'notes_rounded',
        children: [
          h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '4px' } },
            (type !== 'free' || tpl) && !isTable(type) ? button(s.refillText, { kind: 'text', icon: 'autorenew_rounded', small: true, onClick: async () => {
              if (bodyEdited && v.body.trim() && !(await confirmDialog('', s.refillConfirm, { ok: s.replace }))) return;
              bodyEdited = false; refill(); draw();
            } }) : null,
            button(s.letterSaveAsTemplate, { kind: 'text', icon: 'bookmark_add_outlined', small: true, onClick: saveAsTemplate }),
            button(s.letterTemplates, { kind: 'text', icon: 'auto_awesome_outlined', small: true, onClick: openTemplates })),
          type === 'free' ? h('div.chips', { style: { margin: '8px 0' } }, s.letterPhrases.map(([label, phrase]) => h('button.chip', { type: 'button', onclick: () => {
            const b = el.querySelector('[data-body]');
            const st = b.selectionStart ?? b.value.length; const en = b.selectionEnd ?? st;
            b.value = b.value.slice(0, st) + phrase + b.value.slice(en);
            v.body = b.value; bodyEdited = true; b.focus(); b.selectionStart = b.selectionEnd = st + phrase.length; refreshPreview();
          } }, label))) : null,
          bodyField, isTable(type) ? h('div.muted', { style: { fontSize: '12px' } }, s.sickLeaveBodyHint) : null, req(v.body),
          h('div', { style: { height: '8px' } }), text('cc', s.letterCcField, { multiline: true, rows: 2 }),
        ],
      }),
      h('details', h('summary', { style: { cursor: 'pointer', fontWeight: 700, padding: '6px 0' } }, s.moreOptions),
        h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px', paddingTop: '8px' } },
          h('div.muted', { style: { fontSize: '13px' } }, s.documentLanguage), langSeg,
          text('signTitle', s.documentField('signatoryTitle')), text('signName', s.documentField('signatoryName')), text('notes', s.letterNotes, { multiline: true, rows: 2 }))),
      h('div.faint', { style: { fontSize: '11.5px' } }, s.letterShortcuts));
    const wide = window.innerWidth >= 1100;
    if (embed) {
      // The file's layout: the form, and beside it the live A4 preview card.
      const previewCard = h('div.card.ltr-live',
        h('div.ltr-live-head', icon('visibility_outlined', 18, 'var(--brand)'), h('b', tr('Live preview while you type', 'المعاينة المباشرة أثناء الكتابة')), h('span', { style: { flex: 1 } }),
          button(tr('Full A4 preview', 'تكبير ومعاينة A4 كاملة'), { small: true, icon: 'open_in_full_rounded', onClick: () => embed.openPreview() })),
        toolbarHost, h('div.ltr-live-paper', previewHost));
      put(el, embedBar, h(`div.ltr-editor${wide ? '.wide' : ''}`, h('div.ltr-editor-form', form), h('div.ltr-editor-preview', previewCard)));
      drawToolbar();
      refreshButtons();
      refreshPreview();
      return;
    }
    put(el, head(ctx, editingIssued() ? s.editLetter : r ? s.replyToLetter : s.newOutgoing, buttonsHost),
      wide ? h('div', { style: { display: 'flex', alignItems: 'flex-start', minHeight: 0 } },
        h('div', { style: { width: `${Math.min(820, Math.max(600, window.innerWidth * 0.44))}px`, padding: '16px', flex: 'none' } }, form),
        h('div', { style: { flex: 1, minWidth: 0, background: 'var(--surface-alt)', padding: '16px', alignSelf: 'stretch' } }, toolbarHost, h('div', { style: { height: '12px' } }), h('div', { style: { maxWidth: '820px', margin: '0 auto' } }, previewHost)))
        : h('div', { style: { maxWidth: '760px', margin: '0 auto', padding: '16px' } }, form, h('div', { style: { height: '16px' } }), toolbarHost, previewHost));
    drawToolbar();
    refreshButtons();
    refreshPreview();
  }
  const onKey = (ev) => {
    if (!ev.ctrlKey || !el.isConnected) return;
    const k = ev.key.toLowerCase();
    if (k === 's') { ev.preventDefault(); if (!busy) (editingIssued() ? saveAndPrint() : saveDraft()); }
    if (k === 'p') { ev.preventDefault(); if (!busy) saveAndPrint(); }
  };
  document.addEventListener('keydown', onKey, true);
  if (!e || e.status === 'draft') api.get('/api/letters/next-number').then((x) => { if (!v.number.trim()) { v.number = String(x.next); draw(); } }).catch(() => {});
  loadLetterSettings().then((st) => { settings = st; draw(); });
  draw();
  return () => document.removeEventListener('keydown', onKey, true);
}

// ------------------------------------------------------------ one letter
function viewPage(el, ctx) {
  let l = null;
  let error = null;
  let busy = false;
  async function load() {
    try { l = await api.get(`/api/letters/${ctx.params.id}`); error = null; } catch (e) { error = e.message; }
    draw();
  }
  const run = async (fn) => { busy = true; draw(); try { await fn(); } catch (e) { toast(s.actionFailed(e.message), 'error'); } busy = false; draw(); };
  const go = (name, params) => ctx.openScreen(name, { ...params, onClose: load });
  async function doPrint(share) {
    await run(async () => {
      const st = await loadLetterSettings();
      printLetter(l, st, printChoices);
      await api.post(`/api/letters/${l.id}/printed`, {});
      await load();
    });
  }
  async function openAttachment(a) {
    await run(async () => {
      const res = await api.request('GET', `/api/letters/${l.id}/attachments/${a.id}`, { raw: true });
      const url = URL.createObjectURL(await res.blob());
      if (a.mime === 'application/pdf') window.open(url, '_blank');
      else await dialog({ wide: true, content: () => h('img', { src: url, alt: '', style: { width: '100%' } }), actions: (close) => [button(s.close || 'Close', { kind: 'text', onClick: () => close() })] });
      await load();
    });
  }
  function draw() {
    if (!l) return put(el, head(ctx, s.letters), error ? h('div.empty', s.couldNotLoad(error)) : spinner());
    const tone = letterTone(l);
    const incoming = l.direction === 'incoming';
    const canAttach = l.status !== 'cancelled' && (incoming || canEditLetter(l));
    const plainBox = h('input', { type: 'checkbox' });
    plainBox.checked = printChoices.preprinted;
    plainBox.onchange = () => { printChoices.preprinted = plainBox.checked; };
    const b = (label, ic, fn, kind = 'outlined') => { const x = button(label, { kind, icon: ic, onClick: fn }); x.disabled = busy; return x; };
    const row = (label, value) => (!String(value ?? '').trim() ? null : h('div', { style: { marginBottom: '8px' } }, h('div.muted', { style: { fontSize: '12.5px' } }, label), h('div', { style: { whiteSpace: 'pre-wrap' } }, value)));
    const versionLabel = (c) => ({ body: s.letterBody, subject: s.letterSubject, correspondent: s.correspondentTo, patient_name: s.letterPatientName, letter_type: s.allTypes, notes: s.letterNotes })[c] || c;
    put(el, head(ctx, l.number || s.documentStatus('draft')), h('div', { style: { maxWidth: '900px', margin: '0 auto', padding: '20px', display: 'flex', flexDirection: 'column', gap: '12px', width: '100%' } },
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
        icon(incoming ? 'move_to_inbox_outlined' : 'outbox_outlined', 24, `var(--${tone})`),
        h('b', { style: { fontSize: '18px' } }, incoming ? s.incomingLetters : s.outgoingLetters),
        statusBadge(incoming && l.status === 'issued' ? (l.replied ? s.replied : s.notReplied) : s.documentStatus(l.status), tone),
        !incoming ? statusBadge(s.letterTypeLabel(l.letterType), 'brand', { dense: true }) : null,
        l.imported ? statusBadge(s.importedFromAccess, 'neutral', { dense: true }) : null),
      l.status === 'cancelled' ? h('div', { style: { color: 'var(--surgery)', fontWeight: 700 } }, `${s.documentStatus('cancelled')} ${fmtDateTime(l.cancelledAt)} ${s.byUser(l.cancelledBy || '')}: ${l.cancelReason || ''}`) : null,
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
        !incoming ? [b(s.printShare, 'print_outlined', () => doPrint(false), 'tonal')] : null,
        incoming && l.status === 'issued' ? b(s.replyToLetter, 'reply_rounded', () => go('letter-out', { replyTo: l }), 'tonal') : null,
        !incoming && canUseLetters() ? b(s.copyLetter, 'copy_all_outlined', () => go('letter-out', { copyOf: l })) : null,
        !incoming ? h('label.check-row', { style: { border: 0 } }, plainBox, h('span.muted', { style: { fontSize: '12.5px' } }, s.preprintedShort)) : null,
        canEditLetter(l) ? b(l.status === 'issued' ? s.editLetter : s.edit, 'edit_outlined', () => go('letter-out', { existing: l })) : null,
        l.status === 'draft' && canEditLetter(l) ? [
          b(s.issueDocument, 'verified_outlined', async () => {
            if (!(await confirmDialog(s.issueLetterQ, s.issueLetterHint, { ok: s.issueDocument }))) return;
            run(async () => { const issued = await api.post(`/api/letters/${l.id}/issue`, {}); toast(s.documentIssued(issued.number || ''), 'success'); await load(); });
          }, 'primary'),
          b(s.delete, null, async () => { if (!(await confirmDialog(s.deleteDraftQ, l.subject, { ok: s.delete }))) return; run(async () => { await api.del(`/api/letters/${l.id}`); ctx.close(true); }); }, 'text'),
        ] : null,
        canCancelLetter(l) ? h('button.btn.btn-text', { type: 'button', disabled: busy, style: { color: 'var(--surgery)' }, onclick: async () => {
          const reason = h('input', { type: 'text', placeholder: ' ', maxLength: 500 });
          const why = await dialog({ title: s.cancelLetterQ, content: () => h('label.field', { style: { width: '420px', maxWidth: '100%' } }, reason, h('span.field-label', s.cancelReasonLabel)), actions: (close) => [button(s.no, { kind: 'text', onClick: () => close(null) }), button(s.cancelLetter, { onClick: () => { if (reason.value.trim()) close(reason.value.trim()); } })] });
          if (why) run(async () => { await api.post(`/api/letters/${l.id}/cancel`, { reason: why }); await load(); if (l.status === 'cancelled') toast(s.documentStatus('cancelled')); });
        } }, icon('block_rounded', 18), h('span', s.cancelLetter)) : null),
      busy ? spinner() : null,
      sectionCard({
        title: l.subject, icon: 'mail_outline_rounded',
        children: [
          row(incoming ? s.correspondentFrom : s.correspondentTo, l.correspondent), row(s.theirReference, l.theirReference), row(s.letterDate, l.letterDate),
          incoming ? row(s.receivedOn, fmtDateTime(l.receivedAt)) : null,
          l.replyTo ? row(s.inReplyTo, `${l.replyTo.number || ''} — ${l.replyTo.subject || ''}`) : null,
          (l.replies || []).map((x) => row(s.answeredBy, `${x.number || ''} — ${x.subject || ''}`)),
          !l.pid ? row(s.letterPatientName, l.patientName) : null,
          (LETTER_FORMS[l.letterType] || []).map((fd) => row(s.letterFieldLabel(fd.key), fd.kind === 'sex' ? (l.fields?.[fd.key] ? s.sexLabel(l.fields[fd.key]) : null) : fd.kind === 'date' ? (l.fields?.[fd.key] ? letterDate(l.fields[fd.key]) : null) : l.fields?.[fd.key])),
          // A letter written from a template with fields: its name and values.
          l.fields?.tplName ? row(tr('Template', 'النموذج'), l.fields.tplName) : null,
          Object.entries(l.fields || {}).filter(([k]) => k.startsWith('tpl:')).map(([k, x]) => row(k.slice(4), /^\d{4}-\d{2}-\d{2}$/.test(String(x)) ? letterDate(x) : x)),
          row(s.letterBody, l.body), !incoming ? row(s.writer, l.writerName) : null,
          row(s.documentField('signatoryName'), [l.signatoryName, l.signatoryTitle].filter(Boolean).join(' — ')), row(s.letterNotes, l.notes),
          l.issuedAt ? row(s.documentStatus('issued'), `${fmtDateTime(l.issuedAt)} ${s.byUser(l.issuedBy || '')}`) : null,
        ],
      }),
      l.pid ? patientChip({ pid: l.pid, pName: l.patientName }) : null,
      sectionCard({
        title: s.scans, icon: 'attach_file_rounded',
        trailing: canAttach ? button(s.addScan, { kind: 'text', icon: 'add_rounded', small: true, onClick: async () => { const files = await pickScans(); if (files.length) run(async () => { for (const f of files) l = await uploadScan(l.id, f); }); } }) : null,
        children: (l.attachments || []).map((a) => h('div', { style: { display: 'flex', alignItems: 'center', gap: '10px', padding: '4px 0' } },
          icon(a.mime === 'application/pdf' ? 'picture_as_pdf_outlined' : 'image_outlined', 22),
          h('div', { style: { flex: 1 } }, h('div', a.fileName), h('div.muted', { style: { fontSize: '12.5px' } }, `${Math.ceil(a.size / 1024)} KB  ·  ${fmtDateTime(a.uploadedAt)}`)),
          button(s.openFile, { kind: 'text', small: true, onClick: () => openAttachment(a) }))),
      }),
      (l.versions || []).length ? sectionCard({
        title: s.earlierVersions, icon: 'restore_outlined',
        children: l.versions.map((ver) => h('div', { style: { marginBottom: '12px' } }, h('div.muted', { style: { fontSize: '12.5px', fontWeight: 600 } }, s.editedByOn(ver.editedBy, fmtDateTime(ver.editedAt))),
          Object.entries(ver.oldValues || {}).filter(([k]) => k !== 'fields').map(([k, val]) => h('div', { style: { fontSize: '13px', whiteSpace: 'pre-wrap' } }, `${versionLabel(k)}: ${val ?? ''}`)))),
      }) : null,
      sectionCard({ title: s.history, icon: 'history_rounded', children: (l.history || []).map((x) => h('div.muted', { style: { fontSize: '12.5px', marginBottom: '6px' } }, `${fmtDateTime(x.timestamp)}  ·  ${s.letterAction(x.action)}  ·  ${x.username}${x.note ? `  ·  ${x.note}` : ''}`)) })));
  }
  draw();
  load();
}
