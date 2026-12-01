// The result-entry workstation: pick a sample, see the patient banner, and
// type each ordered test in the LIS table (code / department, name EN /
// AR, result, unit, matched range, flag, formula, stage, previous). Worked
// out tests fill themselves; critical values are logged when saved.
import { api } from '../../api.js';
import { h, put, toast, spinner, icon } from '../../ui.js';
import { department, labCalculated, isCritical, byDept } from '../../lab_model.js';
import { patientReports, previousValues, deltaPercent, openTrend } from '../lab_trend.js';
import { printLabLabel } from '../../print/lab_label.js';
import { tr, card, select, statusBadge, stageBadge, priorityBadge, flagPill, deptLabel, sampleTests, resultFlag, rangeText, critLimits, nameAr, criticalsOf, ageText, specimenLabel, when, emptyIcon } from './common.js';

export function page(L) {
  let samples = null;
  let smp = null;
  let values = {};
  let dept = '';
  let previous = {};
  let busy = false;
  const host = h('div.lis-stack', spinner());
  const notes = h('textarea.box', { rows: 3, placeholder: tr('Technician comment (sample quality, repeats…)', 'ملاحظة الفني (جودة العينة، الإعادة...)') });
  const interp = h('textarea.box', { rows: 3, placeholder: tr('Clinical interpretation printed on the report', 'التفسير السريري المطبوع في التقرير') });

  const stageOf = (t) => smp?.stages?.[t.id]?.stage || (values[t.id] ? 'draft' : null);
  const released = (t) => stageOf(t) === 'released';

  function recalc() {
    const byCode = {};
    const units = {};
    for (const t of L.tests) { if (t.code) { units[t.code] = t.unit || ''; if (values[t.id] != null && String(values[t.id]).trim()) byCode[t.code] = values[t.id]; } }
    const ageN = Number(String(smp.age || '').replace(',', '.'));
    const calc = labCalculated(byCode, { sex: smp.gender, ageYears: smp.ageUnit === 'Years' && !Number.isNaN(ageN) ? ageN : null, units });
    for (const t of sampleTests(smp, L.tests)) {
      const v = t.code ? calc[t.code] : null;
      if (v != null && values[t.id] !== v && !released(t)) {
        values[t.id] = v;
        const inp = host.querySelector(`[data-test="${t.id}"]`);
        if (inp && inp.value !== v) inp.value = v;
      }
    }
    for (const t of sampleTests(smp, L.tests)) {
      const cell = host.querySelector(`[data-flag="${t.id}"]`);
      if (cell) put(cell, flagPill(resultFlag(t, values[t.id], smp.gender)));
    }
    drawCounters();
  }

  const counterHost = h('div');
  function drawCounters() {
    const flags = sampleTests(smp, L.tests).map((t) => resultFlag(t, values[t.id], smp.gender)).filter(Boolean);
    const n = (k) => flags.filter((f) => (k === 'C' ? isCritical(f) : f === k)).length;
    put(counterHost, h('div.lis-counters',
      h('span.lis-badge.sky', tr(`Low (L): ${n('L')}`, `منخفض (L): ${n('L')}`)), h('span.lis-badge.green', tr(`Normal: ${n('N')}`, `طبيعي: ${n('N')}`)),
      h('span.lis-badge.amber', tr(`High (H): ${n('H') + n('A')}`, `مرتفع (H): ${n('H') + n('A')}`)), h('span.lis-badge.red', tr(`Critical: ${n('C')}`, `حرج: ${n('C')}`))));
  }

  async function open(id) {
    smp = null; draw();
    try { smp = await api.get(`/api/lis/samples/${id}`); } catch (e) { toast(e.message, 'error'); return; }
    values = { ...smp.results };
    notes.value = smp.notes || '';
    interp.value = smp.interpretation || '';
    previous = {};
    draw();
    try {
      const reps = await patientReports({ pid: smp.pid, name: smp.patientName });
      previous = previousValues(reps.filter((x) => x.id !== smp.id), smp.id);
      if (smp?.id === id) draw();
    } catch { /* none */ }
  }

  async function save(stage) {
    if (busy || !smp) return;
    busy = true; draw();
    try {
      const out = Object.fromEntries(sampleTests(smp, L.tests).map((t) => [t.id, String(values[t.id] ?? '').trim()]));
      smp = await api.put(`/api/lis/samples/${smp.id}/results`, {
        results: out, stage, notes: notes.value.trim(), interpretation: interp.value.trim(), criticals: criticalsOf(smp, L.tests, out),
      });
      values = { ...smp.results };
      toast(stage === 'review' ? tr('Submitted for technical review', 'أُرسلت النتائج للمراجعة الفنية') : tr('Draft saved', 'حُفظت المسودة'), 'success');
      L.refreshSummary();
      refreshList();
    } catch (e) { toast(e.message, 'error'); }
    busy = false; draw();
  }

  async function addTest(id) {
    if (!id) return;
    smp = { ...smp, tests: [...new Set([...(smp.tests || []), Number(id)])] };
    draw();
  }

  function row(t) {
    const rel = released(t);
    let control;
    if (t.options?.length) {
      control = h('select.box', { dataset: { test: t.id }, disabled: rel }, h('option', { value: '' }, '—'), t.options.map((o) => h('option', { value: o }, o)));
      control.value = values[t.id] || '';
      control.onchange = () => { values[t.id] = control.value; recalc(); };
    } else {
      control = h('input.box', { type: 'text', dir: 'ltr', value: values[t.id] || '', readOnly: rel, dataset: { test: t.id }, placeholder: t.calculated ? tr('Auto-calculated', 'يُحسب تلقائياً') : tr('Enter value…', 'أدخل القيمة...'), class: t.calculated ? 'calc' : '' });
      control.addEventListener('input', () => { values[t.id] = control.value; recalc(); });
    }
    const p = previous[t.id];
    const d = p ? deltaPercent(values[t.id], p.value) : null;
    const st = smp.stages?.[t.id];
    return h(`tr${t.calculated ? '.calc' : ''}${rel ? '.locked' : ''}`,
      h('td', h('b.lab-code', { dir: 'ltr' }, (t.code || '—').toUpperCase()), h('div.lab-sub', deptLabel(department(t)))),
      h('td', h('b', { dir: 'auto' }, t.name), nameAr(t) && nameAr(t) !== t.name ? h('div.lab-sub', { dir: 'rtl' }, nameAr(t)) : null),
      h('td.lab-entry', control),
      h('td.lab-unit', { dir: 'ltr' }, t.unit || ''),
      h('td', h('span', { dir: 'ltr' }, rangeText(t, smp.gender)), h('span.lab-sub', ` (${({ Male: tr('Adult M', 'رجال'), Female: tr('Adult F', 'نساء'), Child: tr('Child', 'أطفال') })[smp.gender] || ''})`)),
      h('td', { dataset: { flag: t.id } }, flagPill(resultFlag(t, values[t.id], smp.gender))),
      h('td.lab-formula', t.calculated ? h('div.lab-formula-text', tr('Worked out from the others', 'يُحسب من النتائج الأخرى')) : h('span.muted', tr('Direct analytical', 'قياس مباشر')),
        critLimits(t) ? h('div.lab-sub', `${tr('Critical', 'حرجة')} ⁦${critLimits(t)}⁩`) : null,
        st?.note ? h('div.lab-sub.amber', st.note) : null),
      h('td', stageOf(t) ? stageBadge(stageOf(t)) : h('span.faint', '—')),
      h('td', p ? h('span.lab-prev', { title: p.day, class: d != null && Math.abs(d) >= 50 ? 'big' : '' }, `${p.value}${d != null && Math.abs(d) >= 50 ? ' ⚠' : ''}`) : h('span.faint', '—')));
  }

  function draw() {
    const pick = select([['', samples == null ? '…' : tr('-- Choose a sample --', '-- اختر العينة --')],
      ...(samples || []).map((x) => [String(x.id), `${x.sampleId || x.id} — ${x.patientName} · ${x.status}`])], smp ? String(smp.id) : '');
    pick.onchange = () => pick.value && open(Number(pick.value));
    const deptSel = select([['', tr('All departments', 'كل الأقسام')], ...['Hematology', 'Hormones', 'Chemistry'].map((d) => [d, deptLabel(d)])], dept);
    deptSel.onchange = () => { dept = deptSel.value; draw(); };
    const top = card(tr('Result entry workstation', 'محطة إدخال النتائج'), { sub: tr('Choose a sample, or scan its barcode in the menu', 'اختر عينة أو امسح الباركود من القائمة') },
      h('div.lis-toolbar', pick, deptSel));
    if (!smp) return put(host, top, samples && !samples.length ? emptyIcon('science_outlined', tr('No open samples. Create one in Samples & barcodes.', 'لا توجد عينات مفتوحة. أنشئ عينة من صفحة العينات والباركود.')) : samples ? emptyIcon('science_outlined', tr('Choose a sample to enter its results', 'اختر عينة لإدخال نتائجها')) : spinner());
    const list = sampleTests(smp, L.tests).filter((t) => !dept || department(t) === dept);
    const notOrdered = byDept(L.tests).filter((t) => t.active && !sampleTests(smp, L.tests).includes(t));
    const add = select([['', tr('+ Add a test to this sample', '+ إضافة فحص لهذه العينة')], ...notOrdered.map((t) => [String(t.id), `${(t.code || '').toUpperCase()} — ${t.name}`])], '');
    add.onchange = () => addTest(add.value);
    const banner = h('div.lab-banner',
      h('div.lab-banner-cell', h('div.lab-banner-label', tr('Patient name', 'اسم المريض')), h('div.lab-banner-value', smp.patientName), smp.nameAr ? h('div.lab-banner-label', { dir: 'rtl' }, smp.nameAr) : null),
      h('div.lab-banner-cell', h('div.lab-banner-label', tr('Age / sex', 'العمر / الجنس')), h('div.lab-banner-value', [ageText(smp), ({ Male: tr('Male', 'ذكر'), Female: tr('Female', 'أنثى'), Child: tr('Child', 'طفل') })[smp.gender]].filter(Boolean).join(' / '))),
      h('div.lab-banner-cell', h('div.lab-banner-label', tr('Sample', 'العينة')), h('div.lab-banner-value.link', { dir: 'ltr' }, smp.sampleId || '—'), h('div.lab-banner-label', { dir: 'ltr' }, smp.barcode || '')),
      h('div.lab-banner-cell', h('div.lab-banner-label', tr('Specimen', 'نوع العينة')), h('div.lab-banner-value', smp.specimen ? specimenLabel(smp.specimen) : '—')),
      h('div.lab-banner-cell', h('div.lab-banner-label', tr('Referring clinician', 'الطبيب المحيل')), h('div.lab-banner-value', smp.doctor || '—')),
      h('span', { style: { flex: 1 } }),
      h('div', { style: { display: 'flex', gap: '6px', flexWrap: 'wrap' } }, priorityBadge(smp.priority), statusBadge(smp.status)));
    put(host, top, banner,
      smp.status === 'Rejected' ? h('div.lis-warn', icon('block_rounded', 16), tr(`Rejected: ${smp.rejectReason || ''}`, `مرفوضة: ${smp.rejectReason || ''}`)) : null,
      card(tr('Results', 'النتائج'), { actions: [counterHost] },
        h('div.lis-toolbar', add, h('span.lis-sub', tr(`Collected ${when(smp.collectedAt)} · received ${when(smp.receivedAt)}`, `السحب ${when(smp.collectedAt)} · الاستلام ${when(smp.receivedAt)}`))),
        h('div.lab-table-wrap', h('table.lab-table',
          h('thead', h('tr', [tr('Dept / code', 'القسم / الرمز'), tr('Test name (EN / AR)', 'اسم الفحص'), tr('Result entry', 'إدخال النتيجة'), tr('Unit', 'الوحدة'), tr('Matched reference interval', 'المدى المرجعي المطابق'), tr('Flag', 'العلامة'), tr('Formula / note', 'المعادلة / ملاحظة'), tr('Stage', 'المرحلة'), tr('Previous', 'السابق')].map((x) => h('th', x)))),
          h('tbody', list.length ? list.map(row) : h('tr', h('td', { colSpan: 9, style: { textAlign: 'center', padding: '20px' } }, tr('No tests in this department', 'لا توجد فحوص في هذا القسم'))))))),
      h('div.lis-grid2',
        card(tr('Technician comment', 'ملاحظة الفني'), null, notes),
        card(tr('Clinical interpretation', 'التفسير السريري'), null, interp)),
      h('div.lis-actionbar',
        h('button.lis-btn.slate', { type: 'button', disabled: busy || smp.status === 'Rejected', onclick: () => save('draft') }, icon('save_outlined', 18), tr('Save draft', 'حفظ كمسودة')),
        h('button.lis-btn.violet', { type: 'button', disabled: busy || smp.status === 'Rejected', onclick: () => save('review') }, icon('send_rounded', 18), tr('Submit for technical review', 'إرسال للمراجعة الفنية')),
        h('button.lis-btn.green', { type: 'button', onclick: () => L.go('verify', { sample: smp.id }) }, icon('fact_check_outlined', 18), tr('Open in verification', 'فتح في التحقق')),
        h('button.lis-btn.dark', { type: 'button', onclick: () => L.go('a4', { sample: smp.id }) }, icon('print_outlined', 18), tr('A4 report', 'تقرير A4')),
        h('button.lis-btn.outline', { type: 'button', onclick: () => printLabLabel({ sampleId: smp.sampleId || '', patientName: smp.patientName, pid: smp.patientCode || smp.pid || '', day: smp.day, tests: smp.specimen || '' }) }, icon('label_outline', 18), tr('Tube label', 'ملصق الأنبوب')),
        h('button.lis-btn.outline', { type: 'button', onclick: () => openTrend({ pid: smp.pid, name: smp.patientName, gender: smp.gender, tests: L.tests }) }, icon('timeline_outlined', 18), tr('Trends', 'المنحنيات'))));
    drawCounters();
  }

  async function refreshList() {
    try {
      const all = await api.get('/api/lis/samples', { limit: '300' });
      samples = all.filter((x) => !x.legacy && !['Rejected', 'Stored'].includes(x.status));
    } catch { samples = samples || []; }
    if (!smp) draw();
  }

  draw();
  refreshList().then(() => { if (L.params.sample) open(L.params.sample); });
  return host;
}
