// "Microbiology culture & susceptibility (AST) workstation": the culture's
// stage, organism, colony count, standard and morphology, the antibiotic
// panel (MIC / method / S I R), the institution's cumulative antibiogram,
// and a printed culture report.
import { api } from '../../api.js';
import { h, put, toast, spinner } from '../../ui.js';
import { printPages, page as printPage, PAPER } from '../../print/engine.js';
import { hospitalName } from '../../state.js';
import { tr, card, table, field, input, select, when } from './common.js';

const STAGES = ['1. Specimen received', '2. Gram stain', '3. Plated / inoculated', '4. Incubating (18–24 h)', '5. Growth checked', '6. Colony count', '7. Organism identified', '8. AST susceptibility tested', '9. Reviewed', '10. Final report released'];
const STANDARDS = ['CLSI M100-Ed34 (2024)', 'EUCAST v14.0 (2024)'];
const METHODS = ['VITEK-2 MIC', 'Kirby-Bauer disk', 'E-test', 'Broth microdilution'];
const COMMON = ['Amikacin', 'Ampicillin', 'Amoxicillin-clavulanate', 'Ceftriaxone', 'Ciprofloxacin', 'Gentamicin', 'Meropenem', 'Nitrofurantoin', 'Trimethoprim-sulfamethoxazole', 'Vancomycin'];

export function page(L) {
  let samples = null;
  let cultures = [];
  let cur = null;
  let abx = [];
  const host = h('div.lis-grid2');
  const f = {
    stage: select(STAGES.map((x) => [x, x]), STAGES[0]),
    organism: input('', { placeholder: 'Escherichia coli', dir: 'ltr' }),
    colonyCount: input('', { placeholder: '> 100,000 CFU/mL', dir: 'ltr' }),
    standard: select(STANDARDS.map((x) => [x, x]), STANDARDS[0]),
    morphology: input('', { placeholder: tr('Lactose-fermenting colonies on MacConkey; Gram-negative bacilli…', 'مستعمرات مخمرة للاكتوز على MacConkey؛ عصيات سالبة لغرام...'), dir: 'ltr' }),
  };
  const sampleSel = h('select.box');

  function openSample(id) {
    cur = (samples || []).find((x) => String(x.id) === String(id)) || null;
    const c = cultures.find((x) => String(x.sampleDbId) === String(id));
    f.stage.value = c?.stage || STAGES[0];
    f.organism.value = c?.organism || '';
    f.colonyCount.value = c?.colonyCount || '';
    f.standard.value = c?.standard || STANDARDS[0];
    f.morphology.value = c?.morphology || '';
    abx = (c?.antibiotics || []).map((a) => ({ ...a }));
    if (!abx.length) abx = [{ agent: '', mic: '', method: METHODS[0], call: '' }];
    draw();
  }

  async function save() {
    if (!cur) return toast(tr('Choose the culture specimen', 'اختر عينة الزرع'), 'error');
    try {
      await api.put(`/api/lis/cultures/${cur.id}`, { stage: f.stage.value, organism: f.organism.value, colonyCount: f.colonyCount.value, standard: f.standard.value, morphology: f.morphology.value, antibiotics: abx.filter((a) => a.agent.trim()) });
      toast(tr('Culture & antibiogram saved', 'حُفظ الزرع والحساسية'), 'success');
      cultures = await api.get('/api/lis/cultures');
      draw();
    } catch (e) { toast(e.message, 'error'); }
  }

  function printCulture(c) {
    const callText = { S: tr('Susceptible', 'حساس'), I: tr('Intermediate', 'متوسط'), R: tr('Resistant', 'مقاوم') };
    const pg = printPage({
      size: PAPER.a4, margin: 16,
      children: h('div', { style: { fontSize: '11pt' } },
        h('div', { style: { borderBottom: '2px solid #0C4A6E', paddingBottom: '4mm', marginBottom: '6mm' } },
          h('div', { style: { fontSize: '16pt', fontWeight: 800, color: '#0C4A6E' } }, L.a4.raw?.labName || hospitalName()),
          h('div', { style: { fontWeight: 700 } }, tr('Culture & antimicrobial susceptibility report', 'تقرير الزرع الجرثومي وفحص الحساسية'))),
        h('table', { style: { width: '100%', borderCollapse: 'collapse', marginBottom: '6mm' } }, h('tbody',
          [[tr('Patient', 'المريض'), c.patientName], [tr('Sample', 'العينة'), c.sampleId], [tr('Specimen', 'نوع العينة'), c.specimen || ''], [tr('Organism', 'الجرثومة'), c.organism || tr('No growth', 'لا يوجد نمو')],
            [tr('Colony count', 'عدد المستعمرات'), c.colonyCount || ''], [tr('Stage', 'المرحلة'), c.stage || ''], [tr('Standard', 'المعيار'), c.standard || ''], [tr('Morphology', 'الشكل'), c.morphology || '']]
            .map(([k, v]) => h('tr', h('td', { style: { padding: '1.5mm', fontWeight: 700, width: '35%', borderBottom: '0.2mm solid #E2E8F0' } }, k), h('td', { style: { padding: '1.5mm', borderBottom: '0.2mm solid #E2E8F0' } }, v))))),
        h('table', { style: { width: '100%', borderCollapse: 'collapse' } },
          h('thead', h('tr', [tr('Antibiotic', 'المضاد الحيوي'), 'MIC (µg/mL)', tr('Method', 'الطريقة'), tr('Interpretation', 'التفسير')].map((x) => h('th', { style: { background: '#0C4A6E', color: '#fff', padding: '2mm', textAlign: 'start' } }, x)))),
          h('tbody', (c.antibiotics || []).map((a) => h('tr', h('td', { style: { padding: '1.8mm', borderBottom: '0.2mm solid #E2E8F0' } }, a.agent), h('td', { style: { padding: '1.8mm', borderBottom: '0.2mm solid #E2E8F0' } }, a.mic),
            h('td', { style: { padding: '1.8mm', borderBottom: '0.2mm solid #E2E8F0' } }, a.method), h('td', { style: { padding: '1.8mm', fontWeight: 800, borderBottom: '0.2mm solid #E2E8F0', color: a.call === 'R' ? '#B91C1C' : a.call === 'I' ? '#B45309' : '#047857' } }, a.call ? `${a.call} — ${callText[a.call]}` : ''))))),
        h('div', { style: { marginTop: '8mm', fontSize: '9pt', color: '#64748B' } }, tr('Susceptibility results guide therapy; the treating physician decides the treatment.', 'نتائج الحساسية للإرشاد فقط، والطبيب المعالج يقرر العلاج.'))),
    });
    printPages([pg], { size: PAPER.a4, title: `culture-${c.sampleId}` });
  }

  function antibiogram() {
    const orgs = new Map();
    const agents = new Set();
    for (const c of cultures) {
      if (!c.organism) continue;
      const o = c.organism.trim();
      if (!orgs.has(o)) orgs.set(o, { n: 0, by: new Map() });
      const rec = orgs.get(o);
      rec.n++;
      for (const a of c.antibiotics || []) {
        if (!a.call) continue;
        agents.add(a.agent);
        const x = rec.by.get(a.agent) || { s: 0, t: 0 };
        x.t++; if (a.call === 'S') x.s++;
        rec.by.set(a.agent, x);
      }
    }
    const ag = [...agents].sort().slice(0, 8);
    return table([tr('Organism', 'الجرثومة'), tr('Isolates', 'العزلات'), ...ag], [...orgs.entries()].map(([o, rec]) => [
      h('i', h('b', o)), String(rec.n),
      ...ag.map((a) => { const x = rec.by.get(a); if (!x) return '—'; const p = Math.round((x.s / x.t) * 100); return h(`b.${p >= 90 ? 'green' : p >= 70 ? 'amber' : 'red'}-text`, `${p}%`); }),
    ]), { empty: tr('No identified organisms yet', 'لا توجد جراثيم مشخصة بعد') });
  }

  function draw() {
    put(sampleSel, h('option', { value: '' }, samples == null ? '…' : tr('-- Choose the culture specimen --', '-- اختر عينة الزرع --')),
      (samples || []).map((x) => h('option', { value: x.id }, `${x.sampleId} — ${x.patientName}${x.specimen ? ` · ${x.specimen}` : ''}`)));
    sampleSel.value = cur ? String(cur.id) : '';
    sampleSel.onchange = () => openSample(sampleSel.value);
    const rows = abx.map((a, i) => {
      const agent = input(a.agent, { list: 'lis-abx', dir: 'ltr' }); agent.oninput = () => { a.agent = agent.value; };
      const mic = input(a.mic, { dir: 'ltr', placeholder: '<= 16' }); mic.oninput = () => { a.mic = mic.value; };
      const meth = select(METHODS.map((x) => [x, x]), a.method || METHODS[0]); meth.onchange = () => { a.method = meth.value; };
      const call = select([['', '—'], ['S', tr('S (susceptible)', 'S (حساس)')], ['I', tr('I (intermediate)', 'I (متوسط)')], ['R', tr('R (resistant)', 'R (مقاوم)')]], a.call || '');
      call.onchange = () => { a.call = call.value; call.className = `box call-${call.value}`; };
      call.className = `box call-${a.call || ''}`;
      return [agent, mic, meth, call, h('button.lis-mini.red', { type: 'button', onclick: () => { abx.splice(i, 1); draw(); } }, '×')];
    });
    put(host,
      card(tr('Microbiology culture & susceptibility (AST) workstation', 'محطة الزرع الجرثومي وفحص الحساسية'), { sub: tr('10-stage culture workflow, CLSI / EUCAST breakpoints', 'مسار زرع من 10 مراحل ومعايير CLSI / EUCAST') },
        h('datalist', { id: 'lis-abx' }, COMMON.map((x) => h('option', { value: x }))),
        h('div.lis-form',
          field(tr('Culture specimen / sample', 'عينة الزرع'), sampleSel), field(tr('Culture workflow stage', 'مرحلة الزرع'), f.stage),
          field(tr('Isolated organism', 'الجرثومة المعزولة'), f.organism), field(tr('Colony count & growth', 'عدد المستعمرات والنمو'), f.colonyCount),
          field(tr('Interpretation standard', 'معيار التفسير'), f.standard), field(tr('Gram stain / colony morphology', 'صبغة غرام / شكل المستعمرات'), f.morphology, { wide: true })),
        h('div.lis-field-row', h('b', tr('Antibiotic susceptibility panel (MIC & S / I / R)', 'لوحة الحساسية للمضادات (MIC و S / I / R)')),
          h('button.lis-mini.green', { type: 'button', onclick: () => { abx.push({ agent: '', mic: '', method: METHODS[0], call: '' }); draw(); } }, tr('+ Add antibiotic', '+ إضافة مضاد'))),
        table([tr('Antibiotic agent', 'المضاد الحيوي'), 'MIC (µg/mL)', tr('Method', 'الطريقة'), tr('Call (S/I/R)', 'التفسير'), ''], rows),
        h('button.lis-btn.green.full', { type: 'button', onclick: save }, tr('Save culture & antibiogram record', 'حفظ سجل الزرع والحساسية'))),
      card(tr('Cumulative institutional antibiogram (% susceptible)', 'المضاد الحيوي التراكمي للمؤسسة (% الحساسية)'), { sub: tr('From the cultures saved here; observational only, no automated prescribing', 'من سجلات الزرع المحفوظة؛ للملاحظة فقط دون وصف آلي') },
        antibiogram(),
        h('div.lis-sec-title', tr('Active microbiology cultures', 'سجلات الزرع')),
        cultures.length ? h('div.lis-list', cultures.slice(0, 20).map((c) => h('div.lis-list-item',
          h('div', h('b', `${c.sampleId} — `, h('i', c.organism || tr('no organism yet', 'لم تُشخص بعد')), c.colonyCount ? ` (${c.colonyCount})` : ''), h('div.lis-sub', `${c.stage || ''} · ${c.standard || ''} · ${when(c.updatedAt)}`)),
          h('div.lis-row-acts', h('button.lis-mini', { type: 'button', onclick: () => openSample(c.sampleDbId) }, tr('Open', 'فتح')),
            h('button.lis-mini.green.solid', { type: 'button', onclick: () => printCulture(c) }, tr('Print culture report', 'طباعة تقرير الزرع')))))) : h('div.lis-sub', tr('No culture records yet', 'لا توجد سجلات زرع بعد'))));
  }

  (async () => {
    try {
      const [s, c] = await Promise.all([api.get('/api/lis/samples', { limit: '300' }), api.get('/api/lis/cultures')]);
      samples = s.filter((x) => !x.legacy && x.status !== 'Rejected');
      cultures = c;
    } catch (e) { samples = []; toast(e.message, 'error'); }
    if (L.params.sample) openSample(L.params.sample); else { abx = [{ agent: '', mic: '', method: METHODS[0], call: '' }]; draw(); }
  })();
  put(host, spinner());
  return host;
}
