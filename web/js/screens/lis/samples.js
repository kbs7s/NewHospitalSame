// "Create laboratory order & register sample" beside the chain of custody
// (Ordered → Collected → Received → Accepted / Rejected → Processing →
// Completed → Stored), with the tube label.
import { api } from '../../api.js';
import { h, put, toast, spinner, dialog, button } from '../../ui.js';
import { byDept, department } from '../../lab_model.js';
import { labLabelPage, printLabLabel } from '../../print/lab_label.js';
import { previewOf } from '../../print/engine.js';
import { tr, card, table, field, input, select, statusBadge, statusLabel, priorityLabel, STATUSES, SPECIMENS, specimenLabel, REJECT_REASONS, deptLabel, sampleTests } from './common.js';

export function page(L) {
  let patients = null;
  let samples = null;
  let filter = '';
  let labelFor = null;
  const chosen = new Set();
  let testFilter = '';
  const formHost = h('div');
  const listHost = h('div');
  const labelHost = h('div');

  const f = {
    patient: h('select.box'),
    specimen: select(SPECIMENS.map((x) => [x, specimenLabel(x)]), 'Serum'),
    priority: select(['Routine', 'Urgent', 'STAT'].map((x) => [x, priorityLabel(x)]), 'Routine'),
    location: input(tr('Main phlebotomy station 1', 'غرفة سحب الدم الرئيسية 1')),
    status: select([['Collected', tr('Collected', 'سُحبت العينة')], ['Accepted', tr('Collected & accepted in lab', 'سُحبت وقُبلت في المختبر')], ['Ordered', tr('Ordered, awaiting collection', 'مطلوبة بانتظار السحب')]], 'Accepted'),
    notes: input('', { placeholder: tr('Fasting confirmed, clean venipuncture…', 'تأكيد الصيام، سحب نظيف...') }),
  };
  const active = () => byDept(L.tests).filter((t) => t.active);
  const groups = () => { const m = new Map(); for (const t of active()) { const g = (t.group || '').trim() || deptLabel(department(t)); if (!m.has(g)) m.set(g, []); m.get(g).push(t); } return m; };
  const checklist = h('div.lis-checklist');
  const presets = h('div.lis-presets');

  function drawChecklist() {
    const q = testFilter.trim().toLowerCase();
    const shown = active().filter((t) => !q || [t.code, t.name, t.group, department(t)].some((v) => String(v || '').toLowerCase().includes(q)));
    put(checklist, shown.length ? shown.map((t) => {
      const cb = h('input', { type: 'checkbox' });
      cb.checked = chosen.has(t.id);
      cb.onchange = () => { if (cb.checked) chosen.add(t.id); else chosen.delete(t.id); counter(); };
      return h('label.lis-check', cb, h('b.lis-mono', { dir: 'ltr' }, (t.code || '').toUpperCase()), h('span', { dir: 'auto' }, t.name), h('span.lis-tag', t.group || deptLabel(department(t))));
    }) : h('div.lis-sub', tr('No test matches', 'لا يوجد فحص مطابق')));
    put(presets, [...groups().entries()].slice(0, 14).map(([g, list]) => h('button.lis-link', { type: 'button', onclick: () => { const all = list.every((t) => chosen.has(t.id)); list.forEach((t) => (all ? chosen.delete(t.id) : chosen.add(t.id))); drawChecklist(); counter(); } }, `+${g}`)));
  }
  const count = h('span.lis-badge.blue');
  const counter = () => { count.textContent = tr(`${chosen.size} selected`, `${chosen.size} محدد`); };

  async function create() {
    const pid = Number(f.patient.value);
    if (!pid) { f.patient.focus(); return toast(tr('Choose the patient', 'اختر المريض'), 'error'); }
    if (!chosen.size) return toast(tr('Choose at least one test', 'اختر فحصاً واحداً على الأقل'), 'error');
    const tests = active().filter((t) => chosen.has(t.id));
    try {
      const smp = await api.post('/api/lis/samples', {
        labPatientId: pid, specimen: f.specimen.value, priority: f.priority.value, location: f.location.value.trim() || null, status: f.status.value,
        tests: tests.map((t) => t.id), panels: [...new Set(tests.map((t) => (t.group || '').trim()))], notes: f.notes.value.trim() || null, orderIds: L.params.orderIds || [],
      });
      toast(tr(`Sample ${smp.sampleId} created`, `أُنشئت العينة ${smp.sampleId}`), 'success');
      chosen.clear(); f.notes.value = ''; L.params.orderIds = [];
      labelFor = smp;
      drawChecklist(); counter();
      await loadSamples();
      L.refreshSummary();
    } catch (e) { toast(e.message, 'error'); }
  }

  function drawForm() {
    put(f.patient, h('option', { value: '' }, patients == null ? '…' : tr('-- Choose a registered patient --', '-- اختر مريضاً مسجلاً --')),
      (patients || []).map((p) => h('option', { value: p.id }, `${p.code} — ${p.nameEn}${p.nameAr ? ` (${p.nameAr})` : ''}`)));
    if (L.params.patient) f.patient.value = String(L.params.patient);
    const tf = input(testFilter, { type: 'search', placeholder: tr('Filter tests by code, name or department…', 'تصفية الفحوص بالرمز أو الاسم أو القسم...') });
    tf.addEventListener('input', () => { testFilter = tf.value; drawChecklist(); });
    put(formHost, card(tr('Create laboratory order & register sample', 'إنشاء طلب مختبر وتسجيل عينة'), {
      sub: tr('Patient, specimen container, priority and the tests ordered', 'المريض ونوع العينة والأولوية والفحوص المطلوبة'),
    },
    h('div.lis-form',
      field(tr('Registered patient', 'المريض المسجل'), f.patient, { req: true, wide: true }),
      field(tr('Specimen type', 'نوع العينة'), f.specimen, { req: true }),
      field(tr('Sample priority', 'أولوية العينة'), f.priority, { req: true }),
      field(tr('Collection location', 'مكان السحب'), f.location),
      field(tr('Initial sample status', 'الحالة الأولية للعينة'), f.status),
      h('div.lis-field.wide', h('span.lis-field-row', h('span', tr('Panels / tests to order *', 'المجموعات / الفحوص المطلوبة *')), count), presets, tf, checklist),
      field(tr('Sample / phlebotomy notes', 'ملاحظات العينة / السحب'), f.notes, { wide: true })),
    L.params.orderIds?.length ? h('div.lis-ok', tr(`Answers ${L.params.orderIds.length} hospital order(s)`, `يجيب على ${L.params.orderIds.length} طلب من المستشفى`)) : null,
    h('button.lis-btn.indigo.full', { type: 'button', onclick: create }, tr('Generate sample barcode & dispatch order', 'توليد باركود العينة وإرسال الطلب'))));
    drawChecklist(); counter();
  }

  async function reject(smp) {
    const sel = select(REJECT_REASONS.map(([en, ar]) => [en, tr(en, `${ar} (${en})`)]), REJECT_REASONS[0][0]);
    const ok = await dialog({
      title: tr(`Reject sample ${smp.sampleId} & request recollection`, `رفض العينة ${smp.sampleId} وطلب إعادة السحب`),
      content: () => h('div', { style: { width: '440px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '10px' } },
        h('p.muted', tr('Choose the pre-analytical rejection reason for the quality register:', 'اختر سبب الرفض قبل التحليل لتسجيله في سجل الجودة:')), sel),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Confirm rejection', 'تأكيد الرفض'), { onClick: () => close(true) })],
    });
    if (!ok) return;
    try { await api.post(`/api/lis/samples/${smp.id}/status`, { status: 'Rejected', reason: sel.value }); toast(tr(`Rejected: ${sel.value}`, `رُفضت العينة: ${sel.value}`), 'warning'); loadSamples(); L.refreshSummary(); } catch (e) { toast(e.message, 'error'); }
  }
  async function setStatus(smp, st) {
    try { await api.post(`/api/lis/samples/${smp.id}/status`, { status: st }); toast(tr(`${smp.sampleId}: ${statusLabel(st)}`, `${smp.sampleId}: ${statusLabel(st)}`), 'success'); loadSamples(); L.refreshSummary(); } catch (e) { toast(e.message, 'error'); }
  }

  function drawList() {
    const fsel = select([['', tr('All statuses', 'كل الحالات')], ...STATUSES.map((x) => [x, statusLabel(x)])], filter);
    fsel.onchange = () => { filter = fsel.value; loadSamples(); };
    const next = { Ordered: 'Collected', Collected: 'Received', Received: 'Accepted', Completed: 'Stored' };
    put(listHost, card(tr('Sample chain of custody, status & rejection', 'تتبع العينات وحالتها والرفض'), {
      sub: tr('Ordered → Collected → Received → Accepted / Rejected → Processing → Completed → Stored', 'مطلوبة ← سُحبت ← استُلمت ← مقبولة / مرفوضة ← قيد التحليل ← مكتملة ← محفوظة'),
    }, h('div.lis-toolbar', fsel),
    samples == null ? spinner() : table(
      [tr('Sample ID & barcode', 'العينة والباركود'), tr('Patient', 'المريض'), tr('Specimen & priority', 'العينة والأولوية'), tr('Status', 'الحالة'), tr('Workflow actions', 'إجراءات')],
      samples.map((x) => ({
        cls: x.status === 'Rejected' ? 'lis-row-red' : '',
        title: x.rejectReason || null,
        cells: [
          h('div', h('b.lis-mono', { dir: 'ltr' }, x.sampleId || '—'), h('div.lis-sub.lis-mono', { dir: 'ltr' }, x.barcode || '')),
          h('div', h('b', x.patientName), h('div.lis-sub', tr(`${sampleTests(x, L.tests).length} tests`, `${sampleTests(x, L.tests).length} فحص`))),
          h('div', x.specimen ? specimenLabel(x.specimen) : '—', h(`div.lis-sub.${x.priority === 'STAT' ? 'red' : x.priority === 'Urgent' ? 'amber' : 'blue'}`, priorityLabel(x.priority))),
          h('div', statusBadge(x.status), x.rejectReason ? h('div.lis-sub.red', x.rejectReason) : null),
          h('div.lis-row-acts.col',
            h('button.lis-mini', { type: 'button', onclick: () => { labelFor = x; drawLabel(); labelHost.scrollIntoView({ behavior: 'smooth', block: 'center' }); } }, tr('Barcode', 'الباركود')),
            x.status !== 'Rejected' ? h('button.lis-mini.blue.solid', { type: 'button', onclick: () => L.go('ws', { sample: x.id }) }, tr('Enter results', 'إدخال النتائج')) : null,
            next[x.status] ? h('button.lis-mini', { type: 'button', onclick: () => setStatus(x, next[x.status]) }, `→ ${statusLabel(next[x.status])}`) : null,
            !['Rejected', 'Completed', 'Stored'].includes(x.status) && !x.legacy ? h('button.lis-mini.red', { type: 'button', onclick: () => reject(x) }, tr('Reject', 'رفض')) : null),
        ],
      })), { empty: tr('No samples', 'لا توجد عينات') })));
  }

  function drawLabel() {
    const x = labelFor || samples?.[0];
    const args = x ? { sampleId: x.sampleId || '', patientName: x.patientName, pid: x.patientCode || x.pid || '', day: x.day, tests: [x.specimen, priorityLabel(x.priority)].filter(Boolean).join(' · ') } : null;
    put(labelHost, card(tr('Specimen tube barcode label', 'ملصق باركود أنبوب العينة'), {
      sub: tr('Click "Barcode" on any sample to preview and print its 50 × 25 mm tube label', 'اضغط "الباركود" على أي عينة لمعاينة ملصق الأنبوب 50 × 25 مم وطباعته'),
    }, h('div.lis-label-row',
      args ? h('div.lis-label-prev', previewOf(labLabelPage(args), 260)) : h('div.lis-sub', '—'),
      h('button.lis-btn.dark', { type: 'button', disabled: !args, onclick: () => args && printLabLabel(args) }, tr('Print tube label', 'طباعة ملصق الأنبوب')))));
  }

  async function loadSamples() {
    try { samples = await api.get('/api/lis/samples', { status: filter || null, limit: '300' }); } catch (e) { samples = []; toast(e.message, 'error'); }
    drawList(); drawLabel();
  }

  api.get('/api/lis/patients').then((p) => { patients = p; drawForm(); }).catch(() => { patients = []; drawForm(); });
  drawForm(); drawList(); drawLabel();
  loadSamples();
  return h('div.lis-grid2', formHost, h('div.lis-stack', listHost, labelHost));
}
