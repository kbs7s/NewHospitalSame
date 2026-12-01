// The pharmacy (app/lib/screens/pharmacy_screens.dart), laid out as the
// pharmacy's HTML program ("نظام الوصفات الطبية والفواتير"): the full-width
// prescription / invoice form with its print previews, the log with its
// totals, the drugs with their form beside the list, the patients served
// and the print settings with a live preview.
import { api, ApprovalPending } from '../api.js';
import { s, isArabic } from '../i18n.js';
import { h, icon, iconButton, button, dialog, field, toast, emptyState, spinner, confirmDialog } from '../ui.js';
import { money, state } from '../state.js';
import { dashTag } from '../dash.js';
import { askReason, sentForApproval, chip, today } from '../kit.js';
import { printPharmacy, rxPreview, invoiceContent } from '../print/pharmacy.js';
import { page as printPage, previewOf, PAPER } from '../print/engine.js';
import { downloadCsv } from '../csv.js';
import { setTabCount } from '../app.js';

export const statusTone = (st) => ({ cash: 'var(--success)', account: '#2563EB' })[st] || '#7C3AED';
const statusTag = (st) => h('span.badge', { style: { color: statusTone(st), background: `color-mix(in srgb, ${statusTone(st)} 10%, var(--surface))`, borderColor: `color-mix(in srgb, ${statusTone(st)} 30%, var(--surface))` } }, s.pharmacyStatus(st));
const intOf = (v, d = 0) => { const n = parseInt(String(v).replace(/,/g, '').trim(), 10); return Number.isNaN(n) ? d : n; };
const getSettings = () => api.get('/api/pharmacy/settings').catch(() => ({}));
const tr = (en, ar) => (isArabic() ? ar : en);

// Drugs picked with "+ for the Rx" on the drugs page, waiting for the form.
const pendingDrugs = [];

/** A table with the dark head of the pharmacy program. */
function rxTable(columns, rows, { empty, minWidth = 720 } = {}) {
  return h('div.rx-table-wrap', h('table.rx-table', { style: { minWidth: `${minWidth}px` } },
    h('thead', h('tr', columns.map((c) => h('th', c)))),
    h('tbody', rows.length ? rows : h('tr', h('td.rx-empty', { colSpan: columns.length }, empty || '—')))));
}
const card = (title, ic, trailing, ...children) => h('div.card.rx-card',
  title ? h('div.rx-card-head', h('b', ic ? icon(ic, 19, 'var(--brand)') : null, title), trailing || null) : null, children);

// The counts on the pharmacy's tabs, as the program's tabs show them.
function refreshTabCounts() {
  api.page('/api/pharmacy/rx', {}, 0, 1).then((p) => setTabCount('rx-log', p.total)).catch(() => {});
  api.get('/api/pharmacy/drugs').then((d) => setTabCount('rx-drugs', d.length)).catch(() => {});
  api.get('/api/pharmacy/patients').then((d) => setTabCount('rx-patients', d.length)).catch(() => {});
}

export function render(el, ctx) {
  refreshTabCounts();
  const which = ctx.name;
  if (which === 'rx-log') return logScreen(el, ctx);
  if (which === 'rx-drugs') return drugsScreen(el, ctx);
  if (which === 'rx-patients') return patientsScreen(el, ctx);
  if (which === 'rx-settings') return settingsScreen(el, ctx);
  return formScreen(el, ctx);
}

// ------------------------------------------------------------- the Rx form
function formScreen(el, ctx) {
  const FIELDS = ['patient', 'age', 'sex', 'phone', 'doctor', 'clinic', 'pharmacist', 'allergy', 'notes'];
  let editing = null;
  let pid = null;
  let inHospital = false;
  let status = 'cash';
  let day = today();
  let next = null;
  let drugs = [];
  let recent = [];
  let settings = {};
  let busy = false;
  let error = null;
  let discount = 0;
  let taxOn = false;
  let taxPct = 0;
  let savedFlag = false;
  const f = {};
  let lines = [];

  const newLine = (l) => ({ drugId: l?.drugId ?? null, name: l?.name || '', strength: l?.strength || '', count: String(l?.count ?? 1), dosage: l?.dosage || '', price: String(l?.unitPrice ?? 0), note: l?.note || '' });
  const fill = (r) => {
    editing = r || null;
    for (const k of FIELDS) f[k] = r?.[k] || '';
    if (!r) f.pharmacist = state.user.username;
    pid = r?.pid || null;
    inHospital = r?.status === 'account';
    status = r?.status || 'cash';
    day = r?.day || today();
    discount = r?.discount || 0;
    taxPct = r?.taxPct || 0;
    taxOn = taxPct > 0;
    if (!taxOn) taxPct = 8.25;
    lines = (r?.lines || []).map(newLine);
    // Drugs sent from the drugs page.
    while (!r && pendingDrugs.length) { const d = pendingDrugs.shift(); const l = newLine(); useDrug(l, d); lines.push(l); }
    while (lines.length < 3) lines.push(newLine());
    error = null;
  };
  const useDrug = (l, d) => { l.drugId = d.id; l.name = d.name; l.strength = d.strength || ''; if (!l.dosage.trim()) l.dosage = d.dosage || ''; l.price = String(d.unitPrice); };
  fill(ctx.params.existing);

  const filled = () => lines.filter((l) => l.name.trim());
  const subtotal = () => (status === 'rx' ? 0 : filled().reduce((n, l) => n + intOf(l.count, 1) * intOf(l.price), 0));
  const disc = () => (status === 'rx' ? 0 : Math.min(discount, subtotal()));
  const pct = () => (status === 'rx' || !taxOn ? 0 : taxPct);
  const tax = () => Math.round((subtotal() - disc()) * pct() / 100);
  const total = () => subtotal() - disc() + tax();
  const current = () => ({
    day, pid, ...Object.fromEntries(FIELDS.map((k) => [k, (f[k] || '').trim()])), status, discount: disc(), taxPct: pct(),
    lines: filled().map((l) => ({ drugId: l.drugId, name: l.name.trim(), strength: l.strength.trim() || null, count: intOf(l.count, 1), dosage: l.dosage.trim() || null, unitPrice: intOf(l.price), note: l.note.trim() || null })),
  });
  const printable = () => ({ number: editing?.number ?? next ?? 0, ...current(), subtotal: subtotal(), tax: tax(), total: total(), cancelled: !!editing?.cancelled });

  const load = async () => {
    try { drugs = await api.get('/api/pharmacy/drugs'); } catch { /* ignore */ }
    try { next = (await api.get('/api/pharmacy/next-number')).number; } catch { /* ignore */ }
    try { recent = (await api.all('/api/pharmacy/rx', { cancelled: 'all' })).slice(0, 200); } catch { /* ignore */ }
    settings = await getSettings();
    draw();
  };

  function check() {
    const r = current();
    if (!r.patient) return s.insNameRequired;
    if (!r.lines.length) return s.pharmacyNoLines;
    if (status === 'account' && (!pid || !inHospital)) return s.pharmacyAccountInpatient;
    return null;
  }
  async function save(print) {
    error = check();
    if (error) return draw();
    busy = true; draw();
    try {
      const saved = editing ? await api.put(`/api/pharmacy/rx/${editing.id}`, current()) : await api.post('/api/pharmacy/rx', current());
      toast(s.pharmacySaved(saved.number), 'success');
      if (print) printPharmacy(saved, print, settings);
      fill(null);
      if (ctx.close) savedFlag = true;
      load();
    } catch (e) {
      if (e instanceof ApprovalPending) { sentForApproval(); fill(null); } else error = e.message;
    } finally { busy = false; draw(); }
  }

  /** The program's "preview and print": the page as it prints, then save & print. */
  async function preview(kind) {
    error = check();
    if (error) return draw();
    const rx = printable();
    const slip = () => previewOf(printPage({ size: PAPER.slip, margin: 5, children: invoiceContent(rx) }));
    const title = { rx: s.pharmacyPrintRx, invoice: s.pharmacyPrintInvoice, both: s.pharmacyPrintBoth }[kind];
    const go = await dialog({
      wide: true, title,
      content: () => h('div.rx-preview-dialog',
        kind !== 'invoice' ? h('div', h('div.muted.rx-prev-label', tr('Prescription', 'الوصفة الطبية')), rxPreview(rx, settings)) : null,
        kind !== 'rx' ? h('div', h('div.muted.rx-prev-label', tr('Invoice (150 × 100 mm)', 'فاتورة الحساب (150 × 100 ملم)')), h('div.rx-slip-frame', slip())) : null),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(tr('Save and print', 'حفظ وطباعة'), { icon: 'print_rounded', onClick: () => close(true) })],
    });
    if (go) save(kind);
  }

  async function recall(id) {
    const hit = recent.find((r) => String(r.id) === String(id));
    if (!hit) return;
    fill(hit);
    draw();
  }
  async function cancelLoaded() {
    if (!editing || editing.cancelled) return;
    const why = await askReason({ title: s.pharmacyCancel, action: s.pharmacyCancel });
    if (!why) return;
    try { await api.post(`/api/pharmacy/rx/${editing.id}/cancel`, { reason: why }); toast(tr('Cancelled', 'أُلغيت الوصفة'), 'success'); fill(null); load(); } catch (e) { if (e instanceof ApprovalPending) sentForApproval(); else toast(s.actionFailed(e.message), 'error'); }
  }

  async function pickPatient() {
    let hits = [];
    const list = h('div.lookup-list');
    const q = h('input.box', { type: 'text', placeholder: s.theatreSearchPatients });
    const p = await dialog({
      title: s.pharmacyOurPatient,
      content: (close) => {
        q.addEventListener('input', async () => {
          try { hits = await api.get('/api/pharmacy/lookup', { q: q.value }); } catch { hits = []; }
          list.replaceChildren(...hits.map((x) => h('button.lookup-row', { type: 'button', onclick: () => close(x) },
            h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', x.name), h('div.muted', { style: { fontSize: '12.5px' } }, [x.pid, x.age, x.alerts].filter(Boolean).join(' · '))),
            x.inHospital ? dashTag(s.pharmacyInHospital, 'brand') : null)));
        });
        return h('div', { style: { width: '100%', minHeight: '360px' } }, q, list);
      },
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) })],
    });
    if (!p) return;
    pid = p.pid; inHospital = !!p.inHospital;
    f.patient = p.name; f.age = p.age || ''; f.sex = p.sex || ''; f.phone = p.phone || '';
    if (!f.doctor.trim()) f.doctor = p.doctor || '';
    if (!f.allergy.trim()) f.allergy = p.alerts || '';
    draw();
  }

  const totalsHost = h('div');
  const refreshLive = () => {
    const prices = status !== 'rx';
    const discIn = h('input.box.dense', { type: 'text', inputMode: 'numeric', value: String(discount || 0), style: { width: '130px', textAlign: 'center' } });
    discIn.addEventListener('change', () => { discount = intOf(discIn.value); refreshLive(); });
    const taxCb = h('input', { type: 'checkbox' });
    taxCb.checked = taxOn;
    taxCb.onchange = () => { taxOn = taxCb.checked; refreshLive(); };
    const taxIn = h('input.box.dense', { type: 'text', inputMode: 'decimal', value: String(taxPct), style: { width: '80px', textAlign: 'center' }, disabled: !taxOn });
    taxIn.addEventListener('change', () => { const v = Number(taxIn.value.replace(',', '.')); taxPct = Number.isFinite(v) && v >= 0 ? v : 0; refreshLive(); });
    totalsHost.replaceChildren(h('div.rx-summary',
      h('div.row', h('span', s.pharmacyItemsCount), h('b', String(filled().length))),
      prices ? [
        h('div.row', h('span', s.subtotal), h('b', money(subtotal()))),
        h('div.row', h('span', `${s.discount}:`), discIn),
        h('hr'),
        h('div.row', h('label.check-row', { style: { border: 0, padding: 0 } }, taxCb, h('span', s.pharmacyTaxOn)), h('span', { style: { display: 'inline-flex', alignItems: 'center', gap: '6px' } }, taxIn, '%')),
        taxOn && tax() ? h('div.row.muted', h('span', `${s.pharmacyTax} (${taxPct}%)`), h('span', money(tax()))) : null,
      ] : h('div.muted', s.pharmacyNoPrices),
      h('div.rx-net', h('span', s.pharmacyNet), h('b', prices ? money(total()) : '—'))));
    el.querySelectorAll('[data-line-total]').forEach((cell) => {
      const l = lines[+cell.dataset.lineTotal];
      cell.textContent = !l || !l.name.trim() || status === 'rx' ? '—' : money(intOf(l.count, 1) * intOf(l.price));
    });
  };

  const inp = (value, onInput, opts = {}) => {
    const i = h('input.box.dense', { type: 'text', value, placeholder: opts.placeholder || '', dir: opts.dir, inputMode: opts.number ? 'numeric' : null, style: opts.number ? { textAlign: 'center' } : null });
    i.value = value;
    i.addEventListener('input', () => { if (opts.number) i.value = i.value.replace(/\D/g, ''); onInput(i.value); refreshLive(); });
    if (opts.list) i.setAttribute('list', opts.list);
    return i;
  };
  const labeled = (label, control) => h('label.ph-field', h('span', label), control);

  function draw() {
    const prices = status !== 'rx';
    const recallSel = h('select.box.dense', { style: { minWidth: '220px' } }, h('option', { value: '' }, tr('-- Pick an Rx number --', '-- اختر رقم الوصفة --')),
      recent.map((r) => h('option', { value: r.id }, `#${r.number} — ${r.patient}${r.cancelled ? ` (${s.cancelledWatermark})` : ''}`)));
    recallSel.onchange = () => recall(recallSel.value);
    const toolbar = h('div.card.rx-toolbar',
      h('div.rx-toolbar-row',
        button(s.pharmacyNewRx, { kind: 'save', icon: 'add_rounded', disabled: busy, onClick: () => { fill(null); draw(); } }),
        button(s.pharmacySaveLog, { icon: 'save_outlined', disabled: busy, onClick: () => save() }),
        editing && !editing.cancelled ? button(tr('Delete', 'حذف'), { kind: 'danger-soft', icon: 'delete_outline_rounded', disabled: busy, onClick: cancelLoaded }) : null,
        h('span', { style: { flex: 1 } }),
        h('label.rx-recall', h('span', `${s.quickRecall}:`), h('div.select-wrap', recallSel, icon('expand_more', 20)))),
      h('div.rx-toolbar-row',
        button(tr('Preview & print the Rx', 'معاينة وطباعة وصفة طبية (Rx)'), { kind: 'print', icon: 'description_outlined', disabled: busy, onClick: () => preview('rx') }),
        prices ? button(tr('Preview & print the invoice', 'معاينة وطباعة فاتورة حساب'), { kind: 'invoice', icon: 'receipt_outlined', disabled: busy, onClick: () => preview('invoice') }) : null,
        prices ? button(s.pharmacyPrintBoth, { kind: 'dark', icon: 'print_rounded', disabled: busy, onClick: () => preview('both') }) : null));

    const statusSel = h('select.box.dense', null, ['cash', 'rx', 'account'].map((x) => h('option', { value: x, disabled: x === 'account' && !(pid && inHospital) }, s.pharmacyStatus(x))));
    statusSel.value = status;
    statusSel.onchange = () => { status = statusSel.value; draw(); };
    const dayInput = h('input.box.dense', { type: 'date', dir: 'ltr' });
    dayInput.value = day;
    dayInput.onchange = () => { day = dayInput.value || today(); };
    const sexSel = h('select.box.dense', { style: { width: '92px', flex: 'none' } }, [['', '—'], ['M', s.male], ['F', s.female]].map(([v, l]) => h('option', { value: v }, l)));
    sexSel.value = f.sex || '';
    sexSel.onchange = () => { f.sex = sexSel.value; };

    const patient = card(s.pharmacyPatientRx, 'person_outline_rounded',
      h('div', { style: { display: 'flex', gap: '6px', alignItems: 'center', flexWrap: 'wrap' } },
        editing ? dashTag(s.pharmacyLoaded(editing.number), 'save') : next != null ? dashTag(s.pharmacyNewNo(next), 'warning') : null,
        editing?.cancelled ? dashTag(s.cancelledWatermark, 'surgery') : null,
        button(pid == null ? s.pharmacyOurPatient : `${pid}${inHospital ? ` · ${s.pharmacyInHospital}` : ''}`, { kind: 'outlined', icon: 'person_search_outlined', onClick: pickPatient, small: true }),
        pid != null ? iconButton('link_off_rounded', { title: s.insUnlink, onClick: () => { pid = null; inHospital = false; if (status === 'account') status = 'cash'; draw(); } }) : null),
      h('div.rx-grid',
        labeled(s.pharmacyRxNo, h('div.box.dense.readonly', h('b', String(editing?.number ?? next ?? '—')))),
        labeled(s.date, dayInput),
        h('label.ph-field.span2', h('span', s.patientName), inp(f.patient, (v) => { f.patient = v; })),
        labeled(s.pharmacyAgeSex, h('div', { style: { display: 'flex', gap: '6px' } }, inp(f.age, (v) => { f.age = v; }, { placeholder: tr('e.g. 34', 'مثال: 34 سنة') }), sexSel)),
        labeled(s.phone, inp(f.phone, (v) => { f.phone = v; }, { dir: 'ltr', placeholder: '077...' })),
        labeled(s.doctor, inp(f.doctor, (v) => { f.doctor = v; })),
        labeled(s.pharmacyClinic, inp(f.clinic, (v) => { f.clinic = v; })),
        labeled(s.pharmacyPharmacist, inp(f.pharmacist, (v) => { f.pharmacist = v; })),
        labeled(s.pharmacyPayment, h('div.select-wrap', statusSel, icon('expand_more', 20))),
        h('label.ph-field.span2', h('span', s.pharmacyAllergy), inp(f.allergy, (v) => { f.allergy = v; }))));

    const quick = h('select.box.dense', { style: { width: '260px' } }, h('option', { value: '' }, s.pharmacyQuickInsert), drugs.map((d) => h('option', { value: d.id }, `${d.name} ${d.strength || ''}`)));
    quick.onchange = () => {
      const d = drugs.find((x) => String(x.id) === quick.value);
      if (d) { const free = lines.find((l) => !l.name.trim()); const l = free || newLine(); if (!free) lines.push(l); useDrug(l, d); draw(); }
    };
    const columns = ['#', s.pharmacyDrug, s.pharmacyStrength, s.pharmacyCount, s.pharmacyDosage, ...(prices ? [s.price, s.total] : []), s.notes, ''];
    const table = card(s.pharmacyLinesTitle, 'medication_outlined',
      h('div', { style: { display: 'flex', gap: '8px', flexWrap: 'wrap', alignItems: 'center' } }, quick,
        button(s.pharmacyAddLine, { icon: 'add_rounded', small: true, onClick: () => { lines.push(newLine()); draw(); } }),
        button(s.pharmacyClearEmpty, { kind: 'tonal', small: true, onClick: () => { lines = lines.filter((l) => l.name.trim()); if (!lines.length) lines.push(newLine()); draw(); } })),
      rxTable(columns, lines.map((l, i) => h('tr',
        h('td.muted', { style: { width: '28px', textAlign: 'center' } }, String(i + 1)),
        h('td', { style: { minWidth: '200px' } }, inp(l.name, (v) => { l.name = v; const d = drugs.find((x) => x.name === v); if (d) { useDrug(l, d); draw(); } }, { placeholder: s.pharmacyDrugHint, list: 'ph-drugs' })),
        h('td', { style: { width: '110px' } }, inp(l.strength, (v) => { l.strength = v; }, { placeholder: s.pharmacyStrength })),
        h('td', { style: { width: '76px' } }, inp(l.count, (v) => { l.count = v; }, { number: true })),
        h('td', { style: { minWidth: '180px' } }, inp(l.dosage, (v) => { l.dosage = v; }, { placeholder: tr('e.g. 1×3 after food', 'مثال: 1×3 بعد الطعام') })),
        ...(prices ? [h('td', { style: { width: '110px' } }, inp(l.price, (v) => { l.price = v; }, { number: true })), h('td.rx-line-total', { dataset: { lineTotal: i } }, '—')] : []),
        h('td', { style: { minWidth: '130px' } }, inp(l.note, (v) => { l.note = v; }, { placeholder: tr('Note…', 'ملاحظة...') })),
        h('td', { style: { width: '40px' } }, iconButton('close_rounded', { title: s.remove, size: 18, onClick: () => { lines.splice(i, 1); if (!lines.length) lines.push(newLine()); draw(); } })))), { minWidth: 940 }),
      h('datalist', { id: 'ph-drugs' }, drugs.map((d) => h('option', { value: d.name }, [d.strength, d.form].filter(Boolean).join(' · ')))));

    const notes = h('label.field.multiline', h('textarea', { rows: 4, placeholder: ' ' }), h('span.field-label', s.pharmacyNotes));
    notes.querySelector('textarea').value = f.notes;
    notes.querySelector('textarea').addEventListener('input', (e) => { f.notes = e.target.value; });

    el.replaceChildren(
      ctx.close ? h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', editing ? s.pharmacyLoaded(editing.number) : s.pharmacyNewRx)) : '',
      h('div.rx-page',
        toolbar,
        error ? h('div.rx-error', icon('error_outline_rounded', 18), error) : null,
        patient, table,
        h('div.rx-bottom', h('div', notes), totalsHost)));
    refreshLive();
    if (savedFlag) { savedFlag = false; ctx.close(true); }
  }

  draw();
  load();
}

// ------------------------------------------------------------- the log
function logScreen(el, ctx) {
  let list = null;
  let status = null;
  let cancelled = false;
  let query = '';
  let error = null;
  let settings = {};
  let counts = { patients: null, drugs: null };
  getSettings().then((x) => { settings = x; });
  Promise.all([api.get('/api/pharmacy/patients').catch(() => null), api.get('/api/pharmacy/drugs').catch(() => null)])
    .then(([p, d]) => { counts = { patients: p?.length ?? null, drugs: d?.length ?? null }; draw(); });
  const load = async () => {
    try { list = await api.all('/api/pharmacy/rx', { q: query || null, status, cancelled: cancelled ? 'only' : null }); error = null; } catch (e) { error = e.message; }
    draw();
  };
  const edit = (r) => ctx.openScreen('rx-form', { existing: r, onClose: load });
  const cancel = async (r) => {
    const why = await askReason({ title: s.pharmacyCancel, action: s.pharmacyCancel });
    if (!why) return;
    try { await api.post(`/api/pharmacy/rx/${r.id}/cancel`, { reason: why }); } catch (e) { if (e instanceof ApprovalPending) sentForApproval(); else toast(s.actionFailed(e.message), 'error'); }
    load();
  };
  const csv = () => {
    downloadCsv('pharmacy', [s.pharmacyRxNo, s.date, s.patientName, s.fileNumber, s.doctor, s.pharmacyDrugs, s.pharmacyPayment, s.total, s.cancelledWatermark],
      list.map((r) => [r.number, r.day, r.patient, r.pid || '', r.doctor || '', (r.lines || []).map((l) => `${l.name} (${l.count})`).join('، '), s.pharmacyStatus(r.status), r.total, r.cancelled ? 1 : 0]));
    toast(s.csvSaved('pharmacy.csv'), 'success');
  };
  const search = h('input.box', { type: 'search', placeholder: s.pharmacySearchHint });
  let t;
  search.addEventListener('input', () => { clearTimeout(t); t = setTimeout(() => { query = search.value.trim(); load(); }, 300); });
  const host = h('div.rx-page');
  el.replaceChildren(host);
  function draw() {
    const live = (list || []).filter((r) => !r.cancelled);
    const sales = live.reduce((n, r) => n + (r.status !== 'rx' ? r.total : 0), 0);
    const stat = (label, value, tone) => h('div.card.rx-stat', h('div.muted', label), h('b', { style: { color: tone || 'var(--text)' } }, value));
    host.replaceChildren(
      h('div.rx-stats',
        stat(tr('Prescriptions and invoices', 'إجمالي الوصفات والفواتير'), list ? String(list.length) : '—'),
        stat(tr('Total sales', 'إجمالي المبيعات (المبالغ المسجلة)'), list ? money(sales) : '—', 'var(--success)'),
        stat(tr('Patients served', 'عدد المرضى المسجلين'), counts.patients == null ? '—' : String(counts.patients), '#2563EB'),
        stat(tr('Drugs in the list', 'عدد الأدوية في قاعدة البيانات'), counts.drugs == null ? '—' : String(counts.drugs), 'var(--brand)')),
      card(tr('Saved prescriptions and invoices', 'سجل الوصفات والفواتير المحفوظة'), 'inventory_2_outlined',
        h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center', flexWrap: 'wrap' } }, h('div', { style: { width: '280px' } }, search),
          button(tr('Export to Excel (CSV)', 'تصدير السجل إلى Excel (CSV)'), { kind: 'save', small: true, icon: 'table_view_outlined', disabled: !list || !list.length, onClick: csv })),
        h('div.chips', { style: { margin: '0 0 12px', gap: '6px' } },
          [null, 'cash', 'rx', 'account'].map((x) => chip(x == null ? s.filterAll : s.pharmacyStatus(x), status === x, () => { status = x; load(); })),
          chip(s.cancelledWatermark, cancelled, () => { cancelled = !cancelled; load(); })),
        error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : null,
        list == null && !error ? spinner() : null,
        list ? rxTable([s.pharmacyRxNo, s.date, s.patientName, s.doctor, tr('Drugs prescribed', 'الأدوية الموصوفة'), s.total, tr('Status', 'الحالة'), tr('Actions', 'إجراءات')],
          list.map((r) => h(`tr${r.cancelled ? '.rx-cancelled' : ''}`,
            h('td', h('b', { style: { color: 'var(--brand)' } }, `#${r.number}`)),
            h('td', { dir: 'ltr', style: { whiteSpace: 'nowrap' } }, r.day),
            h('td', h('b', r.patient), r.pid ? h('div.muted', { style: { fontSize: '11.5px' } }, r.pid) : null),
            h('td.muted', r.doctor || '—'),
            h('td.muted.rx-drugs-cell', (r.lines || []).map((l) => `${l.name} (${l.count})`).join('، ')),
            h('td', h('b', r.status !== 'rx' ? money(r.total) : '—')),
            h('td', statusTag(r.status), r.cancelled ? h('div', dashTag(s.cancelledWatermark, 'surgery')) : null),
            h('td.rx-actions',
              !r.cancelled ? h('button.rx-act.blue', { type: 'button', onclick: () => edit(r) }, tr('Open & edit', 'فتح وتعديل')) : null,
              h('button.rx-act.green', { type: 'button', onclick: () => printPharmacy(r, 'rx', settings) }, tr('Rx', 'وصفة Rx')),
              r.status !== 'rx' ? h('button.rx-act.amber', { type: 'button', onclick: () => printPharmacy(r, 'invoice', settings) }, tr('Invoice', 'فاتورة')) : null,
              !r.cancelled ? h('button.rx-act.red', { type: 'button', onclick: () => cancel(r) }, tr('Delete', 'حذف')) : null))),
          { empty: s.pharmacyNoRx, minWidth: 980 }) : null));
  }
  draw();
  load();
}

// ------------------------------------------------------------- drugs
function drugsScreen(el, ctx) {
  let drugs = null;
  let q = '';
  let editing = null;
  const form = { name: '', strength: '', form: '', dosage: '', price: '' };
  const load = async () => {
    try { drugs = await api.get('/api/pharmacy/drugs', { includeInactive: 'true' }); } catch { drugs = []; }
    draw();
  };
  const reset = () => { editing = null; Object.assign(form, { name: '', strength: '', form: '', dosage: '', price: '' }); };
  const startEdit = (d) => { editing = d; Object.assign(form, { name: d.name, strength: d.strength || '', form: d.form || '', dosage: d.dosage || '', price: String(d.unitPrice ?? 0) }); draw(); el.querySelector('.rx-drug-form input')?.focus(); };
  async function saveDrug() {
    if (!form.name.trim()) { el.querySelector('.rx-drug-form input')?.focus(); return; }
    const body = { name: form.name.trim(), strength: form.strength.trim(), form: form.form.trim(), dosage: form.dosage.trim(), unitPrice: intOf(form.price) };
    try {
      if (editing) await api.put(`/api/pharmacy/drugs/${editing.id}`, { ...body, active: editing.active });
      else await api.post('/api/pharmacy/drugs', body);
      toast(s.saved, 'success');
      reset();
    } catch (e) { if (e instanceof ApprovalPending) sentForApproval(); else toast(s.couldNotSave(e.message), 'error'); }
    load();
  }
  async function toggle(d) {
    if (d.active && !(await confirmDialog(tr('Remove from the list', 'حذف العلاج من القائمة'), tr(`${d.name} is hidden from new prescriptions; old ones keep it.`, `سيُخفى ${d.name} من الوصفات الجديدة، وتبقى الوصفات السابقة كما هي.`), { ok: tr('Remove', 'حذف'), danger: true }))) return;
    try { await api.put(`/api/pharmacy/drugs/${d.id}`, { name: d.name, strength: d.strength || '', form: d.form || '', dosage: d.dosage || '', unitPrice: d.unitPrice, active: !d.active }); } catch (e) { if (e instanceof ApprovalPending) sentForApproval(); else toast(s.actionFailed(e.message), 'error'); }
    load();
  }
  function toRx(d) {
    pendingDrugs.push(d);
    const formTab = ctx.tabs?.findIndex((x) => x.screen === 'rx-form');
    toast(tr(`${d.name} will be in the next prescription`, `أُضيف ${d.name} إلى الوصفة الجديدة`), 'success',
      formTab != null && formTab >= 0 ? { action: tr('Open the Rx', 'فتح الوصفة'), onAction: () => ctx.selectTab(formTab) } : {});
  }
  const host = h('div.rx-page');
  el.replaceChildren(host);
  const search = h('input.box', { type: 'search', placeholder: tr('Search by drug or strength…', 'ابحث عن اسم الدواء أو التركيز...') });
  search.addEventListener('input', () => { q = search.value; draw(); });
  function draw() {
    const fl = (k, label, opts = {}) => {
      const i = h('input', { type: 'text', placeholder: ' ', inputMode: opts.number ? 'numeric' : null, dir: opts.dir });
      i.value = form[k];
      i.addEventListener('input', () => { if (opts.number) i.value = i.value.replace(/\D/g, ''); form[k] = i.value; });
      i.addEventListener('keydown', (e) => { if (e.key === 'Enter') saveDrug(); });
      return h('label.field', i, h('span.field-label', label));
    };
    const shown = (drugs || []).filter((d) => `${d.name} ${d.strength || ''}`.toLowerCase().includes(q.toLowerCase()));
    host.replaceChildren(h('div.rx-two',
      card(editing ? s.pharmacyEditDrug : tr('Add or edit a drug', 'إضافة / تعديل علاج في القاعدة'), 'medication_outlined', null,
        h('div.rx-drug-form',
          fl('name', s.pharmacyDrug),
          h('div.pair', fl('strength', s.pharmacyStrength), fl('price', s.price, { number: true })),
          fl('dosage', tr('Usual dosage', 'طريقة الاستعمال الافتراضية')),
          fl('form', tr('Form / notes', 'الشكل الصيدلاني / الملاحظات')),
          editing ? h('div.muted', { style: { fontSize: '12px' } }, s.pharmacyPriceApproval) : null,
          h('div', { style: { display: 'flex', gap: '8px' } },
            button(tr('Save the drug', 'حفظ العلاج'), { icon: 'save_outlined', onClick: saveDrug }),
            button(editing ? s.cancel : tr('Clear', 'تفريغ'), { kind: 'tonal', onClick: () => { reset(); draw(); } })))),
      card(tr('Drugs and treatments', 'قائمة الأدوية والعلاجات المعرفة'), 'inventory_2_outlined', h('div', { style: { width: '280px' } }, search),
        drugs == null ? spinner() : rxTable([s.pharmacyDrug, s.pharmacyStrength, s.price, tr('Usual dosage', 'الاستعمال الافتراضي'), s.pharmacyForm, tr('Actions', 'إجراءات')],
          shown.map((d) => h(`tr${d.active ? '' : '.rx-cancelled'}`,
            h('td', h('b', d.name), d.active ? null : h('div', dashTag(s.inactive || tr('Hidden', 'مخفي'), 'neutral'))),
            h('td', h('b', { style: { color: 'var(--brand)' } }, d.strength || '—')),
            h('td', { style: { whiteSpace: 'nowrap' } }, money(d.unitPrice)),
            h('td.muted', d.dosage || '—'),
            h('td.muted', d.form || '—'),
            h('td.rx-actions',
              d.active ? h('button.rx-act.green', { type: 'button', onclick: () => toRx(d) }, tr('+ to Rx', '+ للوصفة')) : null,
              h('button.rx-act.blue', { type: 'button', onclick: () => startEdit(d) }, s.edit || tr('Edit', 'تعديل')),
              h('button.rx-act.red', { type: 'button', onclick: () => toggle(d) }, d.active ? tr('Delete', 'حذف') : tr('Restore', 'استعادة'))))),
          { empty: s.pharmacyNoDrugs, minWidth: 760 }))));
  }
  draw();
  load();
}

// ------------------------------------------------------------- patients served
function patientsScreen(el) {
  let list = null;
  let q = '';
  const load = async () => {
    try { list = await api.get('/api/pharmacy/patients', q ? { q } : null); } catch { list = []; }
    draw();
  };
  const host = h('div.rx-page');
  el.replaceChildren(host);
  const search = h('input.box', { type: 'search', placeholder: s.pharmacySearchHint });
  let t;
  search.addEventListener('input', () => { clearTimeout(t); t = setTimeout(() => { q = search.value.trim(); load(); }, 300); });
  function draw() {
    host.replaceChildren(card(tr('Patients and visitors', 'سجل المرضى والمراجعين'), 'people_outline', h('div', { style: { width: '280px' } }, search),
      list == null ? spinner() : rxTable([s.patientName, s.fileNumber, s.phone, s.pharmacyAllergy, s.pharmacyRxCount, s.pharmacyLastVisit],
        list.map((p) => {
          const allergy = [p.allergy, p.alerts].filter((x) => x).join(' · ');
          return h('tr',
            h('td', h('b', p.patient), p.inHospital ? h('span', { style: { marginInlineStart: '6px' } }, dashTag(s.pharmacyInHospital, 'brand')) : null),
            h('td', { style: { color: p.pid ? 'var(--text)' : 'var(--text-muted)' } }, p.pid || s.pharmacyWalkIn),
            h('td', { dir: 'ltr' }, p.phone || '—'),
            h('td', { style: { color: p.allergy ? 'var(--surgery)' : 'var(--text)', fontWeight: p.allergy ? 700 : 400 } }, allergy || '—'),
            h('td', h('b', String(p.count))),
            h('td', { dir: 'ltr' }, p.lastDay || '—'));
        }), { empty: s.pharmacyNoRx })));
  }
  draw();
  load();
}

// ------------------------------------------------------------- print settings
export const SAMPLE_RX = () => ({
  id: 0, number: 4, day: today(), patient: 'مراجع العيادة الاستشارية', age: '34', sex: 'F', doctor: 'د. أحمد الجبوري', clinic: 'العيادة الاستشارية',
  pharmacist: 'الصيدلاني', status: 'cash', subtotal: 5000, total: 5000,
  lines: [
    { name: 'Flagyl', strength: '500 mg', count: 1, dosage: 'قرص واحد كل 8 ساعات بعد الطعام', unitPrice: 1500 },
    { name: 'Ferofolic', strength: '1.1', count: 1, dosage: 'كبسولة واحدة يومياً بعد الغداء', unitPrice: 3500 },
  ],
});

function settingsScreen(el) {
  let st = null;
  let busy = false;
  const admin = state.user.role === 'Admin';
  const COLORS = ['#0f766e', '#1d4ed8', '#7c3aed', '#be123c', '#0f172a'];
  const load = async () => { st = { ...(await getSettings()) }; draw(); };
  const set = (k, v) => { st[k] = v; draw(); };
  const val = (k, d) => (st[k] ?? d);
  async function save() {
    busy = true; draw();
    try { st = await api.put('/api/pharmacy/settings', st); toast(s.saved, 'success'); } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
    busy = false; draw();
  }
  function draw() {
    if (!st) return el.replaceChildren(spinner());
    const toggle = (k, label) => {
      const cb = h('input', { type: 'checkbox', disabled: !admin });
      cb.checked = val(k, true);
      cb.onchange = () => set(k, cb.checked);
      return h('label.check-row', { style: { border: 0, padding: '4px 0' } }, cb, h('span', label));
    };
    const num = (k, label, d) => { const fl = field(label, { value: String(Math.round(val(k, d))) }); fl.input.disabled = !admin; fl.input.addEventListener('change', () => set(k, Number(fl.input.value) || d)); return h('div', { style: { width: '150px' } }, fl); };
    const footerF = field(s.labFooterNote, { value: val('footer', '') });
    footerF.input.disabled = !admin;
    footerF.input.addEventListener('change', () => set('footer', footerF.input.value));
    const slider = h('input', { type: 'range', min: 8, max: 16, step: 1, value: Math.min(16, Math.max(8, val('fontSize', 11))), disabled: !admin, style: { flex: 1 } });
    slider.onchange = () => set('fontSize', Number(slider.value));
    const paperName = s.pharmacyPaperName(val('paper', 'a5p'));
    el.replaceChildren(h('div.rx-page',
      card(tr('Prescription and invoice paper', 'تخصيص حجم وشكل ورقة الوصفة الطبية والفاتورة'), 'description_outlined', dashTag(paperName, 'brand'),
        h('div.rx-settings',
          h('div.rx-settings-form',
            h('div.muted.rx-set-label', s.pharmacyPaper),
            h('div.chips', ['a5p', 'a5l', 'a4', 'thermal80', 'custom'].map((p) => chip(s.pharmacyPaperName(p), val('paper', 'a5p') === p, () => admin && set('paper', p)))),
            val('paper', 'a5p') === 'custom' ? h('div.chips', { style: { marginTop: '10px' } }, num('paperW', s.insPaperW, 148), num('paperH', s.insPaperH, 210)) : null,
            h('div.muted.rx-set-label', s.pharmacyTemplate),
            h('div.chips', ['classic', 'modern', 'double', 'preprinted'].map((t) => chip(s.pharmacyTemplateName(t), val('template', 'classic') === t, () => admin && set('template', t)))),
            val('template', 'classic') === 'preprinted' ? h('div', { style: { marginTop: '10px' } }, num('topSpaceMm', s.labTopSpaceMm, 35)) : null,
            h('div', { style: { display: 'flex', alignItems: 'center', gap: '12px', marginTop: '14px' } }, h('span', `${s.insFontSize}: ${Math.round(val('fontSize', 11))}`), slider),
            h('div.segmented', { style: { marginTop: '10px' } }, ['compact', 'normal', 'relaxed'].map((d) => h(`button.seg${val('density', 'normal') === d ? '.on' : ''}`, { type: 'button', disabled: !admin, onclick: () => set('density', d) }, s.labDensity(d)))),
            h('div.muted.rx-set-label', tr('Colour', 'لون هوية الوصفة')),
            h('div', { style: { display: 'flex', gap: '8px' } }, COLORS.map((c) => h('button', { type: 'button', disabled: !admin, title: c, onclick: () => set('color', c), style: { width: '30px', height: '30px', borderRadius: '50%', background: c, border: val('color', '#0f766e') === c ? '3px solid var(--text)' : '0', cursor: 'pointer' } }))),
            h('div.rx-toggles', toggle('showRx', s.pharmacyShowRx), toggle('showWatermark', s.pharmacyShowWatermark), toggle('showClinic', s.pharmacyShowClinic), toggle('showPharmacistSign', s.pharmacyShowSign), toggle('framePatient', s.pharmacyFramePatient)),
            footerF,
            h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center', flexWrap: 'wrap', marginTop: '6px' } },
              admin ? button(tr('Save the paper settings', 'حفظ إعدادات حجم وشكل الوصفة'), { icon: 'save_outlined', disabled: busy, onClick: save }) : null,
              button(s.insTestPrint, { kind: 'dark', icon: 'print_outlined', onClick: () => printPharmacy(SAMPLE_RX(), 'rx', st) }),
              !admin ? h('span.muted', s.pharmacySettingsAdmin) : null)),
          h('div.rx-settings-preview',
            h('div.rx-card-head', h('b', tr('Live preview', 'معاينة فورية لشكل وأبعاد الورقة')), h('span.muted', paperName)),
            rxPreview(SAMPLE_RX(), st))))));
  }
  load();
}
