// Patient registration & tube label: find the patient in the hospital's
// records (their data comes from there) or type the few details needed,
// tick the tests, and "Save & print tube label" creates the sample and
// prints its label. Then the results are written once and printed.
import { api } from '../../api.js';
import { h, put, toast, spinner, icon } from '../../ui.js';
import { byDept, department } from '../../lab_model.js';
import { printLabLabel } from '../../print/lab_label.js';
import { printLabA4 } from '../../print/lab.js';
import { a4Args } from './report.js';
import { dialog, button } from '../../ui.js';
import { money } from '../../state.js';
import { tr, card, table, field, input, select, detailedAge, when, deptLabel, priorityLabel, statusBadge, sampleTests } from './common.js';

const CATEGORIES = [['Outpatient', 'مراجع خارجي'], ['Inpatient', 'راقد'], ['Emergency', 'طوارئ'], ['Hospital referral', 'إحالة مستشفى'], ['Private', 'خاص']];
const pad = (n) => String(n).padStart(2, '0');
/** A birth date from an age in years (today's day and month, that many years ago). */
const dobFromAge = (years) => { const d = new Date(); return `${d.getFullYear() - years}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`; };
const ageYears = (dob) => { const t = detailedAge(dob); const m = String(t).match(/^(\d+)/); return m ? m[1] : ''; };

export function page(L) {
  let list = null;
  let today = null;
  let editing = null; // the lab patient being ordered for / edited
  let pid = null; // the hospital file it is linked to
  let q = '';
  let testFilter = '';
  const chosen = new Set();
  let prices = {};
  api.get('/api/lis/prices').then((p) => { prices = p || {}; drawChecklist(); counter(); }).catch(() => {});
  const priceOf = (id) => prices[String(id)];
  const formHost = h('div');
  const listHost = h('div');
  const todayHost = h('div');

  const f = {
    nameEn: input('', { placeholder: tr('Patient name', 'اسم المريض') }),
    gender: select([['Male', tr('Male', 'ذكر')], ['Female', tr('Female', 'أنثى')]], 'Male'),
    age: input('', { type: 'number', min: '0', max: '120', placeholder: tr('Years', 'بالسنوات'), dir: 'ltr' }),
    phone: input('', { placeholder: '07xx xxx xxxx', dir: 'ltr' }),
    doctor: input('', { placeholder: tr('Referring doctor', 'الطبيب المحيل') }),
    priority: select(['Routine', 'Urgent', 'STAT'].map((x) => [x, priorityLabel(x)]), 'Routine'),
    // More details (optional).
    nameAr: input('', { dir: 'rtl' }),
    dob: input('', { type: 'date' }),
    mrn: input('', { dir: 'ltr' }),
    category: select(CATEGORIES.map(([v, ar]) => [v, tr(v, ar)]), 'Outpatient'),
    clinic: input(''),
    notes: input(''),
  };
  f.dob.addEventListener('input', () => { f.age.value = ageYears(f.dob.value); });
  f.age.addEventListener('input', () => { f.dob.value = ''; });

  function fill(p, hospitalPid = null) {
    editing = p || null;
    pid = p?.pid || hospitalPid;
    f.nameEn.value = p?.nameEn || '';
    f.gender.value = p?.gender || 'Male';
    f.dob.value = p?.dob || '';
    f.age.value = p?.dob ? ageYears(p.dob) : '';
    for (const k of ['phone', 'doctor', 'nameAr', 'mrn', 'clinic', 'notes']) f[k].value = p?.[k] || '';
    f.category.value = p?.category || 'Outpatient';
    drawForm();
  }

  // ---- the hospital's records
  const hsearch = h('input.box', { type: 'search', placeholder: tr('Name, file number or phone in the hospital records…', 'الاسم أو رقم الملف أو الهاتف في سجلات المستشفى...') });
  const hresults = h('div.lis-hits');
  let ht;
  hsearch.addEventListener('input', () => {
    clearTimeout(ht);
    ht = setTimeout(async () => {
      const v = hsearch.value.trim();
      if (!v) return put(hresults);
      put(hresults, spinner());
      try {
        const r = await api.page('/api/patients/search', { q: v, stay: 'all' }, 0, 8);
        put(hresults, r.items.length ? r.items.map((p) => h('button.lis-hit', { type: 'button', onclick: () => useHospital(p) },
          h('b', p.pName || p.pid), h('span.lis-sub', { dir: 'ltr' }, p.pid),
          h('span.lis-sub', [p.pAge ? `${p.pAge} ${tr('y', 'سنة')}` : null, p.pSex === 'Female' ? tr('Female', 'أنثى') : p.pSex === 'Male' ? tr('Male', 'ذكر') : null, p.doctorName, p.roomNumber ? tr(`room ${p.roomNumber}`, `غرفة ${p.roomNumber}`) : null].filter(Boolean).join(' · ')))) : h('div.lis-sub', tr('No patient found', 'لا يوجد مريض')));
      } catch (e) { put(hresults, h('div.lis-sub', e.message)); }
    }, 300);
  });
  async function useHospital(p) {
    put(hresults); hsearch.value = '';
    // Registered already: the same lab patient, no duplicate.
    try {
      const mine = (await api.get('/api/lis/patients', { q: p.pid })).find((x) => x.pid === p.pid);
      if (mine) { fill(mine); toast(tr(`Already registered as ${mine.code}`, `مسجل مسبقاً برقم ${mine.code}`), 'info'); return; }
    } catch { /* register */ }
    fill(null, p.pid);
    f.nameEn.value = p.pName || '';
    if (/[؀-ۿ]/.test(p.pName || '')) f.nameAr.value = p.pName;
    f.gender.value = p.pSex === 'Female' ? 'Female' : 'Male';
    const age = parseInt(String(p.pAge || '').replace(/[^\d]/g, ''), 10);
    if (age >= 0 && age < 130) { f.age.value = String(age); }
    f.phone.value = p.phone || '';
    f.doctor.value = p.doctorName || '';
    f.category.value = p.discharged ? 'Outpatient' : 'Inpatient';
    if (p.roomNumber) f.clinic.value = tr(`Room ${p.roomNumber}${p.floor ? `, floor ${p.floor}` : ''}`, `غرفة ${p.roomNumber}${p.floor ? `، الطابق ${p.floor}` : ''}`);
    drawForm();
  }

  // ---- the tests
  const active = () => byDept(L.tests).filter((t) => t.active);
  const groups = () => { const m = new Map(); for (const t of active()) { const g = (t.group || '').trim() || deptLabel(department(t)); if (!m.has(g)) m.set(g, []); m.get(g).push(t); } return m; };
  const checklist = h('div.lis-checklist');
  const presets = h('div.lis-presets');
  const count = h('span.lis-badge.blue');
  const counter = () => {
    const total = [...chosen].reduce((a, id) => a + (priceOf(id) || 0), 0);
    count.textContent = tr(`${chosen.size} selected`, `${chosen.size} محدد`) + (total ? ` · ${money(total)}` : '');
  };
  function drawChecklist() {
    const qq = testFilter.trim().toLowerCase();
    const shown = active().filter((t) => !qq || [t.code, t.name, t.group].some((v) => String(v || '').toLowerCase().includes(qq)));
    put(checklist, shown.map((t) => {
      const cb = h('input', { type: 'checkbox' });
      cb.checked = chosen.has(t.id);
      cb.onchange = () => { if (cb.checked) chosen.add(t.id); else chosen.delete(t.id); counter(); };
      return h('label.lis-check.priced', cb, h('b.lis-mono', { dir: 'ltr' }, (t.code || '').toUpperCase()), h('span', { dir: 'auto' }, t.name), h('span.lis-tag', t.group || deptLabel(department(t))),
        h('span.lis-price', { dir: 'ltr' }, priceOf(t.id) != null ? money(priceOf(t.id)) : '—'));
    }));
    put(presets, [...groups().entries()].map(([g, ts]) => h(`button.lis-chip${ts.every((t) => chosen.has(t.id)) ? '.on' : ''}`, { type: 'button', onclick: () => { const all = ts.every((t) => chosen.has(t.id)); ts.forEach((t) => (all ? chosen.delete(t.id) : chosen.add(t.id))); drawChecklist(); counter(); } }, g)));
  }

  const body = () => {
    const b = Object.fromEntries(['nameEn', 'gender', 'phone', 'doctor', 'nameAr', 'mrn', 'category', 'clinic', 'notes'].map((k) => [k, f[k].value.trim() || null]));
    const age = parseInt(f.age.value, 10);
    b.dob = f.dob.value || (age >= 0 ? (editing?.dob && ageYears(editing.dob) === String(age) ? editing.dob : dobFromAge(age)) : null);
    b.pid = pid;
    return b;
  };
  async function savePatient() {
    if (!f.nameEn.value.trim() && !f.nameAr.value.trim()) { f.nameEn.focus(); toast(tr('Enter the patient\'s name', 'أدخل اسم المريض'), 'error'); return null; }
    try {
      const p = editing ? await api.put(`/api/lis/patients/${editing.id}`, body()) : await api.post('/api/lis/patients', body());
      editing = p;
      return p;
    } catch (e) { toast(e.message, 'error'); return null; }
  }
  async function saveAndPrint() {
    if (!chosen.size) return toast(tr('Tick the tests first', 'اختر الفحوص أولاً'), 'error');
    const p = await savePatient();
    if (!p) return;
    const tests = active().filter((t) => chosen.has(t.id));
    try {
      const smp = await api.post('/api/lis/samples', { labPatientId: p.id, tests: tests.map((t) => t.id), panels: [...new Set(tests.map((t) => (t.group || '').trim()))], priority: f.priority.value, status: 'Accepted', orderIds: L.params.orderIds || [] });
      printLabLabel({ sampleId: smp.sampleId || '', patientName: smp.patientName, pid: p.code, day: smp.day, tests: [...new Set(tests.map((t) => t.group || (t.code || '').toUpperCase()))].slice(0, 3).join(', ') });
      toast(smp.invoiceNumber ? tr(`${smp.sampleId}: label printed · invoice ${smp.invoiceNumber} (${money(smp.invoiceTotal)}) for the cashier`, `${smp.sampleId}: طُبع الملصق · الفاتورة ${smp.invoiceNumber} (${money(smp.invoiceTotal)}) للمحاسب`)
        : tr(`${smp.sampleId}: tube label sent to the printer`, `${smp.sampleId}: أُرسل ملصق الأنبوب للطابعة`), 'success');
      chosen.clear(); L.params.orderIds = [];
      fill(null); drawChecklist(); counter();
      load(); L.refreshSummary();
      L.lastSample = smp;
      drawToday();
    } catch (e) { toast(e.message, 'error'); }
  }

  function drawForm() {
    const tf = input(testFilter, { type: 'search', placeholder: tr('Find a test by code or name…', 'ابحث عن فحص بالرمز أو الاسم...') });
    tf.addEventListener('input', () => { testFilter = tf.value; drawChecklist(); });
    const more = h('details.lis-more', editing?.mrn || editing?.nameAr || editing?.clinic ? { open: true } : {},
      h('summary', tr('More details (optional)', 'تفاصيل إضافية (اختيارية)')),
      h('div.lis-form',
        field(tr('Name in Arabic', 'الاسم بالعربية'), f.nameAr), field(tr('Date of birth', 'تاريخ الميلاد'), f.dob),
        field(tr('Medical record no.', 'رقم السجل الطبي'), f.mrn), field(tr('Category', 'الفئة'), f.category),
        field(tr('Ward / clinic', 'الردهة / العيادة'), f.clinic), field(tr('Notes', 'ملاحظات'), f.notes)));
    put(formHost, card(editing ? tr(`Patient ${editing.code}`, `المريض ${editing.code}`) : tr('Register patient & order tests', 'تسجيل المريض وطلب الفحوص'), {
      sub: tr('Take the data from the hospital records, or type the name only', 'خذ البيانات من سجلات المستشفى، أو اكتب الاسم فقط'),
      actions: editing || pid ? h('button.lis-mini', { type: 'button', onclick: () => { fill(null); chosen.clear(); drawChecklist(); counter(); } }, tr('New patient', 'مريض جديد')) : null,
    },
    h('div.lis-hospital', h('div.lis-field-row', h('b', icon('local_hospital_outlined', 18), ' ', tr('From the hospital records', 'من سجلات المستشفى')),
      pid ? h('span.lis-badge.blue', { dir: 'ltr' }, `HIS ${pid}`) : null), hsearch, hresults),
    h('div.lis-form',
      field(tr('Patient name', 'اسم المريض'), f.nameEn, { req: true, wide: true }),
      field(tr('Sex', 'الجنس'), f.gender), field(tr('Age (years)', 'العمر (سنة)'), f.age),
      field(tr('Phone', 'الهاتف'), f.phone), field(tr('Doctor', 'الطبيب'), f.doctor)),
    more,
    h('div.lis-field.wide', h('span.lis-field-row', h('span', tr('Tests *', 'الفحوص *')), h('span', { style: { display: 'flex', gap: '8px', alignItems: 'center' } }, f.priority, count)), presets, tf, checklist),
    h('div.lis-actionrow',
      h('button.lis-btn.indigo', { type: 'button', onclick: saveAndPrint }, icon('label_outline', 18), tr('Save & print tube label', 'حفظ وطباعة ملصق الأنبوب')),
      h('button.lis-btn.outline', { type: 'button', onclick: async () => { const p = await savePatient(); if (p) { toast(tr(`Saved ${p.code}`, `حُفظ ${p.code}`), 'success'); load(); L.refreshSummary(); drawForm(); } } }, tr('Save patient only', 'حفظ المريض فقط')))));
    drawChecklist(); counter();
  }

  function drawToday() {
    put(todayHost, card(tr('Today\'s samples', 'عينات اليوم'), { sub: tr('Reprint a label, or write the results', 'إعادة طباعة الملصق أو كتابة النتائج') },
      today == null ? spinner() : table([tr('Sample', 'العينة'), tr('Patient', 'المريض'), tr('Tests', 'الفحوص'), tr('Invoice', 'الفاتورة'), tr('Status', 'الحالة'), ''],
        today.map((x) => ({
          cls: L.lastSample?.id === x.id ? 'lis-row-green' : '',
          cells: [
            h('div', h('b.lis-mono', { dir: 'ltr' }, x.sampleId), h('div.lis-sub', when(x.createdAt))),
            h('b', x.patientName),
            h('span.lis-sub', sampleTests(x, L.tests).map((t) => (t.code || t.name).toUpperCase()).join(', ')),
            x.invoiceNumber ? h('div', h('b.lis-mono', { dir: 'ltr' }, x.invoiceNumber), h(`div.lis-sub.${x.paid ? 'green-text' : 'amber-text'}`, `${money(x.invoiceTotal)} · ${x.paid ? tr('paid', 'مدفوع') : tr('unpaid', 'غير مدفوع')}`))
              : x.orderIds?.length ? h('span.lis-sub', tr('On the stay invoice', 'على فاتورة الرقود')) : h('span.lis-sub', x.fee != null ? money(x.fee) : '—'),
            statusBadge(x.status),
            h('div.lis-row-acts',
              h('button.lis-mini', { type: 'button', onclick: () => printLabLabel({ sampleId: x.sampleId || '', patientName: x.patientName, pid: x.patientCode || x.pid || '', day: x.day, tests: [...new Set(sampleTests(x, L.tests).map((t) => t.group || (t.code || '').toUpperCase()))].slice(0, 3).join(', ') }) }, icon('label_outline', 15), tr('Label', 'الملصق')),
              h('button.lis-mini.blue.solid', { type: 'button', onclick: () => L.go('ws', { sample: x.id }) }, tr('Write results', 'كتابة النتائج'))),
          ],
        })), { empty: tr('No samples today', 'لا توجد عينات اليوم') })));
  }

  // The patient's earlier samples: reprint a report or a label without the archive.
  async function reports(p) {
    let list;
    try { list = await api.get('/api/lis/samples', { patient: String(p.id), limit: '200' }); } catch (e) { return toast(e.message, 'error'); }
    const label = (x) => printLabLabel({ sampleId: x.sampleId || '', patientName: x.patientName, pid: p.code, day: x.day, tests: [...new Set(sampleTests(x, L.tests).map((t) => t.group || (t.code || '').toUpperCase()))].slice(0, 3).join(', ') });
    await dialog({
      title: tr(`Reports — ${p.nameEn} (${p.code})`, `التقارير — ${p.nameEn} (${p.code})`),
      content: (close) => h('div', { style: { width: '760px', maxWidth: '100%' } }, table([tr('Sample', 'العينة'), tr('Day', 'اليوم'), tr('Tests', 'الفحوص'), tr('Status', 'الحالة'), ''],
        list.map((x) => [
          h('b.lis-mono', { dir: 'ltr' }, x.sampleId || '—'), h('span.lis-mono', { dir: 'ltr' }, x.day),
          h('span.lis-sub', sampleTests(x, L.tests).map((t) => (t.code || t.name).toUpperCase()).join(', ')),
          statusBadge(x.status),
          h('div.lis-row-acts',
            h('button.lis-mini.green.solid', { type: 'button', onclick: () => printLabA4(a4Args(x, L, L.a4.includeEmpty)) }, icon('print_outlined', 15), tr('Print report', 'طباعة التقرير')),
            h('button.lis-mini', { type: 'button', onclick: () => label(x) }, icon('label_outline', 15), tr('Label', 'الملصق')),
            h('button.lis-mini', { type: 'button', onclick: () => { close(); L.go('ws', { sample: x.id }); } }, tr('Results', 'النتائج'))),
        ]), { empty: tr('No samples', 'لا توجد عينات') })),
      actions: (close) => [button(tr('Close', 'إغلاق'), { kind: 'text', onClick: () => close() })],
    });
  }

  function drawList() {
    const search = h('input.box', { type: 'search', placeholder: tr('Search name, ID, phone, MRN…', 'ابحث بالاسم أو الرقم أو الهاتف أو السجل...'), value: q });
    let t;
    search.addEventListener('input', () => { clearTimeout(t); t = setTimeout(() => { q = search.value; load(); }, 300); });
    put(listHost, card(tr('Registered patients', 'المرضى المسجلون'), null, h('div.lis-toolbar', search),
      list == null ? spinner() : table([tr('ID', 'الرقم'), tr('Name', 'الاسم'), tr('Sex / age', 'الجنس / العمر'), tr('Visits', 'الزيارات'), ''],
        list.slice(0, 60).map((p) => [
          h('div', h('b.lis-mono.blue', { dir: 'ltr' }, p.code), p.pid ? h('div.lis-sub', { dir: 'ltr' }, `HIS ${p.pid}`) : null),
          h('div', h('b', { dir: 'auto' }, p.nameEn), p.nameAr && p.nameAr !== p.nameEn ? h('div.lis-sub', { dir: 'rtl' }, p.nameAr) : null),
          h('div', p.gender === 'Female' ? tr('Female', 'أنثى') : tr('Male', 'ذكر'), h('div.lis-sub', detailedAge(p.dob))),
          h('b', String(p.visits)),
          h('div.lis-row-acts',
            p.visits ? h('button.lis-mini', { type: 'button', onclick: () => reports(p) }, icon('description_outlined', 15), tr(`Reports (${p.visits})`, `التقارير (${p.visits})`)) : null,
            h('button.lis-mini.blue.solid', { type: 'button', onclick: () => { fill(p); formHost.scrollIntoView({ behavior: 'smooth' }); } }, tr('+ New order', '+ طلب جديد'))),
        ]), { empty: tr('No patients yet', 'لا يوجد مرضى بعد') })));
  }

  async function load() {
    const d = new Date();
    const day = `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
    try {
      [list, today] = await Promise.all([api.get('/api/lis/patients', { q: q.trim() || null }), api.get('/api/lis/samples', { day, limit: '200' })]);
    } catch (e) { list = list || []; today = today || []; toast(e.message, 'error'); }
    drawList(); drawToday();
  }

  if (L.params.patient) api.get('/api/lis/patients').then((all) => { const p = all.find((x) => x.id === L.params.patient); if (p) fill(p); }).catch(() => {});
  fill(null);
  drawList(); drawToday();
  load();
  return h('div.lis-grid2', formHost, h('div.lis-stack', todayHost, listHost));
}
