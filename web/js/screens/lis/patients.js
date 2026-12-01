// "Register new patient profile" beside the lab's master patient index:
// duplicates are flagged as the name, phone or MRN is typed; a patient can
// be linked to one of the hospital's; "+ New order" opens the sample form.
import { api } from '../../api.js';
import { h, put, toast, spinner } from '../../ui.js';
import { pickPatient } from '../../lab_dialogs.js';
import { tr, card, table, field, input, select, detailedAge, when } from './common.js';

const CATEGORIES = [['Outpatient', 'مراجع خارجي'], ['Inpatient', 'راقد'], ['Emergency', 'طوارئ'], ['Hospital referral', 'إحالة مستشفى'], ['Private', 'خاص']];
const STATES = [['Standard', 'القيم القياسية حسب العمر والجنس'], ['Pregnant', 'حامل'], ['Fasting', 'صائم'], ['Dialysis', 'غسيل كلى']];

export function page(L) {
  let list = null;
  let editing = null;
  let q = '';
  const formHost = h('div');
  const listHost = h('div');

  const f = {
    nameEn: input('', { placeholder: tr('e.g. Ahmed Kareem Al-Obaidi', 'مثال: Ahmed Kareem Al-Obaidi'), dir: 'ltr' }),
    nameAr: input('', { placeholder: 'أحمد كريم العبيدي', dir: 'rtl' }),
    gender: select([['Male', tr('Male (ذكر)', 'ذكر')], ['Female', tr('Female (أنثى)', 'أنثى')]], 'Male'),
    dob: input('', { type: 'date' }),
    phone: input('', { placeholder: '+964 770 123 4567', dir: 'ltr' }),
    mrn: input('', { placeholder: 'MRN-88412', dir: 'ltr' }),
    category: select(CATEGORIES.map(([v, ar]) => [v, tr(v, ar)]), 'Outpatient'),
    doctor: input('', { placeholder: tr('Dr. Layla Al-Hashimi', 'د. ليلى الهاشمي') }),
    clinic: input('', { placeholder: tr('Internal medicine ward B', 'ردهة الباطنية ب') }),
    address: input('', { placeholder: tr('Baqubah, Diyala / Iraqi', 'بعقوبة، ديالى / عراقي') }),
    state: select(STATES.map(([v, ar]) => [v, tr(v, ar)]), 'Standard'),
    notes: h('textarea.box', { rows: 2, placeholder: tr('Suspected anemia / diabetes follow-up, fasting 10 hrs…', 'اشتباه فقر دم / متابعة سكري، صائم 10 ساعات...') }),
  };
  let pid = null;
  const ageOut = h('div.lis-age');
  const dup = h('div.lis-dup', { hidden: true });
  const showAge = () => { ageOut.textContent = detailedAge(f.dob.value) || '—'; };
  f.dob.addEventListener('input', showAge);

  function checkDup() {
    if (!list) return;
    const n = f.nameEn.value.trim().toLowerCase();
    const ar = f.nameAr.value.trim();
    const ph = f.phone.value.replace(/\D/g, '');
    const mrn = f.mrn.value.trim().toLowerCase();
    const hits = list.filter((p) => p.id !== editing?.id && (
      (n && p.nameEn.toLowerCase() === n) || (ar && p.nameAr === ar) || (ph.length >= 7 && (p.phone || '').replace(/\D/g, '').endsWith(ph.slice(-7))) || (mrn && (p.mrn || '').toLowerCase() === mrn)));
    dup.hidden = !hits.length;
    put(dup, hits.length ? [h('b', tr('Possible duplicate: ', 'احتمال تكرار: ')), hits.slice(0, 3).map((p) => `${p.code} ${p.nameEn}`).join('، ')] : null);
  }
  for (const k of ['nameEn', 'nameAr', 'phone', 'mrn']) f[k].addEventListener('input', checkDup);

  function fill(p) {
    editing = p;
    pid = p?.pid || null;
    for (const k of Object.keys(f)) f[k].value = p?.[k] ?? (k === 'gender' ? 'Male' : k === 'category' ? 'Outpatient' : k === 'state' ? 'Standard' : '');
    showAge(); checkDup(); drawForm();
  }

  async function save() {
    if (!f.nameEn.value.trim()) { f.nameEn.focus(); return toast(tr('Enter the patient\'s name', 'أدخل اسم المريض'), 'error'); }
    const body = Object.fromEntries(Object.entries(f).map(([k, el]) => [k, el.value.trim() || null]));
    body.pid = pid;
    try {
      const saved = editing ? await api.put(`/api/lis/patients/${editing.id}`, body) : await api.post('/api/lis/patients', body);
      toast(editing ? tr('Patient updated', 'تم تحديث بيانات المريض') : tr(`Registered ${saved.code}`, `سُجّل المريض ${saved.code}`), 'success');
      fill(null);
      await load();
      L.refreshSummary();
      if (!editing) return saved;
    } catch (e) { toast(e.message, 'error'); }
    return null;
  }

  async function linkHospital() {
    const p = await pickPatient();
    if (!p) return;
    pid = p.pid;
    if (!f.nameEn.value.trim()) f.nameEn.value = p.pName || '';
    if (!f.nameAr.value.trim() && /[؀-ۿ]/.test(p.pName || '')) f.nameAr.value = p.pName;
    if (!f.phone.value.trim()) f.phone.value = p.phone || p.pPhone || '';
    if (!f.doctor.value.trim()) f.doctor.value = p.doctorName || '';
    if (p.sex === 'Female' || p.gender === 'Female') f.gender.value = 'Female';
    f.category.value = 'Inpatient';
    checkDup(); drawForm();
  }

  function drawForm() {
    put(formHost, card(editing ? tr(`Edit ${editing.code}`, `تعديل ${editing.code}`) : tr('Register new patient profile', 'تسجيل ملف مريض جديد'), {
      sub: tr('Duplicates are checked across name, Arabic name, phone and MRN', 'يُفحص التكرار عبر الاسم والاسم العربي والهاتف ورقم السجل'),
      actions: h('button.lis-mini', { type: 'button', onclick: () => fill(null) }, tr('Clear', 'مسح')),
    },
    h('div.lis-form',
      field(tr('Patient ID', 'رقم المريض'), input(editing?.code || tr('Given on saving (LP-…)', 'يُعطى عند الحفظ (LP-…)'), { readOnly: true, dir: 'ltr' })),
      field(tr('Medical record no. (MRN)', 'رقم السجل الطبي (MRN)'), f.mrn),
      field(tr('Full name (English)', 'الاسم الكامل (إنكليزي)'), f.nameEn, { req: true }),
      field(tr('Full name (Arabic)', 'الاسم الكامل (عربي)'), f.nameAr),
      field(tr('Sex', 'الجنس'), f.gender, { req: true }),
      field(tr('Date of birth', 'تاريخ الميلاد'), f.dob),
      field(tr('Calculated age', 'العمر المحسوب'), ageOut),
      field(tr('Phone number', 'رقم الهاتف'), f.phone),
      field(tr('Patient category', 'فئة المريض'), f.category),
      field(tr('Referring doctor', 'الطبيب المحيل'), f.doctor),
      field(tr('Hospital / clinic / ward', 'المستشفى / العيادة / الردهة'), f.clinic),
      field(tr('Address & nationality', 'العنوان والجنسية'), f.address),
      field(tr('Reference profile', 'حالة المرجع'), f.state),
      field(tr('Clinical diagnosis & notes', 'التشخيص السريري والملاحظات'), f.notes, { wide: true })),
    dup,
    h('div.lis-link-row', h('button.lis-link', { type: 'button', onclick: linkHospital }, tr('Link to a hospital patient', 'ربط بمريض في المستشفى')),
      pid ? h('span.lis-badge.blue', { dir: 'ltr' }, pid) : null,
      pid ? h('button.lis-link', { type: 'button', onclick: () => { pid = null; drawForm(); } }, tr('Unlink', 'إلغاء الربط')) : null),
    h('button.lis-btn.blue.full', { type: 'button', onclick: save }, editing ? tr('Save changes', 'حفظ التعديلات') : tr('Save patient & ready for lab order', 'حفظ المريض والانتقال لطلب الفحوص'))));
  }

  function drawList() {
    const search = h('input.box', { type: 'search', placeholder: tr('Search name, ID, phone, MRN…', 'ابحث بالاسم أو الرقم أو الهاتف أو السجل...'), value: q });
    let t;
    search.addEventListener('input', () => { clearTimeout(t); t = setTimeout(() => { q = search.value; load(); }, 300); });
    put(listHost, card(tr('Registered master patient index (MPI)', 'فهرس المرضى الرئيسي (MPI)'), {
      sub: tr('One patient record links to many visits, samples and reports', 'سجل واحد للمريض يرتبط بعدة زيارات وعينات وتقارير'),
    }, h('div.lis-toolbar', search),
    list == null ? spinner() : table(
      [tr('Patient ID / MRN', 'رقم المريض / السجل'), tr('Full name (EN / AR)', 'الاسم (EN / AR)'), tr('Sex / age', 'الجنس / العمر'), tr('Category & doctor', 'الفئة والطبيب'), tr('Visits', 'الزيارات'), tr('Actions', 'الإجراءات')],
      list.map((p) => [
        h('div', h('b.lis-mono.blue', { dir: 'ltr' }, p.code), p.mrn ? h('div.lis-sub.lis-mono', { dir: 'ltr' }, p.mrn) : null, p.pid ? h('div.lis-sub', { dir: 'ltr' }, `HIS ${p.pid}`) : null),
        h('div', h('b', { dir: 'auto' }, p.nameEn), p.nameAr ? h('div.lis-sub', { dir: 'rtl' }, p.nameAr) : null),
        h('div', p.gender === 'Female' ? tr('Female', 'أنثى') : tr('Male', 'ذكر'), h('div.lis-sub', detailedAge(p.dob))),
        h('div', p.category ? h('span.lis-badge.slate', tr(p.category, (CATEGORIES.find(([v]) => v === p.category) || [])[1] || p.category)) : null, p.doctor ? h('div.lis-sub', p.doctor) : null),
        h('b', tr(`${p.visits} visit(s)`, `${p.visits} زيارة`)),
        h('div.lis-row-acts',
          h('button.lis-mini', { type: 'button', onclick: () => fill(p) }, tr('Edit', 'تعديل')),
          h('button.lis-mini.blue.solid', { type: 'button', onclick: () => L.go('samples', { patient: p.id }) }, tr('+ New order', '+ طلب جديد'))),
      ]), { empty: q ? tr('No patient matches', 'لا يوجد مريض مطابق') : tr('No patients registered yet', 'لم يُسجّل أي مريض بعد') }),
    list?.length ? h('div.lis-sub', tr(`Last registered: ${when(list[0].createdAt)}`, `آخر تسجيل: ${when(list[0].createdAt)}`)) : null));
  }

  async function load() {
    try { list = await api.get('/api/lis/patients', { q: q.trim() || null }); } catch (e) { list = []; toast(e.message, 'error'); }
    drawList(); checkDup();
  }

  fill(null);
  drawList();
  load();
  return h('div.lis-grid2', formHost, listHost);
}
