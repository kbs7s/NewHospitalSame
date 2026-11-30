// The pharmacy (app/lib/screens/pharmacy_screens.dart): the prescription /
// invoice form with its live print preview, the log, the drugs, the
// patients served and the print settings.
import { api, ApprovalPending } from '../api.js';
import { s } from '../i18n.js';
import { h, icon, iconButton, button, dialog, field, toast, fab, emptyState, spinner, select } from '../ui.js';
import { money, state } from '../state.js';
import { sectionCard } from './patient_detail.js';
import { dashTable, dashTag } from '../dash.js';
import { actionBar, bigButton, quickRecall, rowChip, askReason, sentForApproval, searchBox, chip, today } from '../kit.js';
import { printPharmacy, rxPreview } from '../print/pharmacy.js';
import { downloadCsv } from '../csv.js';

export const statusTone = (st) => ({ cash: 'var(--success)', account: '#2563EB' })[st] || '#7C3AED';
const statusTag = (st) => h('span.badge', { style: { color: statusTone(st), background: `color-mix(in srgb, ${statusTone(st)} 10%, var(--surface))`, borderColor: `color-mix(in srgb, ${statusTone(st)} 30%, var(--surface))` } }, s.pharmacyStatus(st));
const intOf = (v, d = 0) => { const n = parseInt(String(v).replace(/,/g, '').trim(), 10); return Number.isNaN(n) ? d : n; };
const getSettings = () => api.get('/api/pharmacy/settings').catch((e) => (e.status === 404 ? {} : {}));

export function render(el, ctx) {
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
  let settings = {};
  let busy = false;
  let error = null;
  let discount = 0;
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
    lines = (r?.lines || []).map(newLine);
    if (!lines.length) lines.push(newLine());
    error = null;
  };
  fill(ctx.params.existing);

  const filled = () => lines.filter((l) => l.name.trim());
  const subtotal = () => (status === 'rx' ? 0 : filled().reduce((n, l) => n + intOf(l.count, 1) * intOf(l.price), 0));
  const disc = () => (status === 'rx' ? 0 : discount);
  const tax = () => (status === 'rx' ? 0 : Math.round((subtotal() - disc()) * taxPct / 100));
  const total = () => subtotal() - disc() + tax();
  const current = () => ({
    day, pid, ...Object.fromEntries(FIELDS.map((k) => [k, (f[k] || '').trim()])), status, discount: disc(), taxPct: status === 'rx' ? 0 : taxPct,
    lines: filled().map((l) => ({ drugId: l.drugId, name: l.name.trim(), strength: l.strength.trim() || null, count: intOf(l.count, 1), dosage: l.dosage.trim() || null, unitPrice: intOf(l.price), note: l.note.trim() || null })),
  });

  const load = async () => {
    try { drugs = await api.get('/api/pharmacy/drugs'); } catch { /* ignore */ }
    try { next = (await api.get('/api/pharmacy/next-number')).number; } catch { /* ignore */ }
    settings = await getSettings();
    draw();
  };

  async function save(print) {
    const r = current();
    if (!r.patient) { error = s.insNameRequired; return draw(); }
    if (!r.lines.length) { error = s.pharmacyNoLines; return draw(); }
    if (status === 'account' && (!pid || !inHospital)) { error = s.pharmacyAccountInpatient; return draw(); }
    busy = true; error = null; draw();
    try {
      const saved = editing ? await api.put(`/api/pharmacy/rx/${editing.id}`, r) : await api.post('/api/pharmacy/rx', r);
      toast(s.pharmacySaved(saved.number), 'success');
      if (print) printPharmacy(saved, print, settings);
      fill(null);
      if (ctx.close) savedFlag = true;
      load();
    } catch (e) {
      if (e instanceof ApprovalPending) { sentForApproval(); fill(null); } else error = e.message;
    } finally { busy = false; draw(); }
  }

  async function recall(v) {
    const n = parseInt(v.trim(), 10);
    if (Number.isNaN(n)) return;
    try {
      const hit = (await api.all('/api/pharmacy/rx', { q: String(n), cancelled: 'all' })).find((r) => r.number === n);
      if (!hit) return toast(s.pharmacyNoNumber(n), 'warning');
      fill(hit);
      draw();
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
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

  const useDrug = (l, d) => { l.drugId = d.id; l.name = d.name; l.strength = d.strength || ''; if (!l.dosage.trim()) l.dosage = d.dosage || ''; l.price = String(d.unitPrice); };

  const previewHost = h('div');
  const totalsHost = h('div');
  const refreshLive = () => {
    const prices = status !== 'rx';
    totalsHost.replaceChildren(h('div.ph-totals',
      h('div.row', h('span', s.pharmacyItemsCount), h('b', String(filled().length))),
      prices ? h('div.row', h('span', s.subtotal), h('span', money(subtotal()))) : h('div.muted', s.pharmacyNoPrices),
      h('hr'),
      h('div.row', h('b', s.pharmacyNet), h('b', { style: { fontSize: '20px', color: 'var(--brand)' } }, prices ? money(total()) : '—'))));
    const c = current();
    previewHost.replaceChildren(rxPreview({ number: editing?.number ?? next ?? 0, ...c }, settings));
    el.querySelectorAll('[data-line-total]').forEach((cell) => {
      const l = lines[+cell.dataset.lineTotal];
      cell.textContent = !l || !l.name.trim() ? '—' : money(intOf(l.count, 1) * intOf(l.price));
    });
  };

  const inp = (value, onInput, opts = {}) => {
    const i = h('input.box.dense', { type: 'text', value, placeholder: opts.placeholder || '', dir: opts.dir, inputMode: opts.number ? 'numeric' : null, style: opts.number ? { textAlign: 'center' } : null });
    i.value = value;
    i.addEventListener('input', () => { if (opts.number) i.value = i.value.replace(/\D/g, ''); onInput(i.value); refreshLive(); });
    if (opts.list) i.setAttribute('list', opts.list);
    return i;
  };
  const labeled = (label, control, width) => h('label.ph-field', { style: { width: width ? `${width}px` : null } }, h('span', label), control);

  function draw() {
    const prices = status !== 'rx';
    const bar = actionBar([
      bigButton(s.pharmacyNewRx, 'add_rounded', { filled: false, disabled: busy, onClick: () => { fill(null); draw(); } }),
      bigButton(s.pharmacySaveLog, 'save_outlined', { color: 'var(--save)', disabled: busy, onClick: () => save() }),
      bigButton(s.pharmacyPrintRx, 'description_outlined', { filled: false, color: 'var(--print)', disabled: busy, onClick: () => save('rx') }),
      prices ? bigButton(s.pharmacyPrintInvoice, 'receipt_outlined', { filled: false, color: 'var(--invoice)', disabled: busy, onClick: () => save('invoice') }) : null,
      prices ? bigButton(s.pharmacyPrintBoth, 'print_rounded', { filled: false, color: 'var(--dark-button)', disabled: busy, onClick: () => save('both') }) : null,
    ], quickRecall(s.quickRecall, s.pharmacyRxNo, recall));

    const statusSel = h('select.box.dense', null, ['cash', 'rx', 'account'].map((x) => h('option', { value: x, disabled: x === 'account' && !(pid && inHospital) }, s.pharmacyStatus(x))));
    statusSel.value = status;
    statusSel.onchange = () => { status = statusSel.value; draw(); };
    const dayInput = h('input.box.dense', { type: 'date', dir: 'ltr' });
    dayInput.value = day;
    dayInput.onchange = () => { day = dayInput.value || today(); refreshLive(); };

    const patient = sectionCard({
      title: s.pharmacyPatientRx, icon: 'person_outline_rounded',
      trailing: editing ? dashTag(s.pharmacyLoaded(editing.number), 'save') : next != null ? dashTag(s.pharmacyNewNo(next), 'warning') : null,
      children: [
        h('div.ph-title-actions',
          button(pid == null ? s.pharmacyOurPatient : `${pid}${inHospital ? ` · ${s.pharmacyInHospital}` : ''}`, { kind: 'outlined', icon: 'person_search_outlined', onClick: pickPatient, small: true }),
          pid != null ? iconButton('link_off_rounded', { title: s.insUnlink, onClick: () => { pid = null; inHospital = false; if (status === 'account') status = 'cash'; draw(); } }) : null),
        h('div.ph-row',
          labeled(s.pharmacyRxNo, h('div.box.dense.readonly', h('b', String(editing?.number ?? next ?? '—'))), 140),
          labeled(s.date, dayInput, 170),
          labeled(s.patientName, inp(f.patient, (v) => { f.patient = v; }), 320)),
        h('div.ph-row',
          labeled(s.pharmacyPayment, h('div.select-wrap', statusSel, icon('expand_more', 20)), 260),
          labeled(s.age, inp(f.age, (v) => { f.age = v; }), 100),
          labeled(s.doctor, inp(f.doctor, (v) => { f.doctor = v; }), 220),
          labeled(s.pharmacyClinic, inp(f.clinic, (v) => { f.clinic = v; }), 220),
          labeled(s.pharmacyPharmacist, inp(f.pharmacist, (v) => { f.pharmacist = v; }), 220)),
      ],
    });

    const quick = h('select.box.dense', { style: { width: '260px' } }, h('option', { value: '' }, s.pharmacyQuickInsert), drugs.map((d) => h('option', { value: d.id }, `${d.name} ${d.strength || ''}`)));
    quick.onchange = () => {
      const d = drugs.find((x) => String(x.id) === quick.value);
      if (d) { const free = lines.find((l) => !l.name.trim()); const l = free || newLine(); if (!free) lines.push(l); useDrug(l, d); draw(); }
    };
    const head = ['#', s.pharmacyDrug, s.pharmacyStrength, s.pharmacyCount, s.pharmacyDosage, ...(prices ? [s.price, s.total] : []), s.notes, ''];
    const tpl = prices ? '28px 1.2fr 100px 70px 1.6fr 100px 100px 1fr 40px' : '28px 1.2fr 100px 70px 1.6fr 1fr 40px';
    const table = sectionCard({
      title: s.pharmacyLinesTitle, icon: 'medication_outlined', accent: '#2563EB', trailing: quick,
      children: [
        h('div.ph-table', { style: { '--cols': tpl } },
          h('div.ph-head', head.map((x) => h('span', x))),
          lines.map((l, i) => h('div.ph-line',
            h('span.muted', String(i + 1)),
            inp(l.name, (v) => { l.name = v; const d = drugs.find((x) => x.name === v); if (d) { useDrug(l, d); draw(); } }, { placeholder: s.pharmacyDrugHint, list: 'ph-drugs' }),
            inp(l.strength, (v) => { l.strength = v; }),
            inp(l.count, (v) => { l.count = v; }, { number: true }),
            inp(l.dosage, (v) => { l.dosage = v; }),
            ...(prices ? [inp(l.price, (v) => { l.price = v; }, { number: true }), h('b', { dataset: { lineTotal: i }, style: { textAlign: 'center', color: 'var(--success)' } }, '—')] : []),
            inp(l.note, (v) => { l.note = v; }),
            iconButton('close_rounded', { title: s.remove, size: 18, onClick: () => { lines.splice(i, 1); draw(); } })))),
        h('datalist', { id: 'ph-drugs' }, drugs.map((d) => h('option', { value: d.name }, [d.strength, d.form].filter(Boolean).join(' · ')))),
        h('div', { style: { display: 'flex', gap: '8px', marginTop: '6px' } },
          button(s.pharmacyAddLine, { kind: 'text', icon: 'add_rounded', onClick: () => { lines.push(newLine()); draw(); } }),
          button(s.pharmacyClearEmpty, { kind: 'text', onClick: () => { lines = lines.filter((l) => l.name.trim()); draw(); } })),
      ],
    });
    const notes = h('label.field.multiline', h('textarea', { rows: 3, placeholder: ' ' }), h('span.field-label', s.pharmacyNotes));
    notes.querySelector('textarea').value = f.notes;
    notes.querySelector('textarea').addEventListener('input', (e) => { f.notes = e.target.value; refreshLive(); });

    el.replaceChildren(
      ctx.close ? h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.pharmacyNewRx)) : '',
      h('div.ph-layout',
      h('div.ph-form',
        bar,
        error ? h('div', { style: { color: 'var(--surgery)' } }, error) : null,
        patient, table,
        h('div.ph-bottom', notes, totalsHost)),
      h('div.ph-preview', h('div.muted', { style: { fontWeight: 800, fontSize: '13px', marginBottom: '8px' } }, s.preview), previewHost)));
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
  getSettings().then((x) => { settings = x; });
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
    downloadCsv('pharmacy', [s.pharmacyRxNo, s.date, s.patientName, s.fileNumber, s.doctor, s.pharmacyPayment, s.total, s.cancelledWatermark],
      list.map((r) => [r.number, r.day, r.patient, r.pid || '', r.doctor || '', s.pharmacyStatus(r.status), r.total, r.cancelled ? 1 : 0]));
    toast(s.csvSaved('pharmacy.csv'), 'success');
  };
  const search = searchBox(s.pharmacySearchHint, (v) => { query = v; load(); });
  function draw() {
    const total = (list || []).reduce((n, r) => n + r.total, 0);
    el.replaceChildren(h('div.page-pad',
      h('div.chips', { style: { alignItems: 'center', gap: '8px' } }, search,
        [null, 'cash', 'rx', 'account'].map((x) => chip(x == null ? s.filterAll : s.pharmacyStatus(x), status === x, () => { status = x; load(); })),
        chip(s.cancelledWatermark, cancelled, () => { cancelled = !cancelled; load(); }),
        h('button.chip', { type: 'button', disabled: !list || !list.length, onclick: csv }, icon('table_view_outlined', 16), 'CSV')),
      error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : null,
      list == null && !error ? spinner() : null,
      list ? [
        h('div.muted', { style: { fontWeight: 700 } }, s.pharmacyLogSummary(list.length, money(total))),
        !list.length ? h('div', { style: { height: '240px' } }, emptyState('inventory_2_outlined', s.pharmacyNoRx)) : list.map((r) => h('div.card.ph-log-row',
          h('b', { style: { color: 'var(--brand)' } }, `#${r.number}`),
          h('span.muted', { dir: 'ltr' }, r.day),
          h('b', r.patient),
          r.doctor ? h('span.muted', r.doctor) : null,
          statusTag(r.status),
          r.cancelled ? dashTag(s.cancelledWatermark, 'surgery') : null,
          h('b', r.status !== 'rx' ? money(r.total) : '—'),
          rowChip(s.pharmacyPrintRx, 'var(--success)', () => printPharmacy(r, 'rx', settings)),
          r.status !== 'rx' ? rowChip(s.pharmacyPrintInvoice, '#D97706', () => printPharmacy(r, 'invoice', settings)) : null,
          !r.cancelled ? [rowChip(s.edit, '#2563EB', () => edit(r)), rowChip(s.pharmacyCancel, 'var(--surgery)', () => cancel(r))] : null)),
      ] : null));
    if (search.isConnected === false) { /* kept */ }
  }
  draw();
  load();
}

// ------------------------------------------------------------- drugs
function drugsScreen(el) {
  let drugs = null;
  let q = '';
  const load = async () => {
    try { drugs = await api.get('/api/pharmacy/drugs', { includeInactive: 'true' }); } catch { drugs = []; }
    draw();
  };
  async function edit(d) {
    const name = field(s.pharmacyDrug, { value: d?.name || '' });
    const strength = field(s.pharmacyStrength, { value: d?.strength || '' });
    const form = field(s.pharmacyForm, { value: d?.form || '' });
    const dosage = field(s.pharmacyDosage, { value: d?.dosage || '' });
    const price = field(s.price, { value: String(d?.unitPrice ?? 0) });
    price.input.addEventListener('input', () => { price.input.value = price.input.value.replace(/\D/g, ''); });
    const active = h('input', { type: 'checkbox' });
    active.checked = d ? d.active : true;
    const got = await dialog({
      title: d ? s.pharmacyEditDrug : s.pharmacyAddDrug,
      content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '10px', paddingTop: '6px' } }, name, strength, form, dosage, price,
        d ? h('label.switch-row', h('span', s.showInList), h('span.switch', active, h('span.switch-track'))) : null,
        d ? h('div.muted', { style: { fontSize: '12px' } }, s.pharmacyPriceApproval) : null),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.save, {
        onClick: () => {
          if (!name.input.value.trim()) return;
          close({ name: name.input.value.trim(), strength: strength.input.value.trim(), form: form.input.value.trim(), dosage: dosage.input.value.trim(), unitPrice: intOf(price.input.value), ...(d ? { active: active.checked } : {}) });
        },
      })],
    });
    if (!got) return;
    try { d ? await api.put(`/api/pharmacy/drugs/${d.id}`, got) : await api.post('/api/pharmacy/drugs', got); } catch (e) { if (e instanceof ApprovalPending) sentForApproval(); else toast(s.couldNotSave(e.message), 'error'); }
    load();
  }
  const search = searchBox(s.search, (v) => { q = v; draw(); }, { live: true, width: 320 });
  const body = h('div');
  el.append(h('div.page-pad', { style: { paddingBottom: '96px' } }, h('div', search), body), fab(s.pharmacyAddDrug, 'add_rounded', () => edit()));
  function draw() {
    if (drugs == null) return body.replaceChildren(spinner());
    const shown = drugs.filter((d) => d.name.toLowerCase().includes(q.toLowerCase()));
    body.replaceChildren(dashTable({
      columns: [s.pharmacyDrug, s.pharmacyStrength, s.pharmacyForm, s.pharmacyDosage, s.price], flex: [3, 2, 2, 3, 2], numeric: [4], empty: s.pharmacyNoDrugs,
      rows: shown.map((d) => ({ onClick: () => edit(d), cells: [h('b', { style: { color: d.active ? 'var(--text)' : 'var(--text-muted)' } }, d.name), d.strength || '—', d.form || '—', d.dosage || '—', h('b', money(d.unitPrice))] })),
    }));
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
  const body = h('div');
  el.append(h('div.page-pad', h('div', searchBox(s.pharmacySearchHint, (v) => { q = v; load(); }, { width: 320 })), body));
  function draw() {
    if (list == null) return body.replaceChildren(spinner());
    body.replaceChildren(h('div', { style: { overflowX: 'auto' } }, h('div', { style: { minWidth: '720px' } }, dashTable({
      columns: [s.patientName, s.fileNumber, s.phone, s.pharmacyAllergy, s.pharmacyRxCount, s.pharmacyLastVisit], flex: [3, 2, 2, 3, 1, 2], numeric: [4], empty: s.pharmacyNoRx,
      rows: list.map((p) => {
        const allergy = [p.allergy, p.alerts].filter((x) => x).join(' · ');
        return {
          cells: [
            h('span', { style: { display: 'flex', alignItems: 'center', gap: '6px' } }, h('b.ellipsis', p.patient), p.inHospital ? dashTag(s.pharmacyInHospital, 'brand') : null),
            h('span', { style: { color: p.pid ? 'var(--text)' : 'var(--text-muted)' } }, p.pid || s.pharmacyWalkIn),
            p.phone || '—',
            h('span', { style: { color: p.allergy ? 'var(--surgery)' : 'var(--text)' } }, allergy || '—'),
            String(p.count),
            h('span', { dir: 'ltr' }, p.lastDay || '—'),
          ],
        };
      }),
    }))));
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
      return h('label.switch-row', h('span', label), h('span.switch', cb, h('span.switch-track')));
    };
    const num = (k, label, d) => { const fl = field(label, { value: String(Math.round(val(k, d))) }); fl.input.disabled = !admin; fl.input.addEventListener('change', () => { st[k] = Number(fl.input.value) || d; }); return h('div', { style: { width: '160px' } }, fl); };
    const footerF = field(s.labFooterNote, { value: val('footer', '') });
    footerF.input.disabled = !admin;
    footerF.input.addEventListener('input', () => { st.footer = footerF.input.value; });
    const slider = h('input', { type: 'range', min: 8, max: 16, step: 1, value: Math.min(16, Math.max(8, val('fontSize', 11))), disabled: !admin, style: { flex: 1 } });
    slider.oninput = () => set('fontSize', Number(slider.value));
    el.replaceChildren(h('div.page-pad', { style: { maxWidth: '900px' } },
      sectionCard({
        title: s.pharmacyPaper, icon: 'description_outlined',
        children: [
          h('div.chips', ['a5p', 'a5l', 'a4', 'thermal80', 'custom'].map((p) => chip(s.pharmacyPaperName(p), val('paper', 'a5p') === p, () => admin && set('paper', p)))),
          val('paper', 'a5p') === 'custom' ? h('div.chips', { style: { marginTop: '10px' } }, num('paperW', s.insPaperW, 148), num('paperH', s.insPaperH, 210)) : null,
          h('div.muted', { style: { fontWeight: 700, margin: '12px 0 6px' } }, s.pharmacyTemplate),
          h('div.chips', ['classic', 'modern', 'double', 'preprinted'].map((t) => chip(s.pharmacyTemplateName(t), val('template', 'classic') === t, () => admin && set('template', t)))),
          val('template', 'classic') === 'preprinted' ? h('div', { style: { marginTop: '10px' } }, num('topSpaceMm', s.labTopSpaceMm, 35)) : null,
          h('div', { style: { display: 'flex', alignItems: 'center', gap: '12px', marginTop: '12px' } }, h('span', `${s.insFontSize}: ${Math.round(val('fontSize', 11))}`), slider),
          h('div.segmented', { style: { marginTop: '8px' } }, ['compact', 'normal', 'relaxed'].map((d) => h(`button.seg${val('density', 'normal') === d ? '.on' : ''}`, { type: 'button', disabled: !admin, onclick: () => set('density', d) }, s.labDensity(d)))),
          h('div', { style: { display: 'flex', gap: '8px', marginTop: '12px' } }, COLORS.map((c) => h('button', { type: 'button', disabled: !admin, onclick: () => set('color', c), style: { width: '30px', height: '30px', borderRadius: '50%', background: c, border: val('color', '#0f766e') === c ? '3px solid var(--text)' : '0', cursor: 'pointer' } }))),
        ],
      }),
      sectionCard({
        title: s.pharmacyShow, icon: 'tune_rounded',
        children: [toggle('showRx', s.pharmacyShowRx), toggle('showWatermark', s.pharmacyShowWatermark), toggle('showClinic', s.pharmacyShowClinic), toggle('showPharmacistSign', s.pharmacyShowSign), toggle('framePatient', s.pharmacyFramePatient), footerF],
      }),
      h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center' } },
        admin ? button(s.save, { icon: 'save_outlined', disabled: busy, onClick: save }) : null,
        button(s.insTestPrint, { kind: 'outlined', icon: 'print_outlined', onClick: () => printPharmacy(SAMPLE_RX(), 'rx', st) }),
        !admin ? h('span.muted', s.pharmacySettingsAdmin) : null)));
  }
  load();
}

