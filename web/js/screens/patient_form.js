// Registering / editing a patient:
// the kind of patient first (insurance, new, cath), then the form with its
// steps, the insurance case, cath details, alerts, the live consent texts
// and the summary card.
import { api } from '../api.js';
import { s, fmtDate } from '../i18n.js';
import { h, icon, iconButton, button, toast } from '../ui.js';
import { state } from '../state.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { avatar } from '../patient_status.js';
import { patientsChanged } from '../patients_store.js';
import { buildStrings } from '../strings.js';

const ALERTS = ['Diabetes', 'Hypertension', 'Allergy', 'Fall risk', 'Special precaution'];
const typeIcon = (t) => ({ Insurance: 'health_and_safety_outlined', Catheterization: 'monitor_heart_outlined' })[t] || 'person_add_alt_1_rounded';

// ---- ConsentTemplates ----
const fallback = (v, placeholder) => (v && v.trim() ? v.trim() : `( ${placeholder} )`);
export function surgeryConsent({ patientName, surgeryType, doctorName, anesthesiaDoctor, date }) {
  return `اني المريض ${fallback(patientName, 'اسم المريض')} الموقع ادناه اوافق على اجراء ${fallback(surgeryType, 'اسم العملية')} `
    + `من قبل الدكتور ${fallback(doctorName, 'اسم الطبيب')} الذي اطلعني على طبيعة التدخلات الجراحية `
    + 'وبضمنها المخاطر والمضاعفات اثناء وبعد العملية واتحمل كافة المضاعفات '
    + 'التي شرحها لي الطبيب قبل العملية واوافق على ان يعطي لي التخدير من قبل '
    + `الدكتور ${fallback(anesthesiaDoctor, 'طبيب التخدير')} وبالطريقة التي يرتئيها مناسبة لحالتي وكما `
    + 'اخول الطبيب المعالج بطلب المساعدة او استشارة طبيب اخر عند الضرورة '
    + `وبعد هذا قرار شامل اوقعه بارادتي وكامل حريتي وذلك بتاريخ ( ${date} ).`;
}
export function cathConsent({ patientName, procedure, cardiologist, date }) {
  return `اني المريض ${fallback(patientName, 'اسم المريض')} الموقع ادناه اوافق على اجراء ${fallback(procedure, 'نوع القسطرة')} `
    + `من قبل الدكتور ${fallback(cardiologist, 'طبيب القلب')} الذي شرح لي طبيعة القسطرة القلبية وفائدتها `
    + 'ومخاطرها المحتملة ومنها النزف وتحسس المادة الظليلة وتأثيرها على الكلى '
    + 'واضطراب نظم القلب، واوافق على استعمال المادة الظليلة والتخدير الموضعي '
    + 'وعلى أي إجراء علاجي ضروري أثناء القسطرة كتوسيع الشريان أو وضع الدعامة '
    + 'إذا رأى الطبيب ذلك لازماً، وأقر بأني ذكرت للطبيب ما لدي من حساسية '
    + `وأمراض وأدوية، ويعد هذا قراراً اتخذته بإرادتي وكامل حريتي بتاريخ ( ${date} ).`;
}
export function familyConsent({ patientName, surgeryType, doctorName, conditionDescription }) {
  const condition = conditionDescription && conditionDescription.trim() ? conditionDescription.trim() : '................................................';
  return `نحن الموقعون ادناه ذوي المريض او المريضة ${fallback(patientName, 'اسم المريض')} نوافق على `
    + `اجراء عملية ${fallback(surgeryType, 'العملية')} من قبل الطبيب المعالج ${fallback(doctorName, 'اسم الطبيب')} نتعهد بعدم `
    + 'المطالبة باجور العملية ونتعهد بعدم الشكوى أو المطالبة العشائرية أو '
    + 'ممارسة الابتزاز للكادر الطبي او الاطباء في حالة حدوث مضاعفات اثناء أو '
    + 'بعد العملية ومن ضمنها الوفاة وذلك لقيام الكادر الطبي بشرح كافة تفاصيل '
    + 'العملية التي قد تحدث علما ان المريض أو المريضة يعاني من '
    + `( ${condition} ) وبخلاف ذلك `
    + 'نتحمل المسؤولية القانونية نتيجة لأي تصرف يضر بالكادر الطبي وفي حالة '
    + 'حدوث اي شكوى قانونية او اي تهديدات عشائرية حيث ان المستشفى لها الحق '
    + 'بأقامة دعوى قانونية وطلب التعويض ويعد هذا القرار شامل لما ورد اعلاه '
    + 'ولاجله وقعنا .';
}

// The consent is always Arabic: the procedure's Arabic name (S(true).cathProcedureLabel).
const AR = buildStrings((en, ar) => ar, true);

/** LabeledField: the label above the box. */
function labeled(label, control, { required, locked } = {}) {
  return h(`label.labeled${locked ? '.locked' : ''}`,
    h('span.labeled-label', label, required ? h('span', { style: { color: 'var(--surgery)' } }, ' *') : null),
    control,
    locked ? h('span.lock', { title: s.lockedField }, icon('lock_outline_rounded', 16)) : null);
}
const input = (value, opts = {}) => {
  const el = h(opts.multiline ? 'textarea.box' : 'input.box', { type: opts.type || 'text', readOnly: opts.readOnly, placeholder: opts.placeholder || '', dir: opts.dir, rows: opts.rows, list: opts.list });
  el.value = value || '';
  return el;
};

export async function render(el, ctx) {
  const existing = ctx.params.existing || null;
  const editing = !!existing;
  const role = state.user.role;
  const infoLocked = editing && !['Reception', 'Admin'].includes(role);
  const clinicalLocked = editing && !['Doctor', 'Reception', 'Admin'].includes(role);
  const today = fmtDate(new Date());

  const f = {
    pid: existing?.pid || String(Date.now()),
    name: '', age: '', sex: 'M', phone: '', mom: '', location: '', work: '', doctor: '', anest: '', surg: '', nurse: '', notes: '', condition: '',
    type: 'Regular', alerts: new Set(), health: '', insCase: null, noSurgery: false,
    cath: { procedure: null, allergy: false, cardiologist: '', referrer: '', weight: '', creatinine: '', notes: '' },
  };
  let base = null;
  const fill = (p) => {
    base = p;
    Object.assign(f, {
      name: p?.pName || '', age: p?.pAge || '', phone: p?.phone || '', mom: p?.momName || '', location: p?.location || '',
      doctor: p?.doctorName || '', anest: p?.drAnest || '', surg: p?.surgType || '', work: p?.pWork || '', nurse: p?.nurseName || '',
      notes: p?.notes || '', condition: p?.conditionDescription || '',
      sex: ['M', 'F'].includes(p?.pSex) ? p.pSex : 'M',
      type: ['Regular', 'Insurance', 'Catheterization'].includes(p?.type) ? p.type : 'Regular',
      alerts: new Set((p?.alerts || '').split(',').map((a) => a.trim()).filter(Boolean)),
      health: p?.healthNumber || '', insCase: p?.insCase || null,
    });
    const c = p?.cath;
    f.cath = { procedure: c?.procedure || null, allergy: !!c?.contrastAllergy, cardiologist: c?.cardiologist || '', referrer: c?.referrer || '', weight: c?.weight || '', creatinine: c?.creatinine || '', notes: c?.notes || '' };
  };
  fill(existing);
  let typeChosen = editing;
  let saving = false;
  let insResults = null;
  let insUnavailable = false;
  let insDebounce;

  // Suggestions from what was typed before, and the doctors list.
  const lists = h('div', { hidden: true });
  el.append(lists);
  const datalist = (id, values) => { lists.querySelector(`#${id}`)?.remove(); lists.append(h('datalist', { id }, values.map((v) => h('option', { value: v })))); };
  for (const [id, field] of [['dl-location', 'location'], ['dl-work', 'pWork'], ['dl-surg', 'surgType']]) {
    api.get('/api/suggestions', { field }).then((v) => datalist(id, v || [])).catch(() => {});
  }
  for (const [id, type] of [['dl-surgeon', 'surgeon'], ['dl-anest', 'anesthesia']]) {
    api.get('/api/doctors', { type }).then((v) => datalist(id, (v || []).map((d) => d.name))).catch(() => {});
  }

  const searchIns = (q) => {
    clearTimeout(insDebounce);
    insDebounce = setTimeout(async () => {
      try { insResults = await api.get('/api/insurance/unregistered', q.trim() ? { q: q.trim() } : null); }
      catch (e) { insUnavailable = e.status === 404 || e.status === 403; }
      draw();
    }, 300);
  };

  const page = h('div.form-shell');
  el.append(page);

  const step = () => (!f.name.trim() ? 0 : (!f.doctor.trim() && !f.surg.trim()) ? 1 : !f.condition.trim() ? 2 : 3);
  const isCath = () => f.type === 'Catheterization';
  const isMedical = () => f.noSurgery && !editing && !isCath();
  const consentTexts = () => {
    // Both consent texts are about an operation; a medical admission has none.
    if (isMedical()) return { surgery: null, family: null };
    const date = base?.dt || today;
    const surgery = isCath()
      ? cathConsent({ patientName: f.name, procedure: f.cath.procedure ? AR.cathProcedureLabel(f.cath.procedure) : null, cardiologist: f.cath.cardiologist.trim() ? f.cath.cardiologist : f.doctor, date })
      : surgeryConsent({ patientName: f.name, surgeryType: f.surg, doctorName: f.doctor, anesthesiaDoctor: f.anest, date });
    return { surgery, family: familyConsent({ patientName: f.name, surgeryType: f.surg, doctorName: f.doctor, conditionDescription: f.condition }) };
  };

  function chooseType() {
    page.replaceChildren(
      h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.newPatient)),
      h('div.type-choose',
        h('h2', s.regChooseType), h('div.muted', s.regChooseTypeHint),
        h('div.type-grid', ['Insurance', 'Regular', 'Catheterization'].map((t) => h(`button.card.type-card${f.type === t ? '.on' : ''}`, {
          type: 'button',
          onclick: () => { f.type = t; typeChosen = true; if (t === 'Insurance' && insResults == null) searchIns(''); draw(); },
        }, h('span.type-icon', icon(typeIcon(t), 26)), h('b', s.regTypeTitle(t)), h('span.muted', s.regTypeHint(t)))))));
  }

  // Live parts that change while typing, without redrawing the inputs.
  let liveSteps, liveSummary, liveConsents;

  function refreshLive() {
    if (!liveSteps) return;
    const cur = step();
    liveSteps.replaceChildren(...[s.stepPatient, s.stepMedical, s.stepConsent, s.stepSave].flatMap((label, i) => [
      i > 0 ? h('span.step-line', { style: { background: i <= cur ? 'var(--brand)' : 'var(--border)' } }) : null,
      h('button.step', { type: 'button', onclick: () => page.querySelector(`[data-step="${i}"]`)?.scrollIntoView({ behavior: 'smooth', block: 'start' }) },
        h(`span.step-dot${i <= cur ? '.on' : ''}`, i < cur ? icon('done', 15) : String(i + 1)),
        h('span', { style: { color: i === cur ? 'var(--text)' : 'var(--text-muted)', fontWeight: i === cur ? 800 : 600 } }, label)),
    ]).filter(Boolean));
    const c = consentTexts();
    liveConsents.replaceChildren(...isMedical() ? [h('div.muted', s.noConsentMedical)] : [
      consentPreview(isCath() ? s.cathConsentTitle : s.surgeryConsentTitle, c.surgery),
      consentPreview(s.familyConsentTitle, c.family)]);
    const lines = [
      [f.age.trim() ? s.ageYears(f.age.trim()) : null, s.sexLabel(f.sex)].filter(Boolean).join(' · '),
      f.doctor.trim() ? s.drName(f.doctor.trim()) : null,
      f.surg.trim() || null,
      s.typeLabel(f.type),
      f.insCase ? s.insCaseLine(f.insCase.number) : null,
      isCath() && f.cath.procedure ? s.cathProcedureLabel(f.cath.procedure) : null,
      f.alerts.size ? [...f.alerts].map((a) => s.alertLabel(a)).join('، ') : null,
    ].filter(Boolean);
    liveSummary.replaceChildren(
      h('div.muted', { style: { fontWeight: 800, fontSize: '13px' } }, s.patientSummary),
      h('div.summary-who', avatar(f.name.trim() || '?', 46), h('b', f.name.trim() || '—')),
      ...lines.map((l) => h('div.summary-line', icon('check_circle_rounded', 16, 'var(--success)'), h('span', l))),
      saveButton());
  }

  function consentPreview(title, text) {
    return h('div.consent-preview',
      h('div.consent-head', icon('description_outlined', 16, 'var(--brand)'), h('b', title), statusBadge(s.updatesLive, 'success', { ic: 'bolt_rounded', dense: true })),
      h('div.consent-body', { dir: 'rtl' }, text));
  }

  function saveButton() {
    return button(editing ? s.saveChanges : s.addPatient, { icon: editing ? 'check_rounded' : 'person_add_alt_1_rounded', disabled: saving, onClick: save });
  }

  // Binds an input to f[key] (or a nested key) and refreshes the live parts.
  const bind = (el, get, set) => { el.addEventListener('input', () => { set(el.value); refreshLive(); }); return el; };

  function draw() {
    if (!typeChosen) return chooseType();
    const pair = (a, b) => h('div.pair', a, b);
    const box = (key, opts = {}) => bind(input(f[key], { readOnly: opts.locked, ...opts }), () => f[key], (v) => { f[key] = v; });
    const cathBox = (key, opts = {}) => bind(input(f.cath[key], { readOnly: clinicalLocked, ...opts }), () => f.cath[key], (v) => { f.cath[key] = v; });

    const sexSel = h('select.box', { disabled: infoLocked }, h('option', { value: 'M' }, s.male), h('option', { value: 'F' }, s.female));
    sexSel.value = f.sex;
    sexSel.onchange = () => { f.sex = sexSel.value; refreshLive(); };

    const nameBox = box('name', { locked: infoLocked });
    nameBox.required = true;

    const personal = sectionCard({
      title: s.personalDetails, icon: 'person_outline_rounded',
      children: [
        infoLocked || clinicalLocked ? h('div.locked-hint', icon('lock_outline_rounded', 16), h('span', s.lockedFieldsHint)) : null,
        labeled(s.patientName, nameBox, { required: true, locked: infoLocked }),
        pair(labeled(s.age, box('age', { locked: infoLocked, type: 'text' }), { locked: infoLocked }), labeled(s.sex, h('div.select-wrap', sexSel, icon('expand_more', 20)), { locked: infoLocked })),
        pair(labeled(s.phone, box('phone', { locked: infoLocked, dir: 'ltr', type: 'tel' }), { locked: infoLocked }), labeled(s.motherName, box('mom', { locked: infoLocked }), { locked: infoLocked })),
        labeled(s.address, box('location', { locked: infoLocked, list: 'dl-location' }), { locked: infoLocked }),
        labeled(s.occupation, box('work', { locked: infoLocked, list: 'dl-work' }), { locked: infoLocked }),
        editing
          ? labeled(s.patientType, (() => {
            const sel = h('select.box', { disabled: infoLocked }, ['Regular', 'Insurance', 'Catheterization'].map((t) => h('option', { value: t }, s.typeLabel(t))));
            sel.value = f.type;
            sel.onchange = () => { f.type = sel.value; draw(); };
            return h('div.select-wrap', sel, icon('expand_more', 20));
          })(), { locked: infoLocked })
          : labeled(s.patientType, h('div.type-chosen', icon(typeIcon(f.type), 24, 'var(--brand)'), h('b', s.regTypeTitle(f.type)),
            button(s.changeType, { kind: 'text', onClick: () => { typeChosen = false; draw(); } }))),
      ],
    });

    const insurance = f.type !== 'Insurance' ? null : sectionCard({
      title: s.insPickCase, icon: 'health_and_safety_outlined',
      children: [
        f.insCase
          ? h('div.ins-picked', icon('verified_outlined', 24, 'var(--brand)'),
            h('div', { style: { flex: 1 } },
              h('b', `${s.insCaseLine(f.insCase.number)}${f.insCase.name ? ` · ${f.insCase.name}` : ''}`),
              h('div.muted', { style: { fontSize: '12.5px' } }, [f.insCase.operation, f.insCase.dirShare != null ? `${s.insDirShareLabel}: ${f.insCase.dirShare}` : null].filter(Boolean).join(' · '))),
            editing ? null : button(s.changeType, { kind: 'text', onClick: () => { f.insCase = null; draw(); } }))
          : insUnavailable ? h('div.muted', s.insPickUnavailable)
            : editing ? null : [
              (() => { const q = h('label.search-box', icon('search_rounded'), h('input', { type: 'text', placeholder: s.insPickHint })); q.querySelector('input').addEventListener('input', (e) => searchIns(e.target.value)); return q; })(),
              insResults == null ? h('div.spinner-wrap', { style: { padding: '12px' } }, h('div.spinner'))
                : !insResults.length ? h('div.muted', { style: { marginTop: '8px' } }, s.insPickNone)
                  : h('div.ins-results', insResults.slice(0, 8).map((k) => h('button.ins-result', {
                    type: 'button',
                    onclick: () => {
                      f.insCase = k;
                      if (k.name) f.name = k.name;
                      if (k.phone) f.phone = k.phone;
                      if (k.healthNo) f.health = k.healthNo;
                      if (k.doctor) f.doctor = k.doctor;
                      if (k.operation) f.surg = k.operation;
                      draw();
                    },
                  }, avatar(k.name || '?', 32), h('div', { style: { flex: 1, minWidth: 0, textAlign: 'start' } }, h('b', k.name || '—'),
                    h('div.muted', { style: { fontSize: '12.5px' } }, [s.insCaseLine(k.number), k.healthNo, k.operation, k.date].filter(Boolean).join(' · '))),
                  icon('add_circle_outline_rounded', 22, 'var(--brand)')))),
            ],
        labeled(s.healthNumberLabel, box('health', { locked: infoLocked, dir: 'ltr' }), { locked: infoLocked }),
      ],
    });

    const cath = !isCath() ? null : sectionCard({
      title: s.cathDetails, icon: 'monitor_heart_outlined',
      children: [
        labeled(s.cathProcedure, h('div.segmented', ['diagnostic', 'pci', 'other'].map((p) => h(`button.seg${f.cath.procedure === p ? '.on' : ''}`, {
          type: 'button', disabled: clinicalLocked,
          onclick: () => { f.cath.procedure = f.cath.procedure === p ? null : p; draw(); },
        }, s.cathProcedureLabel(p)))), { locked: clinicalLocked }),
        pair(labeled(s.cathCardiologist, cathBox('cardiologist')), labeled(s.cathReferrer, cathBox('referrer'))),
        pair(labeled(s.cathWeight, cathBox('weight', { type: 'text' })), labeled(s.cathCreatinine, cathBox('creatinine', { type: 'text' }))),
        h('label.switch-row', h('span', s.cathContrastAllergy), (() => {
          const sw = h('input', { type: 'checkbox', disabled: clinicalLocked });
          sw.checked = f.cath.allergy;
          sw.onchange = () => { f.cath.allergy = sw.checked; };
          return h('span.switch', sw, h('span.switch-track'));
        })()),
        labeled(s.cathNotes, cathBox('notes', { multiline: true, rows: 2 })),
      ],
    });

    const medical = sectionCard({
      title: s.medicalDetails, icon: 'medical_services_outlined',
      children: [
        labeled(s.doctor, box('doctor', { locked: infoLocked, list: 'dl-surgeon' }), { locked: infoLocked }),
        isMedical() ? null : labeled(s.anesthesiaDoctor, box('anest', { locked: clinicalLocked, list: 'dl-anest' }), { locked: clinicalLocked }),
        // 1.36.0: a medical patient (no operation) goes straight to waiting
        // for a room, not to the Surgery board as "In surgery".
        editing || isCath() ? null : h('label.switch-row', h('span', h('b', s.medicalAdmission), h('div.muted', { style: { fontSize: '12px' } }, s.medicalAdmissionHint)), (() => {
          const sw = h('input', { type: 'checkbox' });
          sw.checked = f.noSurgery;
          sw.onchange = () => { f.noSurgery = sw.checked; draw(); };
          return h('span.switch', sw, h('span.switch-track'));
        })()),
        labeled(isMedical() ? s.diagnosis : s.surgeryType, box('surg', { locked: clinicalLocked, list: 'dl-surg' }), { locked: clinicalLocked }),
        labeled(s.patientConditionForConsent, box('condition', { locked: clinicalLocked, placeholder: s.patientConditionHint }), { locked: clinicalLocked }),
        labeled(s.notes, box('notes', { locked: infoLocked, multiline: true, rows: 3 }), { locked: infoLocked }),
      ],
    });

    const alerts = sectionCard({
      title: s.clinicalAlerts, icon: 'warning_amber_rounded',
      children: [
        h('div.muted', { style: { fontSize: '12.5px', marginBottom: '8px' } }, s.clinicalAlertsHint),
        h('div.chips', ALERTS.map((a) => h(`button.chip${f.alerts.has(a) ? '.on-surgery' : ''}`, {
          type: 'button', disabled: clinicalLocked,
          onclick: (e) => { if (f.alerts.has(a)) f.alerts.delete(a); else f.alerts.add(a); e.currentTarget.classList.toggle('on-surgery'); refreshLive(); },
        }, f.alerts.has(a) ? icon('check', 16) : null, s.alertLabel(a)))),
      ],
    });

    liveConsents = h('div.consents');
    const consents = sectionCard({ title: s.consentForms, icon: 'assignment_outlined', children: liveConsents });
    liveSteps = h('div.steps');
    liveSummary = h('div.card.summary-card');

    const insFirst = insurance && !editing;
    const tag = (n, node) => { node.dataset.step = n; return node; };
    const sections = h('div.form-sections',
      liveSteps,
      insFirst ? insurance : null,
      h('div.form-cols',
        h('div.form-col', tag(0, personal), insurance && !insFirst ? insurance : null, alerts),
        h('div.form-col', tag(1, medical), cath, tag(2, consents))));
    page.replaceChildren(
      h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', editing ? s.editPatient : s.newPatient)),
      h('div.form-body', sections, h('div.form-summary', liveSummary)));
    refreshLive();
  }

  async function save() {
    if (!editing && f.type === 'Insurance' && !f.insCase && !insUnavailable) return toast(s.insPickRequired, 'warning');
    if (!f.name.trim()) {
      toast(s.required, 'warning');
      page.querySelector('[data-step="0"] input')?.focus();
      return;
    }
    saving = true;
    refreshLive();
    const c = consentTexts();
    const patient = {
      pid: f.pid.trim(),
      healthNumber: f.type === 'Insurance' ? f.health.trim() : base?.healthNumber ?? null,
      state: base?.state ?? null, summary1: base?.summary1 ?? null, summary2: base?.summary2 ?? null,
      pName: f.name.trim(), dt: base?.dt || today, pAge: f.age.trim(), pSex: f.sex, phone: f.phone.trim(), momName: f.mom.trim(),
      location: f.location.trim(), doctorName: f.doctor.trim(), drAnest: f.anest.trim(), surgType: f.surg.trim(), pWork: f.work.trim(),
      enteredByUser: base?.enteredByUser ?? null, timeIn: base?.timeIn ?? null, timeInSurgery: base?.timeInSurgery ?? null,
      timeOutSurgery: base?.timeOutSurgery ?? null, timeOut: base?.timeOut ?? null,
      nurseName: f.nurse.trim(), roomNumber: base?.roomNumber ?? null, floor: base?.floor ?? null, notes: f.notes.trim(),
      hidden: base?.hidden ?? false, type: f.type, stage: base?.stage || 'active', inSurgery: base?.inSurgery ?? !isMedical(),
      floorEntryTime: base?.floorEntryTime ?? null,
      consentSurgeryText: c.surgery, consentFamilyText: c.family, conditionDescription: f.condition.trim(),
      alerts: [...f.alerts].join(','), discharged: base?.discharged ?? false, updatedAt: base?.updatedAt ?? null,
      ...(base?.bloodGroup ? { bloodGroup: base.bloodGroup } : {}),
      ...(isCath() ? { cath: { procedure: f.cath.procedure, cardiologist: f.cath.cardiologist.trim(), referrer: f.cath.referrer.trim(), weight: f.cath.weight.trim(), creatinine: f.cath.creatinine.trim(), contrastAllergy: f.cath.allergy, notes: f.cath.notes.trim() } } : {}),
      ...(!editing && f.type === 'Insurance' && f.insCase ? { insCaseNumber: f.insCase.number } : {}),
    };
    try {
      if (editing) {
        await api.put(`/api/patients/${encodeURIComponent(patient.pid)}`, patient);
      } else {
        const r = await api.post('/api/patients/register', { patient });
        // After a registration, as Admin set it up (Printing and PDFs): the
        // record is printed here and the WhatsApp message is offered.
        let settings = { printOnRegister: true, whatsappOnRegister: true };
        try { settings = { ...settings, ...(await api.get('/api/print/settings')) }; } catch { /* defaults */ }
        const saved = (r && r.patient) || patient;
        patientsChanged();
        toast(s.saved, 'success');
        ctx.close(true);
        if (settings.printOnRegister) import('../print/patient_record.js').then((m) => m.printRecord(saved)).catch(() => {});
        if (settings.whatsappOnRegister) import('../whatsapp.js').then((m) => m.whatsappSendDialog(saved)).catch(() => {});
        return;
      }
      patientsChanged();
      toast(s.saved, 'success');
      ctx.close(true);
    } catch (e) {
      if (e.code === 'patient_changed' && editing) {
        toast(e.message, 'warning');
        try { fill(await api.get(`/api/patients/${encodeURIComponent(patient.pid)}`)); draw(); } catch { /* ignore */ }
      } else if (e.status === 409 && !editing) {
        f.pid = String(Date.now());
        toast(s.patientIdTaken, 'warning');
      } else {
        toast(s.couldNotSave(e.message), 'error');
      }
    } finally {
      saving = false;
      refreshLive();
    }
  }

  draw();
  if (!editing && ctx.params.initialType) { f.type = ctx.params.initialType; typeChosen = true; if (f.type === 'Insurance') searchIns(''); draw(); }
}
