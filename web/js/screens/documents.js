// Patient documents (documents_screens.dart): the register, the form
// (discharge summary, medical report, sick leave, referral), one document,
// and the A4 print (pdf_service.dart buildPatientDocument).
import { api } from '../api.js';
import { s, stringsFor, fmtDate, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, emptyState, spinner, confirmDialog } from '../ui.js';
import { state, hospitalName, logoUrl } from '../state.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import * as H from '../print/house.js';
import { printFlow, page, previewOf, PAPER } from '../print/engine.js';

export const DOC_TYPES = ['discharge_summary', 'medical_report', 'sick_leave', 'referral'];
const F = (key, kind, required = false) => ({ key, kind, required });
export const DOC_FIELDS = {
  discharge_summary: [F('admissionDate', 'date'), F('dischargeDate', 'date'), F('admissionDiagnosis', 'text'), F('finalDiagnosis', 'text', true), F('procedures', 'text'), F('hospitalCourse', 'text'), F('conditionAtDischarge', 'text'), F('dischargeMedications', 'text'), F('followUpInstructions', 'text'), F('followUpDate', 'date')],
  medical_report: [F('addressedTo', 'line'), F('diagnosis', 'text', true), F('reportText', 'text', true), F('recommendations', 'text')],
  sick_leave: [F('addressedTo', 'line'), F('fromDate', 'date', true), F('toDate', 'date', true), F('diagnosis', 'text'), F('showDiagnosis', 'toggle')],
  referral: [F('referredTo', 'line', true), F('urgency', 'urgency'), F('reason', 'text', true), F('clinicalSummary', 'text'), F('currentMedications', 'text')],
};
const SIGN_FIELDS = [F('signatoryName', 'line'), F('signatoryTitle', 'line')];
export const docIcon = (t) => ({ discharge_summary: 'logout_rounded', medical_report: 'description_outlined', sick_leave: 'event_busy_outlined' })[t] || 'forward_to_inbox_outlined';
export const docTone = (st) => ({ issued: 'success', cancelled: 'surgery' })[st] || 'warning';
const role = () => state.user.role;
export const canWriteDocuments = () => role() === 'Admin' || role() === 'Doctor';
const canEditDraft = (d) => d.status === 'draft' && (role() === 'Admin' || (role() === 'Doctor' && d.createdBy === state.user.username));
const canCancel = (d) => d.status === 'issued' && (role() === 'Admin' || (role() === 'Doctor' && d.issuedBy === state.user.username));
const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
export function sickLeaveDays(from, to) {
  const f = new Date(`${from}T00:00`); const t = new Date(`${to}T00:00`);
  if (isNaN(f) || isNaN(t)) return null;
  const d = Math.round((t - f) / 864e5) + 1;
  return d < 1 ? null : d;
}
const docOf = (j) => ({ ...j, patientName: j.patient?.name ?? j.patientName, patientAge: j.patient?.age ?? j.patientAge, patientSex: j.patient?.sex ?? j.patientSex, content: j.content || {} });
const text = (d, k) => String(d.content?.[k] ?? '');

export function prefillDocument(type, p, now = new Date()) {
  const condition = String(p.conditionDescription || '').trim();
  const dateOf = (t) => (t ? fmtDate(t) : '');
  const procedures = () => {
    const surgery = String(p.surgType || '').trim();
    if (!surgery) return '';
    return [surgery, String(p.doctorName || '').trim(), dateOf(p.timeInSurgery)].filter(Boolean).join(' — ');
  };
  const content = { signatoryName: String(p.doctorName || '').trim() };
  if (type === 'discharge_summary') Object.assign(content, { admissionDate: dateOf(p.timeIn), dischargeDate: p.discharged ? dateOf(p.timeOut) : ymd(now), admissionDiagnosis: condition, procedures: procedures() });
  if (type === 'medical_report') Object.assign(content, { diagnosis: condition });
  if (type === 'sick_leave') Object.assign(content, { fromDate: ymd(now), toDate: ymd(now), diagnosis: condition, showDiagnosis: false });
  if (type === 'referral') Object.assign(content, { urgency: 'routine', clinicalSummary: condition });
  return content;
}
const missingRequired = (type, content) => DOC_FIELDS[type].filter((f) => f.required && !String(content[f.key] ?? '').trim()).map((f) => f.key);

// ------------------------------------------------------------ the print
function docContent(d) {
  const ar = d.language === 'ar';
  const tr = stringsFor(ar);
  const hs = H.hs(PAPER.a4);
  const accent = H.CLINICAL;
  const date = (v) => v || '-';
  const issued = d.issuedAt ? fmtDate(d.issuedAt) : null;
  const para = (t) => String(t).split('\n').map((p) => h('div', { dir: 'auto', style: { fontSize: `${hs.base + 0.8}pt`, lineHeight: 1.5, paddingBottom: '2pt', unicodeBidi: 'plaintext' } }, p || ' '));
  const section = (k) => { const v = text(d, k).trim(); return v ? [H.title(tr.documentField(k), hs, accent), para(v)] : null; };
  const addressed = text(d, 'addressedTo').trim();
  const facts = [[tr.name, d.patientName || '-'], [tr.patientId, d.pid], [tr.age, d.patientAge], [tr.sex, d.patientSex ? tr.sexLabel(d.patientSex) : null]];
  let content = [];
  if (d.type === 'discharge_summary') {
    facts.push([tr.documentField('admissionDate'), date(text(d, 'admissionDate'))], [tr.documentField('dischargeDate'), date(text(d, 'dischargeDate'))]);
    if (text(d, 'followUpDate')) facts.push([tr.documentField('followUpDate'), text(d, 'followUpDate')]);
    content = ['admissionDiagnosis', 'finalDiagnosis', 'procedures', 'hospitalCourse', 'conditionAtDischarge', 'dischargeMedications', 'followUpInstructions'].map(section);
  } else if (d.type === 'medical_report') content = ['diagnosis', 'reportText', 'recommendations'].map(section);
  else if (d.type === 'sick_leave') {
    const days = d.content.days ?? sickLeaveDays(text(d, 'fromDate'), text(d, 'toDate')) ?? 0;
    content = [h('div', { style: { height: '4pt' } }), para(tr.sickLeaveStatement(tr.sickLeaveDays(days), date(text(d, 'fromDate')), date(text(d, 'toDate')))), d.content.showDiagnosis === true ? section('diagnosis') : null];
  } else if (d.type === 'referral') {
    facts.push([tr.documentField('referredTo'), text(d, 'referredTo')], [tr.documentField('urgency'), tr.urgencyLabel(text(d, 'urgency'))]);
    content = ['reason', 'clinicalSummary', 'currentMedications'].map(section);
  }
  const signer = text(d, 'signatoryName') || d.issuedBy || d.createdBy;
  const signerTitle = text(d, 'signatoryTitle');
  const watermark = d.status === 'cancelled' ? tr.cancelledWatermark : d.status === 'draft' ? tr.draftWatermark : null;
  const hospital = (ar ? state.branding.nameAr : state.branding.nameEn) || hospitalName();
  return {
    ar, hs,
    children: [
      H.header({ hospital, logo: logoUrl(), badge: tr.documentType(d.type), sub: tr.printSubRecords, refs: [d.number || tr.draftWatermark, issued || ymd(new Date())], accent, s: hs }),
      d.type === 'medical_report' || d.type === 'sick_leave' ? h('div', { dir: 'auto', style: { paddingBottom: `${hs.base * 0.6}pt`, fontSize: `${hs.base + 0.8}pt`, fontWeight: 700 } }, `${tr.documentField('addressedTo')}: ${addressed || tr.toWhomItMayConcern}`) : null,
      H.card(facts, hs), content,
      d.status === 'cancelled' && d.cancelReason ? H.note(tr.cancelledWatermark, d.cancelReason, hs, { accent: H.WARN, rtl: ar }) : null,
      H.signs([[signerTitle || tr.sigTreatingDoctor, signer]], hs, { stamp: true, stampLabel: tr.stamp }),
      H.footLines([H.footer.line], hs),
    ],
    watermark: watermark ? H.watermark(watermark, d.status === 'cancelled' ? 'red' : 'grey', hs, true) : H.watermark(hospital, accent, hs),
    title: `${tr.documentType(d.type)} ${d.number || ''}`.trim(),
  };
}
export function printDocument(d) {
  const c = docContent(d);
  printFlow(c.children, { size: PAPER.a4, margin: '10.5mm 12.7mm 8.5mm', title: c.title, rtl: c.ar, watermark: c.watermark });
}
function previewDocument(d) {
  const c = docContent(d);
  const pg = page({ size: PAPER.a4, margin: 11, rtl: c.ar, children: h('div', { style: { position: 'relative', height: '100%', overflow: 'hidden' } }, c.watermark, h('div', { style: { position: 'relative' } }, c.children)) });
  return dialog({ wide: true, title: s.preview, content: () => h('div', { style: { width: '760px', maxWidth: '100%' } }, previewOf(pg)), actions: (close) => [button(s.close || 'Close', { kind: 'text', onClick: () => close() })] });
}

export function documentTile(d, { showPatient = false, onClick } = {}) {
  const tone = docTone(d.status);
  return h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px' }, onclick: onClick },
    h('span.room-avatar', { style: { background: `var(--${tone}-tint)`, color: `var(--${tone})`, borderRadius: '50%' } }, icon(docIcon(d.type), 20)),
    h('div', { style: { flex: 1, minWidth: 0 } }, h('b', [d.number || s.documentStatus('draft'), s.documentType(d.type)].join('  ·  ')),
      h('div.muted', { style: { fontSize: '12.5px' } }, [showPatient ? d.patientName || d.pid : null, fmtDate(d.issuedAt || d.createdAt), s.byUser(d.issuedBy || d.createdBy)].filter(Boolean).join('  ·  '))),
    statusBadge(s.documentStatus(d.status), tone, { dense: true }));
}

export function pickDocumentType() {
  return dialog({
    title: s.chooseDocumentType,
    content: (close) => h('div', { style: { display: 'flex', flexDirection: 'column', minWidth: '300px' } }, DOC_TYPES.map((t) => h('button.menu-item', { type: 'button', onclick: () => close(t) }, icon(docIcon(t), 20), h('span', s.documentType(t))))),
  });
}

export function render(el, ctx) {
  if (ctx.name === 'document') return viewPage(el, ctx);
  if (ctx.name === 'document-form') return formPage(el, ctx);
  return registerPage(el, ctx);
}

// ------------------------------------------------------------ the form
function formPage(el, ctx) {
  const p = ctx.params.patient;
  const type = ctx.params.type;
  let doc = ctx.params.existing ? docOf(ctx.params.existing) : null;
  let language = doc?.language || (s.isArabic ? 'ar' : 'en');
  const values = doc ? { ...doc.content } : prefillDocument(type, p);
  const fields = [...DOC_FIELDS[type], ...SIGN_FIELDS];
  let busy = false;
  let checkRequired = false;
  const content = () => {
    const out = {};
    for (const f of fields) {
      if (f.kind === 'toggle') out[f.key] = values[f.key] === true;
      else if (f.kind === 'urgency') out[f.key] = values[f.key] || 'routine';
      else { const v = String(values[f.key] ?? '').trim(); if (v) out[f.key] = v; }
    }
    return out;
  };
  const draft = () => ({ id: doc?.id || 0, pid: p.pid, type, language, status: 'draft', content: { ...content(), ...(type === 'sick_leave' ? { days: sickLeaveDays(values.fromDate || '', values.toDate || '') } : {}) }, patientName: p.pName, patientAge: p.pAge, patientSex: p.pSex, createdBy: doc?.createdBy || state.user.username });
  async function save() {
    const saved = doc ? await api.put(`/api/documents/${doc.id}`, { language, content: content() }) : await api.post('/api/documents', { pid: p.pid, type, language, content: content() });
    doc = docOf(saved);
    return doc;
  }
  async function run(fn) { busy = true; draw(); try { await fn(); } catch (e) { toast(s.actionFailed(e.message), 'error'); } busy = false; draw(); }
  const saveDraft = () => run(async () => { checkRequired = false; await save(); toast(s.draftSaved, 'success'); });
  async function issue() {
    checkRequired = true;
    if (missingRequired(type, content()).length) { draw(); toast(s.fillRequired, 'warning'); return; }
    if (!(await confirmDialog(s.issueDocumentQ, s.issueWarning, { ok: s.issueDocument }))) return;
    await run(async () => {
      const saved = await save();
      const issued = docOf(await api.post(`/api/documents/${saved.id}/issue`, {}));
      toast(s.documentIssued(issued.number || ''), 'success');
      const onClose = ctx.params.onClose;
      ctx.params.onClose = null;
      ctx.close();
      ctx.openScreen('document', { id: issued.id, onClose });
    });
  }
  function field(f) {
    const label = `${s.documentField(f.key)}${f.required ? ' *' : ''}`;
    const missing = checkRequired && f.required && !String(values[f.key] ?? '').trim();
    if (f.kind === 'toggle') {
      const cb = h('input', { type: 'checkbox' });
      cb.checked = values[f.key] === true;
      cb.onchange = () => { values[f.key] = cb.checked; };
      return h('label.switch-row', h('div', h('div', label), h('div.muted', { style: { fontSize: '12.5px' } }, s.showDiagnosisHint)), h('span.switch', cb, h('span.switch-track')));
    }
    if (f.kind === 'urgency') {
      const seg = h('div.segmented');
      const drawSeg = () => put(seg, ...['routine', 'urgent'].map((u) => h(`button.seg${(values[f.key] || 'routine') === u ? '.on' : ''}`, { type: 'button', onclick: () => { values[f.key] = u; drawSeg(); } }, s.urgencyLabel(u))));
      drawSeg();
      return h('div', h('div.muted', { style: { fontSize: '13px', marginBottom: '6px' } }, label), seg);
    }
    const i = f.kind === 'text' ? h('textarea', { rows: 3, placeholder: ' ', maxLength: 8000 }) : h('input', { type: f.kind === 'date' ? 'date' : 'text', placeholder: f.key === 'addressedTo' ? stringsFor(language === 'ar').toWhomItMayConcern : ' ' });
    i.value = values[f.key] ?? '';
    i.addEventListener('input', () => { values[f.key] = i.value; if (f.key === 'fromDate' || f.key === 'toDate') drawDays(); });
    return h('div', h(`label.field${f.kind === 'text' ? '.multiline' : ''}${missing ? '.error' : ''}`, i, h('span.field-label', label)), missing ? h('div', { style: { color: 'var(--surgery)', fontSize: '12px' } }, s.required) : null,
      f.key === 'toDate' ? daysHost : null);
  }
  const daysHost = h('div', { style: { color: 'var(--brand)', fontWeight: 700, marginTop: '4px' } });
  const drawDays = () => { const n = type === 'sick_leave' ? sickLeaveDays(values.fromDate || '', values.toDate || '') : null; daysHost.textContent = n != null ? s.sickLeaveDays(n) : ''; };
  function draw() {
    const langSeg = h('div.segmented');
    const drawLang = () => put(langSeg, ...[['ar', s.arabicLanguage], ['en', s.englishLanguage]].map(([v, l]) => h(`button.seg${language === v ? '.on' : ''}`, { type: 'button', onclick: () => { language = v; draw(); } }, l)));
    drawLang();
    const b = (label, ic, fn, kind) => Object.assign(button(label, { kind, icon: ic, onClick: fn }), { disabled: busy });
    put(el, h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.documentType(type)),
      h('div.head-actions', iconButton('visibility_outlined', { title: s.preview, onClick: () => previewDocument(draft()) }), b(s.saveDraft, null, saveDraft, 'text'), b(s.issueDocument, 'verified_outlined', issue))),
    h('div', { style: { maxWidth: '760px', margin: '0 auto', padding: '20px', width: '100%', display: 'flex', flexDirection: 'column', gap: '14px' } },
      h('b', p.pName ? `${p.pName}  ·  ${p.pid}` : p.pid),
      h('div', h('div.muted', { style: { fontSize: '13px', marginBottom: '6px' } }, s.documentLanguage), langSeg),
      fields.map(field), busy ? spinner() : null));
    drawDays();
  }
  draw();
}

// ------------------------------------------------------------ one document
function viewPage(el, ctx) {
  let d = null;
  let error = null;
  let busy = false;
  async function load() {
    try { d = docOf(await api.get(`/api/documents/${ctx.params.id}`)); error = null; } catch (e) { error = e.message; }
    draw();
  }
  async function run(fn) { busy = true; draw(); try { await fn(); } catch (e) { toast(s.actionFailed(e.message), 'error'); } busy = false; draw(); }
  function draw() {
    if (!d) return put(el, h('div.sheet-head', iconButton('arrow_back_rounded', { onClick: () => ctx.close() }), h('h1', s.patientDocuments)), error ? h('div.empty', s.couldNotLoad(error)) : spinner());
    const tone = docTone(d.status);
    const canEdit = canEditDraft(d);
    const fields = [...DOC_FIELDS[d.type], ...SIGN_FIELDS];
    const docTr = stringsFor(d.language === 'ar');
    const b = (label, ic, fn, kind = 'outlined') => Object.assign(button(label, { kind, icon: ic, onClick: fn }), { disabled: busy });
    put(el, h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', d.number || s.documentType(d.type))),
      h('div', { style: { maxWidth: '900px', margin: '0 auto', padding: '20px', width: '100%', display: 'flex', flexDirection: 'column', gap: '12px' } },
        h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } }, h('b', { style: { fontSize: '18px' } }, s.documentType(d.type)), statusBadge(s.documentStatus(d.status), tone), statusBadge(d.language === 'ar' ? s.arabicLanguage : s.englishLanguage, 'neutral', { dense: true })),
        h('div.muted', { style: { whiteSpace: 'pre-line' } }, [`${d.patientName || '-'}  ·  ${d.pid}`, d.issuedAt ? `${s.documentStatus('issued')} ${fmtDateTime(d.issuedAt)} ${s.byUser(d.issuedBy || '')}` : null].filter(Boolean).join('\n')),
        d.status === 'cancelled' ? h('div', { style: { color: 'var(--surgery)', fontWeight: 700 } }, `${s.documentStatus('cancelled')} ${fmtDateTime(d.cancelledAt)} ${s.byUser(d.cancelledBy || '')}: ${d.cancelReason || ''}`) : null,
        h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
          b(s.printShare, 'print_outlined', () => run(async () => { printDocument(d); await api.post(`/api/documents/${d.id}/printed`, {}); await load(); }), 'tonal'),
          canEdit ? [
            b(s.edit, 'edit_outlined', async () => { const p = await api.get(`/api/patients/${encodeURIComponent(d.pid)}`); ctx.openScreen('document-form', { patient: p, type: d.type, existing: d, onClose: load }); }),
            b(s.issueDocument, 'verified_outlined', async () => {
              if (missingRequired(d.type, d.content).length) return toast(s.fillRequired, 'warning');
              if (!(await confirmDialog(s.issueDocumentQ, s.issueWarning, { ok: s.issueDocument }))) return;
              run(async () => { const issued = docOf(await api.post(`/api/documents/${d.id}/issue`, {})); toast(s.documentIssued(issued.number || ''), 'success'); await load(); });
            }, 'primary'),
            b(s.delete, null, async () => { if (!(await confirmDialog(s.deleteDraftQ, s.documentType(d.type), { ok: s.delete }))) return; run(async () => { await api.del(`/api/documents/${d.id}`); ctx.close(true); }); }, 'text'),
          ] : null,
          canCancel(d) ? h('button.btn.btn-text', { type: 'button', disabled: busy, style: { color: 'var(--surgery)' }, onclick: async () => {
            const reason = h('input', { type: 'text', placeholder: ' ', maxLength: 500 });
            const why = await dialog({ title: s.cancelDocumentQ, content: () => h('div', { style: { width: '420px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '12px' } }, h('div', s.cancelDocumentHint), h('label.field', reason, h('span.field-label', s.cancelReasonLabel))),
              actions: (close) => [button(s.no, { kind: 'text', onClick: () => close(null) }), button(s.cancelDocument, { onClick: () => { if (reason.value.trim()) close(reason.value.trim()); } })] });
            if (why) run(async () => { await api.post(`/api/documents/${d.id}/cancel`, { reason: why }); await load(); if (d.status === 'cancelled') toast(s.documentStatus('cancelled')); });
          } }, icon('block_rounded', 18), h('span', s.cancelDocument)) : null),
        busy ? spinner() : null,
        sectionCard({
          title: s.documentType(d.type), icon: docIcon(d.type),
          children: [
            fields.map((f) => (f.kind === 'toggle' ? (d.content[f.key] === true ? h('div.muted', { style: { marginBottom: '8px' } }, `✓ ${s.documentField(f.key)}`) : null)
              : text(d, f.key) ? h('div', { style: { marginBottom: '10px' } }, h('div.muted', { style: { fontSize: '12.5px' } }, s.documentField(f.key)), h('div', { style: { whiteSpace: 'pre-wrap' } }, f.kind === 'urgency' ? docTr.urgencyLabel(text(d, f.key)) : text(d, f.key))) : null)),
            d.type === 'sick_leave' && Number.isInteger(d.content.days) ? h('b', { style: { color: 'var(--brand)' } }, s.sickLeaveDays(d.content.days)) : null,
          ],
        }),
        sectionCard({ title: s.history, icon: 'history_rounded', children: (d.history || []).map((x) => h('div.muted', { style: { fontSize: '12.5px', marginBottom: '6px' } }, `${fmtDateTime(x.timestamp)}  ·  ${s.documentAction(x.action)}  ·  ${x.username}${x.note ? `  ·  ${x.note}` : ''}`)) })));
  }
  draw();
  load();
}

// ------------------------------------------------------------ the register
function registerPage(el, ctx) {
  let type = '';
  let status = '';
  let from = '';
  let to = '';
  let pageNo = 1;
  let data = null;
  let error = null;
  const q = h('input', { type: 'text', placeholder: s.searchDocumentsHint });
  q.addEventListener('keydown', (e) => { if (e.key === 'Enter') { pageNo = 1; load(); } });
  const filters = h('div');
  const body = h('div');
  if (ctx.layer) el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { onClick: () => ctx.close() }), h('h1', s.patientDocuments)));
  el.append(h('div', { style: { padding: '16px', maxWidth: '1200px', margin: '0 auto', width: '100%' } }, filters, h('div', { style: { height: '12px' } }), body));
  async function load() {
    error = null;
    try {
      data = await api.get('/api/documents', { type: type || null, status: status || null, from: from ? new Date(`${from}T00:00`).toISOString() : null, to: to ? new Date(new Date(`${to}T00:00`).getTime() + 864e5).toISOString() : null, q: q.value.trim() || null, page: String(pageNo), pageSize: '50' });
    } catch (e) { error = e.message; }
    draw();
  }
  const set = (fn) => { fn(); pageNo = 1; load(); };
  function drawFilters() {
    const sel = (opts, value, onChange, width) => { const x = h('select', opts.map(([v, l]) => h('option', { value: v }, l))); x.value = value; x.onchange = () => onChange(x.value); return h('label.field.field-select.dense', { style: { width } }, x, h('span.field-caret', icon('expand_more', 20))); };
    const date = (v, fn) => { const i = h('input.box', { type: 'date', value: v, style: { width: '150px' } }); i.onchange = () => set(() => fn(i.value)); return i; };
    const statuses = [...(canWriteDocuments() ? ['draft'] : []), 'issued', 'cancelled'];
    put(filters, h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
      h('label.search-box', { style: { width: '260px' } }, icon('search_rounded'), q),
      sel([['', s.allTypes], ...DOC_TYPES.map((t) => [t, s.documentType(t)])], type, (v) => set(() => { type = v; }), '210px'),
      sel([['', s.allStatuses], ...statuses.map((x) => [x, s.documentStatus(x)])], status, (v) => set(() => { status = v; }), '170px'),
      date(from, (v) => { from = v; }), date(to, (v) => { to = v; }),
      from || to ? iconButton('clear_rounded', { title: s.anyDate, onClick: () => set(() => { from = ''; to = ''; drawFilters(); }) }) : null));
  }
  function draw() {
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (!data) return put(body, spinner());
    if (!data.items.length) return put(body, h('div', { style: { height: '50vh' } }, emptyState('description_outlined', s.noDocuments, s.patientDocumentsHint)));
    const first = (data.page - 1) * data.pageSize + 1;
    const pageCount = data.total === 0 ? 1 : Math.ceil(data.total / data.pageSize);
    put(body, h('div.card-grid', data.items.map(docOf).map((d) => documentTile(d, { showPatient: true, onClick: () => ctx.openScreen('document', { id: d.id, onClose: load }) }))),
      h('div', { style: { display: 'flex', justifyContent: 'flex-end', alignItems: 'center', gap: '4px', marginTop: '8px' } },
        h('span.muted', s.pageInfo(first, first + data.items.length - 1, data.total)),
        Object.assign(iconButton('chevron_left_rounded', { title: s.previous, onClick: () => { pageNo--; load(); } }), { disabled: pageNo <= 1 }),
        Object.assign(iconButton('chevron_right_rounded', { title: s.next, onClick: () => { pageNo++; load(); } }), { disabled: pageNo >= pageCount })));
  }
  drawFilters();
  draw();
  load();
}
