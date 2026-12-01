// The lab program (app/lib/screens/lab_program_screen.dart): five pages in
// the dark band — the workstation (patient & sample, panels, results with
// flags and worked-out values, remarks), the A4 report, the test catalog,
// the archive and the A4 settings.
import { api } from '../api.js';
import { s } from '../i18n.js';
import { h, icon, iconButton, button, dialog, field, toast, fab, emptyState, spinner, confirmDialog } from '../ui.js';
import { sectionCard } from './patient_detail.js';
import { dashTag } from '../dash.js';
import { actionBar, bigButton, chip, today } from '../kit.js';
import { LAB_DEPARTMENTS, department, byDept, rangeFor, labProfileOf, labCalculated, labSettings, labRange, labReportRows, labFlagFull, labCriticalOf, isCritical, labStandardOf } from '../lab_model.js';
import { LAB_STANDARD } from '../lab_std.js';
import { isArabic } from '../i18n.js';
import { state } from '../state.js';
import { labDashboard } from './lab_dash.js';
import { openTrend, patientReports, previousValues, deltaPercent } from './lab_trend.js';
import { printLabLabel } from '../print/lab_label.js';
import { pickPatient } from '../lab_dialogs.js';
import { labA4Content, printLabA4 } from '../print/lab.js';
import { downloadCsv } from '../csv.js';

const tr = (en, ar) => (isArabic() ? ar : en);
/** "Critical ≤2.8 / ≥6.2", the numbers isolated so they read left to right in Arabic too. */
const critText = (c) => `${tr('Critical', 'حرجة')} \u2066${[c.low != null ? `≤${c.low}` : null, c.high != null ? `≥${c.high}` : null].filter(Boolean).join(' / ')}\u2069`;
// Pages: 0 workstation, 1 A4, 2 catalog, 3 archive, 4 A4 settings, 5 dashboard.
const DASHBOARD = 5;

const newSampleId = () => {
  const n = new Date();
  return `LAB-${String(n.getFullYear() % 100).padStart(2, '0')}${String(n.getMonth() + 1).padStart(2, '0')}-${1000 + Math.floor(Math.random() * 9000)}`;
};

export async function render(el, ctx) {
  let page = ctx.params?.page ?? DASHBOARD;
  let tests = null;
  let settings = labSettings({});
  let requests = [];
  let loadError = null;

  // The report being typed.
  const r = { id: null, pid: null, name: '', sample: newSampleId(), age: '', doctor: '', phone: '', notes: '', day: today(), ageUnit: 'Years', gender: 'Male' };
  const panels = new Set();
  let values = {};
  let answering = [];
  let includeEmpty = false;
  let busy = false;
  let error = null;
  let dept = null;
  let panelFilter = '';
  // The patient's earlier results (delta check): {testId: {value, day}}.
  let previous = {};
  let nameTimer;
  let historyFor = null;
  async function loadHistory() {
    const key = `${r.pid || ''}|${r.pid ? '' : r.name.trim()}`;
    if (!r.pid && !r.name.trim()) { previous = {}; historyFor = null; return; }
    if (key === historyFor) return;
    historyFor = key;
    try {
      const reps = await patientReports({ pid: r.pid, name: r.name.trim() });
      if (historyFor !== key) return;
      previous = previousValues(reps.filter((x) => r.id == null || x.id !== r.id), r.id);
    } catch { previous = {}; }
    if (page === 0) draw();
  }

  const host = h('div');
  if (ctx.layer) el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.labTests)));
  el.append(host);

  async function load() {
    try {
      tests = await api.get('/api/lab/tests', { includeInactive: 'true' });
      try { settings = labSettings(await api.get('/api/lab/settings')); } catch { /* defaults */ }
      try { requests = await api.all('/api/lab/orders', { status: 'ordered' }); } catch { /* keep */ }
      includeEmpty = settings.includeEmpty;
      loadError = null;
    } catch (e) { loadError = e.message; }
    draw();
  }

  const groupName = (t) => (t.group || '').trim();
  const groups = () => {
    const out = new Map();
    for (const t of byDept(tests || [])) if (t.active) { if (!out.has(groupName(t))) out.set(groupName(t), []); out.get(groupName(t)).push(t); }
    return out;
  };
  const report = () => ({
    id: r.id, sampleId: r.sample.trim(), pid: r.pid, patientName: r.name.trim(), age: r.age.trim(), ageUnit: r.ageUnit, gender: r.gender,
    doctor: r.doctor.trim(), phone: r.phone.trim(), day: r.day,
    panels: [...groups().keys()].filter((g) => panels.has(g)),
    results: Object.fromEntries(Object.entries(values).filter(([, v]) => String(v).trim()).map(([k, v]) => [k, String(v).trim()])),
    notes: r.notes.trim(),
  });
  const ageText = (x) => (x.age.trim() ? `${x.age.trim()} ${x.ageUnit}` : '');

  function reset() {
    Object.assign(r, { id: null, pid: null, name: '', sample: newSampleId(), age: '', doctor: '', phone: '', notes: '', day: today(), ageUnit: 'Years', gender: 'Male' });
    answering = []; panels.clear(); values = {}; error = null; previous = {}; historyFor = null;
  }
  function open(rep) {
    reset();
    Object.assign(r, { id: rep.id, pid: rep.pid, name: rep.patientName, sample: rep.sampleId, age: rep.age, ageUnit: rep.ageUnit, gender: rep.gender, doctor: rep.doctor, phone: rep.phone, notes: rep.notes, day: rep.day || today() });
    rep.panels.forEach((p) => panels.add(p));
    values = { ...rep.results };
    page = 0;
    draw();
    loadHistory();
  }
  const testFor = (o) => (tests || []).find((t) => (o.code != null && t.code === o.code) || t.name === o.testName);
  function useRequest(orders) {
    const o = orders[0];
    reset();
    r.pid = o.pid; r.name = o.patientName || o.pid;
    r.age = orders.map((x) => x.patientAge).find(Boolean) || '';
    r.doctor = orders.map((x) => x.patientDoctor).find(Boolean) || '';
    r.gender = labProfileOf(orders.map((x) => x.patientSex).find(Boolean), r.age);
    answering = orders;
    for (const x of orders) { const t = testFor(x); if (t) panels.add(groupName(t)); }
    page = 0;
    draw();
    loadHistory();
  }
  function changed() {
    const byCode = {};
    for (const t of tests || []) if (t.code && values[t.id] != null) byCode[t.code] = values[t.id];
    const units = {};
    for (const t of tests || []) if (t.code) units[t.code] = t.unit || '';
    const ageN = Number(String(r.age).trim().replace(',', '.'));
    const calc = labCalculated(byCode, { sex: r.gender, ageYears: r.ageUnit === 'Years' && !Number.isNaN(ageN) ? ageN : null, units });
    for (const t of tests || []) {
      const v = t.code ? calc[t.code] : null;
      if (v != null && values[t.id] !== v) {
        values[t.id] = v;
        const inp = host.querySelector(`[data-test="${t.id}"]`);
        if (inp && inp.value !== v) inp.value = v;
      }
    }
    refreshFlags();
  }
  const flagOf = (t) => labFlagFull(t, values[t.id] || '', rangeFor(r.gender, t));

  async function save() {
    if (!r.name.trim()) { error = s.labNameRequired; draw(); return false; }
    const unreported = (tests || []).filter((t) => panels.has(groupName(t)) && isCritical(flagOf(t)) && !r.notes.includes(`CRITICAL ${t.name} ${values[t.id]}`));
    if (unreported.length && !(await confirmDialog(tr('Critical results not reported', 'نتائج حرجة لم يُبلَّغ عنها'),
      `${unreported.map((t) => `${t.name}: ${values[t.id]} ${t.unit || ''}`).join('، ')}\n\n${tr('Save without recording the phone call?', 'هل تحفظ دون تسجيل الإبلاغ الهاتفي؟')}`, { ok: tr('Save anyway', 'احفظ على أي حال'), danger: true }))) return false;
    busy = true; error = null; draw();
    try {
      const rep = report();
      const saved = rep.id == null ? await api.post('/api/lab/reports', rep) : await api.put(`/api/lab/reports/${rep.id}`, rep);
      r.id = saved.id;
      const answered = [];
      for (const o of answering) {
        const t = testFor(o);
        const v = t ? String(values[t.id] || '').trim() : '';
        if (!v) continue;
        try { await api.post(`/api/lab/orders/${o.id}/result`, { value: v, abnormal: false, notes: r.notes.trim() || null, profile: r.gender }); answered.push(o.id); } catch { /* keep */ }
      }
      answering = answering.filter((o) => !answered.includes(o.id));
      toast(s.labReportSaved, 'success');
      load();
      return true;
    } catch (e) { error = s.couldNotSave(e.message); return false; } finally { busy = false; draw(); }
  }

  const requestsByPatient = () => {
    const out = new Map();
    for (const o of requests) { if (!out.has(o.pid)) out.set(o.pid, []); out.get(o.pid).push(o); }
    return out;
  };

  function printSampleLabel() {
    const names = (tests || []).filter((t) => panels.has(groupName(t))).map((t) => (t.code || t.name).toUpperCase());
    const groupsOn = [...panels].map((g) => g || s.labGeneralPanel);
    printLabLabel({ sampleId: r.sample.trim(), patientName: r.name.trim(), pid: r.pid || '', day: r.day, tests: groupsOn.length <= 3 ? groupsOn.join(', ') : names.slice(0, 6).join(' ') });
  }

  function dashboardPage() {
    return labDashboard({
      tests, requests,
      on: {
        start: (orders) => useRequest(orders),
        openReport: (rep) => open(rep),
        trend: (rep, testId) => openTrend({ pid: rep.pid, name: rep.patientName, gender: rep.gender, tests, focusTestId: testId }),
        page: (i, fresh) => { if (fresh) reset(); page = i; draw(); },
      },
    });
  }

  // ---------------------------------------------------------------- pages
  // The lab's own menu (the BioMed LIS item list): grouped items with
  // their counts beside the page; a scrolling row on narrow screens.
  function menu() {
    const waiting = requestsByPatient().size;
    const urgent = requests.filter((o) => o.priority === 'urgent').length;
    const active = (tests || []).filter((t) => t.active).length;
    const groupsList = [
      [tr('Core operations', 'العمليات الأساسية'), [
        [DASHBOARD, tr('Lab dashboard', 'لوحة المختبر'), 'space_dashboard_outlined', h('span.lab-nav-live', tr('Live', 'مباشر'))],
        [0, tr('Result entry workstation', 'محطة إدخال النتائج'), 'science_outlined', waiting ? h(`span.lab-nav-badge.${urgent ? 'red' : 'amber'}`, String(waiting)) : null],
      ]],
      [tr('Reports', 'التقارير'), [
        [1, tr('A4 report', 'تقرير A4'), 'description_outlined', null],
        [3, tr('Patient archive & trends', 'أرشيف المرضى والمنحنيات'), 'inventory_2_outlined', null],
      ]],
      [tr('Quality & admin', 'الجودة والإدارة'), [
        [2, tr('Test catalog & ranges', 'دليل الفحوص والقيم الطبيعية'), 'checklist_rounded', tests ? h('span.lab-nav-badge.blue', String(active)) : null],
        [4, s.labA4Settings, 'print_outlined', null],
      ]],
    ];
    return h('nav.lab-nav', { 'aria-label': tr('Lab', 'المختبر') }, groupsList.map(([title, items]) => h('div.lab-nav-group',
      h('div.lab-nav-title', title),
      items.map(([i, label, ic, badge]) => h(`button.lab-nav-item${page === i ? '.on' : ''}`, { type: 'button', 'aria-current': page === i ? 'page' : null, onclick: () => { page = i; if (i <= 1 || i === DASHBOARD) load(); else draw(); } },
        icon(ic, 19), h('span.lab-nav-label', label), badge)))));
  }

  function draw() {
    let body;
    if (tests == null) body = loadError ? h('div.empty', s.couldNotLoad(loadError)) : spinner();
    else body = ({ 0: workstation, 1: a4Page, 2: catalogPage, 3: archivePage, 4: settingsPage, [DASHBOARD]: dashboardPage })[page]();
    host.replaceChildren(h('div.lab-shell', menu(), h('div.lab-content', body)));
  }

  let refreshFlags = () => {};

  function workstation() {
    const g = groups();
    const inp = (key, label, { width = 220, dir, onInput, suffix } = {}) => {
      const i = h('input.box.dense', { type: 'text', dir });
      i.value = r[key];
      i.addEventListener('input', () => { r[key] = i.value; if (onInput) onInput(); });
      return h('label.ph-field', { style: { width: `${width}px` } }, h('span', label), suffix ? h('div', { style: { display: 'flex', gap: '4px' } }, i, suffix) : i);
    };
    const ageUnit = h('select.box.dense', null, ['Years', 'Months', 'Days'].map((u) => h('option', { value: u }, s.labAgeUnit(u))));
    ageUnit.value = r.ageUnit;
    const ageChanged = () => {
      const n = Number(r.age.trim().replace(',', '.'));
      if (r.age.trim() && !Number.isNaN(n) && (r.ageUnit !== 'Years' || (n > 0 && n < 12))) { r.gender = 'Child'; genderSel.value = 'Child'; }
      changed();
    };
    ageUnit.onchange = () => { r.ageUnit = ageUnit.value; ageChanged(); };
    const genderSel = h('select.box.dense', null, ['Male', 'Female', 'Child'].map((x) => h('option', { value: x }, s.labProfile(x))));
    genderSel.value = r.gender;
    genderSel.onchange = () => { r.gender = genderSel.value; changed(); draw(); };
    const day = h('input.box.dense', { type: 'date', dir: 'ltr' });
    day.value = r.day;
    day.onchange = () => { r.day = day.value || today(); };

    const statusPill = h('span.badge.tone-success', { style: { padding: '6px 12px', fontWeight: 800 } }, r.id == null ? s.labUnsaved : s.labReportNo(r.id));
    const bar = actionBar([
      statusPill,
      button(s.labNewReport, { kind: 'outlined', icon: 'restart_alt_rounded', disabled: busy, onClick: () => { reset(); draw(); } }),
      bigButton(s.labSaveReport, 'save_outlined', { color: 'var(--save)', disabled: busy, onClick: save }),
      bigButton(s.labPreviewPrint, 'print_rounded', { filled: false, color: 'var(--print)', onClick: () => { page = 1; draw(); } }),
    ]);

    const patient = sectionCard({
      title: s.labPatientSample, icon: 'person_outline_rounded', accent: '#0369A1',
      trailing: button(s.labPickPatient, { kind: 'text', icon: 'person_search_outlined', small: true, onClick: async () => {
        const p = await pickPatient();
        if (!p) return;
        Object.assign(r, { pid: p.pid, name: p.pName || p.pid, age: p.pAge || '', ageUnit: 'Years', doctor: p.doctorName || '', phone: p.phone || '', gender: labProfileOf(p.pSex, p.pAge) });
        draw();
        loadHistory();
      } }),
      children: [
        h('div.ph-row',
          inp('name', `${s.patientName} *`, { width: 300, onInput: () => { if (r.pid && !answering.length) r.pid = null; clearTimeout(nameTimer); nameTimer = setTimeout(loadHistory, 700); } }),
          inp('sample', s.labSampleId, { dir: 'ltr', suffix: h('div', { style: { display: 'flex' } },
            iconButton('qr_code_2_rounded', { title: s.labNewSampleId, size: 18, onClick: () => { r.sample = newSampleId(); draw(); } }),
            iconButton('label_outline', { title: tr('Print tube label', 'طباعة ملصق الأنبوب'), size: 18, onClick: () => printSampleLabel() })) }),
          h('label.ph-field', { style: { width: '170px' } }, h('span', s.labCollectionDate), day),
          h('label.ph-field', { style: { width: '250px' } }, h('span', s.age), h('div', { style: { display: 'flex', gap: '8px' } },
            (() => { const a = h('input.box.dense', { type: 'text', inputMode: 'numeric' }); a.value = r.age; a.addEventListener('input', () => { r.age = a.value; ageChanged(); }); return a; })(),
            h('div.select-wrap', { style: { width: '130px', flex: 'none' } }, ageUnit, icon('expand_more', 20)))),
          h('label.ph-field', { style: { width: '200px' } }, h('span', s.labGenderRange), h('div.select-wrap', genderSel, icon('expand_more', 20))),
          inp('doctor', s.labReferredBy),
          inp('phone', s.phone, { width: 180, dir: 'ltr' })),
        r.pid || r.name.trim() ? h('div', { style: { display: 'flex', alignItems: 'center', gap: '10px', marginTop: '8px', flexWrap: 'wrap' } },
          r.pid ? h('span.muted', { style: { fontSize: '12px' } }, s.labLinkedPatient(r.pid)) : null,
          Object.keys(previous).length ? button(tr('Earlier results and trends', 'النتائج السابقة والمنحنيات'), { kind: 'text', small: true, icon: 'timeline_outlined', onClick: () => openTrend({ pid: r.pid, name: r.name.trim(), gender: r.gender, tests }) }) : null) : null,
      ],
    });

    const q = panelFilter.trim().toLowerCase();
    const visible = [...g.entries()].filter(([name, list]) => (dept == null || department(list[0]) === dept)
      && (!q || name.toLowerCase().includes(q) || list.some((t) => t.name.toLowerCase().includes(q) || (t.code || '').toLowerCase().includes(q))));
    const filter = h('label.search-box', icon('search_rounded', 18), h('input', { type: 'text', placeholder: s.labFilterPanels, value: panelFilter }));
    filter.querySelector('input').addEventListener('input', (e) => { panelFilter = e.target.value; const pos = e.target.selectionStart; draw(); const n = host.querySelector('.lab-panel-filter input'); if (n) { n.focus(); n.setSelectionRange(pos, pos); } });
    filter.classList.add('lab-panel-filter');
    const panelList = sectionCard({
      title: s.labSelectPanels, icon: 'checklist_rounded',
      trailing: h('div', { style: { display: 'flex' } },
        button(s.filterAll, { kind: 'text', small: true, onClick: () => { visible.forEach(([n]) => panels.add(n)); draw(); } }),
        button(s.clear, { kind: 'text', small: true, onClick: () => { panels.clear(); draw(); } })),
      children: [
        filter,
        h('div.chips', { style: { margin: '8px 0' } }, chip(s.filterAll, dept == null, () => { dept = null; draw(); }),
          LAB_DEPARTMENTS.map((d) => chip(s.labDeptLabel(d), dept === d, () => { dept = dept === d ? null : d; draw(); }))),
        g.size ? null : h('div.muted', s.labNoCatalog),
        h('div.lab-panels', visible.map(([name, list], i) => [
          i === 0 || department(visible[i - 1][1][0]) !== department(list[0]) ? h('div', { style: { fontWeight: 800, color: 'var(--brand)', fontSize: '12.5px', margin: '6px 0' } }, s.labDeptLabel(department(list[0]))) : null,
          h(`label.panel-row${panels.has(name) ? '.on' : ''}`,
            (() => { const cb = h('input', { type: 'checkbox' }); cb.checked = panels.has(name); cb.onchange = () => { if (cb.checked) panels.add(name); else panels.delete(name); draw(); }; return cb; })(),
            h('div', { style: { flex: 1, minWidth: 0 } },
              h('div', { style: { display: 'flex', alignItems: 'center', gap: '6px' } }, h('b.ellipsis', { style: { flex: 1 } }, name || s.labGeneralPanel), dashTag(String(list.length), 'brand')),
              h('div.ellipsis', { style: { fontSize: '11px', color: 'var(--text-muted)' } }, list.map((t) => (t.code || t.name).toUpperCase()).join(', ')))),
        ])),
      ],
    });

    const reqs = requestsByPatient();
    const requestList = reqs.size ? sectionCard({
      title: `${s.labRequests} (${reqs.size})`, icon: 'assignment_outlined', accent: 'var(--warning)',
      children: [...reqs.entries()].map(([pid, list]) => h(`button.req-item${answering.length && answering[0].pid === pid ? '.on' : ''}`, { type: 'button', onclick: () => useRequest(list) },
        h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', list[0].patientName || pid), h('div.muted', { style: { fontSize: '12.5px' } }, list.map((o) => o.testName).join('، '))),
        list.some((o) => o.priority === 'urgent') ? dashTag(s.urgent, 'surgery') : null)),
    }) : null;

    const counters = h('div.card', { style: { padding: '14px', display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } });
    refreshFlags = () => {
      const flags = [...g.entries()].filter(([n]) => panels.has(n)).flatMap(([, list]) => list.map(flagOf));
      const count = (f) => flags.filter(f).length;
      counters.replaceChildren(h('b', { style: { marginInlineEnd: '8px' } }, s.labResultEntryTitle),
        dashTag(`${s.labLow}: ${count((x) => x === 'L')}`, 'save'), dashTag(`${s.labNormal}: ${count((x) => x === 'N')}`, 'success'), dashTag(`${s.labHigh}: ${count((x) => x === 'H' || x === 'A')}`, 'warning'),
        dashTag(`${tr('Critical', 'حرجة')}: ${count(isCritical)}`, count(isCritical) ? 'surgery' : 'neutral'));
      drawCritical();
      prevPainters.forEach((f) => f());
      host.querySelectorAll('[data-flag]').forEach((cell) => {
        const t = (tests || []).find((x) => String(x.id) === cell.dataset.flag);
        if (t) setFlag(cell, flagOf(t));
      });
    };
    // Flag pills as the LIS: N green, L blue, H/A amber, LL/HH red (pulsing).
    const setFlag = (cell, f) => {
      cell.className = `lab-pill f-${!f ? 'none' : isCritical(f) ? 'crit' : f}`;
      cell.textContent = !f ? '–' : f;
      cell.title = isCritical(f) ? tr('Critical value: phone the doctor', 'قيمة حرجة: أبلغ الطبيب هاتفياً')
        : ({ N: tr('Normal', 'طبيعي'), L: tr('Low', 'منخفض'), H: tr('High', 'مرتفع'), A: tr('Abnormal', 'غير طبيعي') })[f] || '';
    };

    // ---- Critical (panic) results: a banner, and the phone call recorded in the remarks.
    const critBox = h('div');
    const criticalNow = () => [...g.entries()].filter(([n]) => panels.has(n)).flatMap(([, list]) => list).filter((t) => isCritical(flagOf(t)));
    const callLine = (t) => `CRITICAL ${t.name} ${values[t.id]} ${t.unit || ''}`.replace(/\s+/g, ' ').trim();
    const recorded = (t) => r.notes.includes(callLine(t));
    function drawCritical() {
      const list = criticalNow();
      const open = list.filter((t) => !recorded(t));
      critBox.replaceChildren(!list.length ? '' : h(`div.lab-crit-banner${open.length ? '' : '.done'}`,
        icon(open.length ? 'notification_important_rounded' : 'verified_outlined', 22),
        h('div', { style: { flex: 1, minWidth: 0 } },
          h('b', open.length ? tr(`${open.length} critical result(s) not yet reported`, `${open.length} نتيجة حرجة لم يُبلَّغ عنها بعد`) : tr('Critical results reported', 'تم الإبلاغ عن النتائج الحرجة')),
          h('div', { style: { fontSize: '12.5px' } }, list.map((t) => `${t.name}: ${values[t.id]} ${t.unit || ''} (${flagOf(t)})`).join('  ·  '))),
        open.length ? button(tr('Record call', 'تسجيل الإبلاغ'), { kind: 'danger', small: true, icon: 'call_outlined', onClick: () => recordCall(open) }) : null));
    }
    async function recordCall(list) {
      const who = field(tr('Told to (doctor / nurse)', 'أُبلغ إلى (الطبيب / الممرض)'), { value: r.doctor || '' });
      const readBack = h('input', { type: 'checkbox' });
      const ok = await dialog({
        title: tr('Report critical results', 'الإبلاغ عن النتائج الحرجة'),
        content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px', width: '440px', maxWidth: '100%', paddingTop: '6px' } },
          h('div.muted', tr('Phone these results to the treating doctor now:', 'أبلغ الطبيب المعالج هاتفياً بهذه النتائج الآن:')),
          h('div', list.map((t) => h('div', { style: { fontWeight: 800, color: 'var(--surgery)' } }, `${t.name}: ${values[t.id]} ${t.unit || ''} (${flagOf(t)})`))),
          who,
          h('label.check-row', readBack, h('span', tr('The receiver read the results back to me correctly', 'أعاد المستلم قراءة النتائج لي بشكل صحيح')))),
        actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(tr('Record', 'تسجيل'), { kind: 'danger', onClick: () => {
          if (!who.input.value.trim()) { who.input.focus(); return; }
          if (!readBack.checked) { toast(tr('Ask for the read-back first', 'اطلب إعادة القراءة أولاً'), 'warning'); return; }
          close(true);
        } })],
      });
      if (!ok) return;
      const n = new Date();
      const when = `${today()} ${String(n.getHours()).padStart(2, '0')}:${String(n.getMinutes()).padStart(2, '0')}`;
      const by = state.user?.username || '';
      const lines = list.map((t) => `${callLine(t)} (${flagOf(t)}) - told to ${who.input.value.trim()} at ${when}${by ? ` by ${by}` : ''}, read back.`);
      r.notes = [r.notes.trim(), ...lines].filter(Boolean).join('\n');
      const box = host.querySelector('textarea.lab-notes');
      if (box) box.value = r.notes;
      drawCritical();
      toast(tr('Recorded in the remarks. Save the report.', 'سُجّل في الملاحظات. احفظ التقرير.'), 'success');
    }

    const prevPainters = [];
    const profileTag = () => ({ Male: tr('Adult M', 'رجال'), Female: tr('Adult F', 'نساء'), Child: tr('Child', 'أطفال') })[r.gender] || '';
    const head = () => h('thead', h('tr', [tr('Dept / code', 'القسم / الرمز'), tr('Test name (EN / AR)', 'اسم الفحص'), tr('Result entry', 'إدخال النتيجة'), tr('Unit', 'الوحدة'),
      tr('Matched reference interval', 'المدى المرجعي المطابق'), tr('Flag', 'العلامة'), tr('Formula / note', 'المعادلة / ملاحظة'), tr('Previous', 'السابق')].map((x) => h('th', x))));
    const row = (t) => {
      const rg = rangeFor(r.gender, t);
      let input;
      if ((t.options || []).length) {
        input = h('select.box.dense', null, h('option', { value: '' }, ''), t.options.map((x) => h('option', { value: x }, x)));
        input.value = t.options.includes(values[t.id]) ? values[t.id] : '';
        input.onchange = () => { values[t.id] = input.value; changed(); };
      } else {
        input = h('input.box.dense', { type: 'text', dir: 'ltr', placeholder: t.calculated ? s.labAuto : '…', dataset: { test: t.id }, style: t.calculated ? { background: 'color-mix(in srgb, #0369A1 7%, var(--surface))' } : null });
        input.value = values[t.id] || '';
        input.addEventListener('input', () => { values[t.id] = input.value; changed(); });
      }
      const flagCell = h('span', { dataset: { flag: t.id } });
      setFlag(flagCell, flagOf(t));
      const prev = previous[t.id];
      const prevCell = h('span.lab-prev', { dir: 'ltr', dataset: { prev: t.id } });
      const paintPrev = () => {
        if (!prev) { prevCell.replaceChildren(''); return; }
        const d = deltaPercent(values[t.id], prev.value);
        const big = d != null && Math.abs(d) >= 50;
        prevCell.classList.toggle('big', big);
        prevCell.title = `${tr('Previous', 'السابق')} ${prev.day}: ${prev.value}${d != null ? ` (${d > 0 ? '+' : ''}${Math.round(d)}%)` : ''}`;
        prevCell.replaceChildren(h('b', String(prev.value)), d != null ? h('span', ` ${d > 0 ? '▲' : d < 0 ? '▼' : '='}${big ? ' ⚠' : ''}`) : '');
      };
      paintPrev();
      prevPainters.push(paintPrev);
      const crit = labCriticalOf(t);
      const std = labStandardOf(t);
      const range = labRange(rg.low, rg.high, t.refText === 'Blood Type' ? null : t.refText);
      const formula = std?.formula || (t.calculated ? s.labWorkedOut : null);
      return h(`tr${t.calculated ? '.calc' : ''}`,
        h('td', h('b.lab-code', { dir: 'ltr' }, (t.code || '—').toUpperCase()), h('div.lab-sub', s.labDeptLabel(department(t)))),
        h('td', h('b', { dir: 'auto' }, t.name), std?.nameAr && std.nameAr !== t.name ? h('div.lab-sub', { dir: 'rtl' }, std.nameAr) : null),
        h('td.lab-entry', input),
        h('td.lab-unit', { dir: 'ltr' }, t.unit || ''),
        h('td', range ? h('span', { dir: 'ltr' }, range) : h('span.muted', '—'), range && rg.low != null ? h('span.lab-sub', ` (${profileTag()})`) : null),
        h('td', flagCell),
        h('td.lab-formula', formula ? h('div.lab-formula-text', { dir: 'ltr' }, formula) : h('span.muted', tr('Direct analytical', 'قياس مباشر')),
          crit ? h('div.lab-sub', critText(crit)) : null),
        h('td', prevCell));
    };
    const selected = [...g.entries()].filter(([n]) => panels.has(n));
    const entry = selected.length ? selected.map(([name, list]) => sectionCard({ title: name || s.labGeneralPanel, icon: 'science_outlined', accent: '#0369A1',
      children: h('div.lab-table-wrap', h('table.lab-table', head(), h('tbody', list.map(row)))) }))
      : h('div', { style: { height: '260px' } }, emptyState('vaccines_outlined', s.labNoPanelsSelected));
    const notes = h('textarea.box.lab-notes', { rows: 3, placeholder: s.labRemarksHint });
    notes.value = r.notes;
    notes.addEventListener('input', () => { r.notes = notes.value; });
    const remarks = sectionCard({
      title: s.labRemarks, icon: 'comment_outlined',
      children: [
        h('div.chips', { style: { marginBottom: '8px' } }, settings.remarks.map((x) => h('button.chip', { type: 'button', style: { fontSize: '12px' }, onclick: () => { r.notes = r.notes.trim() ? `${r.notes}\n${x}` : x; notes.value = r.notes; } }, `+ ${x}`))),
        notes,
      ],
    });
    // The LIS's patient banner over the results.
    const cell = (label, value, opts = {}) => h('div.lab-banner-cell', h('div.lab-banner-label', label), h(`div.lab-banner-value${opts.link ? '.link' : ''}`, { dir: opts.dir }, value || '—'));
    const banner = r.name.trim() ? h('div.lab-banner',
      cell(tr('Patient name', 'اسم المريض'), r.name.trim()),
      cell(tr('Age / sex', 'العمر / الجنس'), [r.age.trim() ? `${r.age.trim()} ${s.labAgeUnit(r.ageUnit)}` : null, s.labProfile(r.gender)].filter(Boolean).join(' / ')),
      cell(tr('Sample', 'العينة'), r.sample.trim(), { link: true, dir: 'ltr' }),
      cell(tr('Referring clinician', 'الطبيب المحيل'), r.doctor.trim()),
      r.pid ? cell(tr('File no.', 'رقم الملف'), r.pid, { dir: 'ltr' }) : null,
      h('span', { style: { flex: 1 } }),
      h(`span.lab-banner-status${r.id == null ? '.draft' : ''}`, r.id == null ? s.labUnsaved : s.labReportNo(r.id))) : null;
    const view = h('div.page-pad', { style: { paddingBottom: '96px' } },
      bar, error ? h('div', { style: { color: 'var(--surgery)' } }, error) : null, patient,
      h('div.lab-cols', h('div.lab-side', requestList, panelList), h('div.lab-main', banner, counters, critBox, entry, remarks)));
    setTimeout(refreshFlags, 0);
    return view;
  }

  function a4Page() {
    const rep = report();
    const st = labSettings({ ...settings.raw, includeEmpty });
    const inc = h('input', { type: 'checkbox' });
    inc.checked = includeEmpty;
    inc.onchange = () => { includeEmpty = inc.checked; draw(); };
    const args = () => ({
      patientName: rep.patientName || '—', pid: rep.pid || '', age: ageText(rep) || null, profile: rep.gender, doctor: rep.doctor || null,
      sampleId: rep.sampleId || null, date: new Date(rep.day ? `${rep.day}T${new Date().toTimeString().slice(0, 5)}` : Date.now()), orders: labReportRows(rep, tests), settings: st, remarks: rep.notes,
    });
    const toolbar = h('div.card', { style: { padding: '12px', display: 'flex', flexWrap: 'wrap', gap: '10px', alignItems: 'center' } },
      button(s.labBackToEntry, { kind: 'outlined', icon: 'arrow_back_rounded', onClick: () => { page = 0; draw(); } }),
      h('label.check-row', inc, h('span', s.labIncludeEmpty)),
      bigButton(s.labSaveReport, 'save_outlined', { color: 'var(--save)', disabled: busy, onClick: save }),
      bigButton(s.printLabel || s.print || 'Print', 'print_rounded', { color: 'var(--print)', onClick: () => printLabA4(args()) }),
      error ? h('span', { style: { color: 'var(--surgery)' } }, error) : null);
    if (!rep.panels.length && !Object.keys(rep.results).length) return h('div.page-pad', toolbar, emptyState('description_outlined', s.labNoPanelsSelected));
    const c = labA4Content(args());
    const sheet = h('div.a4-sheet', { dir: 'ltr', style: { padding: c.margin.map((m) => `${m}mm`).join(' ') } }, c.watermark, h('div', { style: { position: 'relative' } }, c.content));
    return h('div.page-pad', toolbar, h('div.a4-scroll', sheet));
  }

  function catalogPage() {
    const list = tests;
    const n = (v) => (v == null ? '' : String(v));
    async function edit(t) {
      const fs = {
        name: field(s.name, { value: t?.name || '' }), group: field(s.labGroup, { value: t?.group || '' }), code: field(s.labCode, { value: t?.code || '', placeholder: 'hgb' }),
        unit: field(s.unit, { value: t?.unit || '', placeholder: 'mg/dL' }), low: field(s.normalLow, { value: n(t?.refLow) }), high: field(s.normalHigh, { value: n(t?.refHigh) }),
        lowF: field(s.labFemaleRange, { value: n(t?.refLowF) }), highF: field(s.normalHigh, { value: n(t?.refHighF) }),
        lowC: field(s.labChildRange, { value: n(t?.refLowC) }), highC: field(s.normalHigh, { value: n(t?.refHighC) }),
        text: field(s.normalText, { value: t?.refText || '', placeholder: s.normalTextHint }), options: field(s.labOptions, { value: (t?.options || []).join(' | '), placeholder: 'Negative | Positive' }),
      };
      const deptSel = h('select', null, LAB_DEPARTMENTS.map((d) => h('option', { value: d }, s.labDeptLabel(d))));
      deptSel.value = t ? department(t) : 'Chemistry';
      const calc = h('input', { type: 'checkbox' }); calc.checked = !!t?.calculated;
      const active = h('input', { type: 'checkbox' }); active.checked = t ? t.active : true;
      const ok = await dialog({
        title: t ? s.editLabTest : s.addLabTest,
        content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '10px', paddingTop: '6px' } },
          fs.name, h('label.field.field-select', deptSel, h('span.field-label', s.labDept), h('span.field-caret', icon('expand_more', 20))),
          h('div.pair', { style: { gridTemplateColumns: '2fr 1fr' } }, fs.group, fs.code), fs.unit, h('div.pair', fs.low, fs.high), h('div.pair', fs.lowF, fs.highF), h('div.pair', fs.lowC, fs.highC),
          fs.text, fs.options, h('label.check-row', calc, h('span', s.labCalculated)), t ? h('label.check-row', active, h('span', s.showInList)) : null),
        actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
      });
      if (!ok) return;
      const d = (x) => { const v = Number(x.input.value.trim().replace(',', '.')); return x.input.value.trim() === '' || Number.isNaN(v) ? null : v; };
      const body = {
        name: fs.name.input.value.trim(), unit: fs.unit.input.value.trim() || null, refLow: d(fs.low), refHigh: d(fs.high), refText: fs.text.input.value.trim() || null,
        ...(t ? { active: active.checked } : {}),
        code: fs.code.input.value.trim(), group: fs.group.input.value.trim(), refLowF: d(fs.lowF), refHighF: d(fs.highF), refLowC: d(fs.lowC), refHighC: d(fs.highC),
        options: fs.options.input.value.split('|').map((x) => x.trim()).filter(Boolean), calculated: calc.checked, dept: deptSel.value,
      };
      try { t ? await api.put(`/api/lab/tests/${t.id}`, body) : await api.post('/api/lab/tests', body); await load(); } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
    }
    // The BioMed LIS standard list: only the tests whose code is not in the catalog yet.
    async function addStandard() {
      const have = new Set(list.map((t) => String(t.code || '').toLowerCase()).filter(Boolean));
      const missing = LAB_STANDARD.filter((x) => !have.has(x.code));
      if (!missing.length) { toast(tr('All standard tests are already in the catalog', 'كل الفحوص القياسية موجودة في الدليل'), 'info'); return; }
      const ok = await confirmDialog(tr('Add standard tests', 'إضافة الفحوص القياسية'),
        `${tr(`${missing.length} tests will be added (with normal ranges for men, women and children, and critical limits):`, `ستُضاف ${missing.length} فحصاً (مع المدى الطبيعي للرجال والنساء والأطفال والحدود الحرجة):`)}\n${missing.map((x) => x.name).join('، ')}`);
      if (!ok) return;
      let added = 0;
      const failed = [];
      for (const x of missing) {
        const body = { name: x.name, unit: x.unit || null, refLow: x.refLow, refHigh: x.refHigh, refText: x.refText, code: x.code, group: x.group, refLowF: x.refLowF, refHighF: x.refHighF, refLowC: x.refLowC, refHighC: x.refHighC, options: x.options || [], calculated: !!x.calculated, dept: x.dept };
        try { await api.post('/api/lab/tests', body); added++; } catch (e) { failed.push(`${x.name}: ${e.message}`); }
      }
      toast(tr(`${added} tests added`, `أُضيف ${added} فحصاً`), failed.length ? 'warning' : 'success');
      if (failed.length) console.warn('Standard tests not added:', failed);
      await load();
    }
    const exportCsv = () => {
      const head = ['code', 'name', 'dept', 'group', 'unit', 'refLow', 'refHigh', 'refLowF', 'refHighF', 'refLowC', 'refHighC', 'refText', 'options', 'calculated'];
      downloadCsv('lab-tests', head, list.map((t) => [t.code, t.name, department(t), t.group, t.unit, t.refLow, t.refHigh, t.refLowF, t.refHighF, t.refLowC, t.refHighC, t.refText, (t.options || []).join(' | '), t.calculated ? 1 : 0]));
    };
    const tools = h('div.chips', { style: { gap: '8px' } },
      button(s.labAddCatalog, { kind: 'outlined', icon: 'playlist_add_rounded', small: true, onClick: async () => {
        if (!(await confirmDialog(s.labAddCatalog, s.labAddCatalogBody || ''))) return;
        try { const res = await api.post('/api/lab/tests/catalog', {}); toast(s.labCatalogAdded ? s.labCatalogAdded(res.added || 0) : String(res.added || 0), 'success'); load(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
      } }),
      button(tr('Add standard tests', 'إضافة الفحوص القياسية'), { kind: 'outlined', icon: 'library_add_outlined', small: true, onClick: addStandard }),
      button(s.labExport, { kind: 'outlined', icon: 'file_download_outlined', small: true, disabled: !list.length, onClick: exportCsv }),
      button(s.labA4Settings, { kind: 'outlined', icon: 'tune_rounded', small: true, onClick: () => { page = 4; draw(); } }));
    return h('div', { style: { maxWidth: '760px', margin: '0 auto', padding: '12px 12px 96px' } }, tools,
      !list.length ? emptyState('biotech_outlined', s.noLabTests, s.noLabTestsHint) : h('div', { style: { marginTop: '12px' } }, list.map((t) => h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px' }, onclick: () => edit(t) },
        icon('biotech_outlined', 24, t.active ? 'var(--brand)' : 'var(--text-faint)'),
        h('div', { style: { flex: 1, minWidth: 0 } }, h('b', { style: { color: t.active ? 'var(--text)' : 'var(--text-muted)' } }, t.name),
          h('div.muted', { style: { fontSize: '13px' } }, [s.labDeptLabel(department(t)), t.group, labRange(t.refLow, t.refHigh, t.refText),
            t.refLowF != null || t.refHighF != null ? `${s.labProfile('Female')} ${labRange(t.refLowF, t.refHighF)}` : null,
            t.refLowC != null || t.refHighC != null ? `${s.labProfile('Child')} ${labRange(t.refLowC, t.refHighC)}` : null,
            t.unit, (() => { const c = labCriticalOf(t); return c ? critText(c) : null; })(),
            t.active ? null : s.inactive].filter(Boolean).join('  ·  ')))))),
      fab(s.addLabTest, 'add_rounded', () => edit()));
  }

  function archivePage() {
    const wrap = h('div.page-pad');
    let rows = null;
    let q = '';
    let day = null;
    const loadRows = async () => {
      try { rows = await api.get('/api/lab/reports', { q: q || null, day }); } catch (e) { rows = []; toast(s.couldNotLoad(e.message), 'error'); }
      paint();
    };
    const printRep = (rep) => printLabA4({
      patientName: rep.patientName || '—', pid: rep.pid || '', age: ageText(rep) || null, profile: rep.gender, doctor: rep.doctor || null,
      sampleId: rep.sampleId || null, date: new Date(rep.day || Date.now()), orders: labReportRows(rep, tests), settings, remarks: rep.notes,
    });
    const del = async (rep) => {
      if (!(await confirmDialog(s.labDeleteReportQ, `${rep.patientName} · ${rep.sampleId}`, { ok: s.delete, danger: true }))) return;
      try { await api.del(`/api/lab/reports/${rep.id}`); loadRows(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    };
    const search = h('label.search-box', { style: { flex: '0 1 420px' } }, icon('search_rounded', 18), h('input', { type: 'text', placeholder: s.labArchiveSearch }));
    search.querySelector('input').addEventListener('keydown', (e) => { if (e.key === 'Enter') { q = e.target.value.trim(); loadRows(); } });
    const dayIn = h('input.box.dense', { type: 'date', style: { width: '170px' } });
    dayIn.onchange = () => { day = dayIn.value || null; loadRows(); };
    function paint() {
      wrap.replaceChildren(sectionCard({
        title: rows == null ? s.labTabArchive : `${s.labTabArchive} (${rows.length})`, icon: 'inventory_2_outlined',
        children: [
          h('div.chips', { style: { gap: '10px', alignItems: 'center' } }, search, dayIn, iconButton('refresh_rounded', { title: s.search, onClick: loadRows })),
          h('div', { style: { marginTop: '12px' } }, rows == null ? spinner() : !rows.length ? h('div', { style: { height: '240px' } }, emptyState('inventory_2_outlined', s.labArchiveEmpty))
            : rows.map((rep) => h('div.archive-row',
              h('b', { dir: 'ltr', style: { width: '130px', color: 'var(--brand)', fontSize: '12.5px' } }, rep.sampleId || '—'),
              h('div', { style: { flex: 3, minWidth: 0 } }, h('b', rep.patientName), h('div.muted', { style: { fontSize: '12px' } }, [ageText(rep), s.labProfile(rep.gender), rep.doctor].filter(Boolean).join(' · '))),
              h('span.muted', { dir: 'ltr', style: { width: '100px' } }, rep.day),
              h('div.muted.ellipsis', { style: { flex: 3, fontSize: '12px' } }, rep.panels.map((p) => p || s.labGeneralPanel).join('، ')),
              button(s.openLabel, { kind: 'text', small: true, onClick: () => open(rep) }),
              iconButton('timeline_outlined', { title: tr('Results over time', 'النتائج عبر الزمن'), onClick: () => openTrend({ pid: rep.pid, name: rep.patientName, gender: rep.gender, tests }) }),
              iconButton('label_outline', { title: tr('Print tube label', 'طباعة ملصق الأنبوب'), onClick: () => printLabLabel({ sampleId: rep.sampleId || '', patientName: rep.patientName, pid: rep.pid || '', day: rep.day, tests: rep.panels.map((x) => x || s.labGeneralPanel).slice(0, 3).join(', ') }) }),
              iconButton('print_outlined', { title: s.printLabel, onClick: () => printRep(rep) }),
              iconButton('delete_outline_rounded', { title: s.delete, onClick: () => del(rep) })))),
        ],
      }));
    }
    paint();
    loadRows();
    return wrap;
  }

  function settingsPage() {
    const st = { ...settings.raw };
    const admin = true;
    const texts = ['labName', 'labNameAr', 'subtitle', 'address', 'phone', 'director', 'directorTitle', 'tech', 'techTitle', 'footerNote'];
    const view = h('div.page-pad', { style: { maxWidth: '900px' } });
    const f = (k, label, { width = 300, lines } = {}) => {
      const val = k === 'footerNote' ? settings.footerNote : k === 'remarks' ? settings.remarks.join('\n') : ['letterheadMm', 'marginTop', 'marginBottom', 'marginSide'].includes(k) ? String(settings[k]) : (st[k] || '');
      const fl = field(label, { value: val, multiline: !!lines, rows: lines });
      fl.input.addEventListener('input', () => { st[k] = fl.input.value; });
      return h('div', { style: { width: `${width}px`, maxWidth: '100%' } }, fl);
    };
    const paint = () => {
      const S = labSettings(st);
      const seg = (opts, cur, on) => h('div.segmented', opts.map(([v, label]) => h(`button.seg${cur === v ? '.on' : ''}`, { type: 'button', onclick: () => on(v) }, label)));
      const sw = (k, label) => { const cb = h('input', { type: 'checkbox' }); cb.checked = S[k]; cb.onchange = () => { st[k] = cb.checked; }; return h('label.switch-row', h('span', label), h('span.switch', cb, h('span.switch-track'))); };
      const slider = h('input', { type: 'range', min: 0.8, max: 1.3, step: 0.05, value: S.fontScale, style: { flex: 1 } });
      const scaleLabel = h('span', `${s.labFontScale}: ${Math.round(S.fontScale * 100)}%`);
      slider.oninput = () => { st.fontScale = Number(slider.value); scaleLabel.textContent = `${s.labFontScale}: ${Math.round(st.fontScale * 100)}%`; };
      view.replaceChildren(
        sectionCard({ title: s.labReportHeader, icon: 'title_rounded', children: [
          seg([[false, s.labHeaderDigital], [true, s.labHeaderPreprinted]], S.letterhead, (v) => { st.headerMode = v ? 'letterhead' : 'digital'; paint(); }),
          h('div.chips', { style: { marginTop: '12px', gap: '10px' } }, S.letterhead ? f('letterheadMm', s.labTopSpaceMm, { width: 200 }) : [f('labName', s.labNameEn), f('labNameAr', s.labNameAr), f('subtitle', s.labSubtitle), f('address', s.address), f('phone', s.phone)]),
        ] }),
        sectionCard({ title: s.labLayout, icon: 'straighten_rounded', children: [
          h('div.chips', { style: { gap: '10px' } }, f('marginTop', s.labMarginTop, { width: 160 }), f('marginBottom', s.labMarginBottom, { width: 160 }), f('marginSide', s.labMarginSide, { width: 160 })),
          h('div', { style: { display: 'flex', alignItems: 'center', gap: '12px', margin: '12px 0' } }, scaleLabel, slider),
          seg([['compact', s.labDensity('compact')], ['normal', s.labDensity('normal')], ['relaxed', s.labDensity('relaxed')]], S.rowDensity, (v) => { st.rowDensity = v; paint(); }),
          sw('showGraph', s.labShowGraph), sw('showFlags', s.labShowFlags), sw('includeEmpty', s.labIncludeEmpty),
        ] }),
        sectionCard({ title: s.labSignatories, icon: 'draw_outlined', children: [h('div.chips', { style: { gap: '10px' } }, f('tech', s.labTechName), f('techTitle', s.labTechTitle), f('director', s.labDirectorName), f('directorTitle', s.labDirectorTitle), f('footerNote', s.labFooterNote, { width: 620 }))] }),
        sectionCard({ title: s.labQuickRemarks, icon: 'comment_outlined', children: [f('remarks', s.labQuickRemarksHint, { width: 620, lines: 5 })] }),
        admin ? h('div', button(s.save, { icon: 'save_outlined', onClick: async () => {
          const out = { ...st };
          for (const k of ['letterheadMm', 'marginTop', 'marginBottom', 'marginSide']) if (out[k] != null) out[k] = Number(out[k]) || labSettings({})[k];
          out.headerMode = out.headerMode === 'letterhead' ? 'letterhead' : 'digital';
          if (typeof out.remarks === 'string') out.remarks = out.remarks.split('\n').map((x) => x.trim()).filter(Boolean);
          for (const k of texts) if (out[k] != null) out[k] = String(out[k]).trim();
          try { settings = labSettings(await api.put('/api/lab/settings', out)); toast(s.saved, 'success'); } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
        } })) : null);
    };
    paint();
    return view;
  }

  draw();
  await load();
}
