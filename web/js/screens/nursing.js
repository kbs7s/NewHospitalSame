// The nursing station (the idea of the SHIFAA nursing program): the patients
// in hospital with their alerts and how many of their tasks are late or due,
// and every open nursing task in one table — doses, vital signs and notes —
// with how late it is, and the allergy check before a dose is given.
// Built on the hospital's own data: the in-hospital patients and the tasks.
import { api } from '../api.js';
import { s, isArabic, parseServerDate, pad2 } from '../i18n.js';
import { h, put, icon, button, spinner, confirmDialog } from '../ui.js';
import { state } from '../state.js';
import { statusBadge } from './patient_detail.js';
import { patientStatus } from '../patient_status.js';
import { watchPatients, activePatients } from '../patients_store.js';
import { addTaskDialog, completeTask, cancelTask, canCompleteTasks, canCancelTask, taskIcon, taskTone } from '../tasks.js';
import { store } from '../store.js';

const tr = (en, ar) => (isArabic() ? ar : en);
const alertsOf = (p) => String(p?.alerts || '').split(',').map((a) => a.trim()).filter(Boolean);
const hasAllergy = (p) => alertsOf(p).includes('Allergy');
const SOON_MIN = 60;

function minutesTo(t) {
  const d = parseServerDate(t.dueAt);
  return d ? Math.round((d - Date.now()) / 60000) : null;
}
function lateText(min) {
  const a = Math.abs(min);
  const hh = Math.floor(a / 60);
  const mm = a % 60;
  const span = hh ? tr(`${hh} h ${mm} min`, `${hh} س ${mm} د`) : tr(`${mm} min`, `${mm} د`);
  return min < 0 ? tr(`${span} late`, `متأخر ${span}`) : tr(`in ${span}`, `خلال ${span}`);
}
/** late | soon | scheduled | open (no time) */
function stateOf(t) {
  if (t.overdue) return 'late';
  const m = minutesTo(t);
  if (m == null) return 'open';
  if (m < 0) return 'late';
  if (t.dueSoon || m <= SOON_MIN) return 'soon';
  return 'scheduled';
}
const STATE = {
  late: () => [tr('Late', 'متأخر'), 'surgery'],
  soon: () => [tr('Due now', 'مستحق الآن'), 'warning'],
  scheduled: () => [tr('Scheduled', 'مجدول'), 'brand'],
  open: () => [tr('No set time', 'بلا موعد'), 'neutral'],
};

export function render(el, ctx) {
  let view = ctx.params?.view === 'tasks' ? 'tasks' : 'patients';
  let tasks = null;
  let error = null;
  let q = '';
  let floor = store.get('nursing.floor') || '';
  let compact = store.get('nursing.compact') === '1';
  let pFilter = 'all';   // all | alerts | late
  let tFilter = 'all';   // all | medication | vitals | note | late
  const host = h('div.rx-page.nurse-page');
  el.append(host);

  const loadTasks = async () => {
    try { tasks = await api.all('/api/tasks', null, { background: true }); error = null; } catch (e) { error = e.message; }
    draw();
  };
  const after = async (pr) => { if (await pr) loadTasks(); };
  const openPatient = (pid) => ctx.openScreen('patient', { pid, onClose: loadTasks });
  const addTask = async (p) => { if (await addTaskDialog(p)) loadTasks(); };
  async function give(t, p) {
    if (t.type === 'medication' && hasAllergy(p)
      && !(await confirmDialog(tr('Allergy — check before giving', 'تحذير حساسية — تحقق قبل الإعطاء'),
        tr(`${p.pName || t.patientName} has an allergy on record. Check the drug against the patient's allergy before giving:\n\n${t.text}`,
          `${p.pName || t.patientName} لديه حساسية مسجلة. تأكد من عدم تعارض الدواء مع حساسية المريض قبل الإعطاء:\n\n${t.text}`),
        { ok: tr('Checked — continue', 'تم التحقق — متابعة'), danger: true }))) return;
    after(completeTask(t));
  }

  function draw() {
    const patients = activePatients().filter((p) => !p.discharged);
    const byPid = new Map(patients.map((p) => [p.pid, p]));
    const open = (tasks || []).filter((t) => t.status === 'open');
    const floors = [...new Set(patients.map((p) => String(p.floor ?? '').trim()).filter(Boolean))].sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));
    if (floor && !floors.includes(floor)) floor = '';
    const onFloor = (fl) => !floor || String(fl ?? '').trim() === floor;
    const perPatient = new Map();
    for (const t of open) {
      const c = perPatient.get(t.pid) || { late: 0, soon: 0, all: 0 };
      const st = stateOf(t);
      c.all++; if (st === 'late') c.late++; if (st === 'soon') c.soon++;
      perPatient.set(t.pid, c);
    }
    const shownPatients = patients.filter((p) => onFloor(p.floor));
    const shownOpen = open.filter((t) => onFloor(byPid.get(t.pid)?.floor ?? t.floor));
    const lateN = shownOpen.filter((t) => stateOf(t) === 'late').length;
    const soonN = shownOpen.filter((t) => stateOf(t) === 'soon').length;
    const dosesN = shownOpen.filter((t) => t.type === 'medication').length;

    const kpi = (label, value, tone, ic, onClick) => h(`div.card.rx-stat.money-stat.nurse-kpi${onClick ? '.click' : ''}`, { style: { '--edge': tone }, onclick: onClick },
      h('div', h('b', { style: { color: tone } }, String(value)), h('div.muted', label)),
      h('span.money-stat-icon', { style: { '--t': tone } }, icon(ic, 22)));

    const tabs = h('div.nurse-tabs',
      h(`button.nurse-tab${view === 'patients' ? '.on' : ''}`, { type: 'button', onclick: () => { view = 'patients'; draw(); } }, icon('local_hospital_outlined', 18), tr('Patients in hospital', 'المرضى المتواجدون'), h('span.count', shownPatients.length)),
      h(`button.nurse-tab${view === 'tasks' ? '.on' : ''}`, { type: 'button', onclick: () => { view = 'tasks'; draw(); } }, icon('checklist_rounded', 18), tr('Treatments and follow-up', 'المهام (العلاجات والمتابعة)'), h(`span.count${lateN ? '.late' : ''}`, shownOpen.length)));

    const floorSel = h('select.box.dense', h('option', { value: '' }, tr('All floors', 'كل الطوابق')), floors.map((f) => h('option', { value: f }, s.floorTitle(f))));
    floorSel.value = floor;
    floorSel.onchange = () => { floor = floorSel.value; try { store.set('nursing.floor', floor || null); } catch { /* ignore */ } draw(); };
    const compactCb = h('input', { type: 'checkbox' });
    compactCb.checked = compact;
    compactCb.onchange = () => { compact = compactCb.checked; store.set('nursing.compact', compact ? '1' : null); draw(); };
    const search = h('input.box', { type: 'search', placeholder: view === 'patients' ? tr('Name, file no. or room…', 'الاسم أو رقم الملف أو الغرفة...') : tr('Patient or treatment…', 'المريض أو العلاج...'), value: q });
    search.addEventListener('input', () => { q = search.value; const pos = search.selectionStart; drawBody(); const n = host.querySelector('.nurse-search input'); if (n) { n.focus(); n.setSelectionRange(pos, pos); } });

    const body = h('div');
    const drawBody = () => put(body, view === 'patients' ? patientsTable() : tasksTable());

    function patientsTable() {
      const needle = q.trim().toLowerCase();
      const list = shownPatients
        .filter((p) => !needle || [p.pName, p.pid, p.roomNumber, p.doctorName].some((v) => String(v || '').toLowerCase().includes(needle)))
        .filter((p) => pFilter === 'all' || (pFilter === 'alerts' ? alertsOf(p).length > 0 : (perPatient.get(p.pid)?.late || 0) > 0))
        .sort((a, b) => ((perPatient.get(b.pid)?.late || 0) - (perPatient.get(a.pid)?.late || 0)) || String(a.roomNumber || '').localeCompare(String(b.roomNumber || ''), undefined, { numeric: true }));
      const chip = (key, label) => h(`button.chip${pFilter === key ? '.on' : ''}`, { type: 'button', onclick: () => { pFilter = key; drawBody(); } }, label);
      return [
        h('div.chips', { style: { margin: '0 0 12px', gap: '6px' } }, chip('all', s.filterAll), chip('alerts', tr('With alerts', 'لديهم تنبيهات')), chip('late', tr('With late tasks', 'لديهم مهام متأخرة'))),
        h('div.rx-table-wrap', h(`table.rx-table${compact ? '.compact' : ''}`, { style: { minWidth: '980px' } },
          h('thead', h('tr', [s.fileNumber, tr('Patient', 'المريض'), tr('Floor / room', 'الطابق / الغرفة'), tr('Doctor and admission', 'الطبيب وتاريخ الدخول'), tr('Status and alerts', 'الحالة والتنبيهات'), tr('Treatments', 'العلاجات والمتابعة'), ''].map((x) => h('th', x)))),
          h('tbody', !list.length ? h('tr', h('td.rx-empty', { colSpan: 7 }, tr('No patients', 'لا يوجد مرضى'))) : list.map((p) => {
            const c = perPatient.get(p.pid) || { late: 0, soon: 0, all: 0 };
            const st = patientStatus(p);
            const admitted = parseServerDate(p.timeIn);
            return h(`tr${c.late ? '.nurse-late' : c.soon ? '.nurse-soon' : ''}`,
              h('td', h('b', { dir: 'ltr' }, p.pid)),
              h('td', h('b', p.pName || s.unnamedPatient), h('div.muted', { style: { fontSize: '12px' } }, [p.pAge ? s.ageYears(p.pAge) : null, p.pSex ? s.sexLabel(p.pSex) : null].filter(Boolean).join(' · ')),
                p.surgType ? h('div', { style: { fontSize: '12px' } }, p.surgType) : null),
              h('td', p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : h('span.muted', s.noRoomYet)),
              h('td', p.doctorName ? s.drName(p.doctorName) : '—', admitted ? h('div.muted', { style: { fontSize: '12px' }, dir: 'ltr' }, `${pad2(admitted.getDate())}/${pad2(admitted.getMonth() + 1)} ${pad2(admitted.getHours())}:${pad2(admitted.getMinutes())}`) : null),
              h('td', h('div.badges', { style: { gap: '4px' } }, statusBadge(st.label, st.tone, { dense: true }),
                alertsOf(p).map((a) => statusBadge(s.alertLabel(a), a === 'Allergy' ? 'surgery' : 'warning', { ic: 'warning_amber_rounded', dense: true, solid: a === 'Allergy' })))),
              h('td', h('div.badges', { style: { gap: '4px' } },
                c.late ? statusBadge(tr(`${c.late} late`, `${c.late} متأخر`), 'surgery', { dense: true }) : null,
                c.soon ? statusBadge(tr(`${c.soon} due`, `${c.soon} مستحق`), 'warning', { dense: true }) : null,
                c.all - c.late - c.soon > 0 ? statusBadge(tr(`${c.all - c.late - c.soon} scheduled`, `${c.all - c.late - c.soon} مجدول`), 'brand', { dense: true }) : null,
                !c.all ? h('span.muted', '—') : null)),
              h('td.rx-actions',
                h('button.rx-act.blue', { type: 'button', onclick: () => openPatient(p.pid) }, tr('Details', 'التفاصيل')),
                h('button.rx-act.green', { type: 'button', title: s.addTask, onclick: () => addTask(p) }, `+ ${tr('Task', 'مهمة')}`)));
          })))),
      ];
    }

    function tasksTable() {
      const needle = q.trim().toLowerCase();
      const list = shownOpen
        .filter((t) => tFilter === 'all' || (tFilter === 'late' ? stateOf(t) === 'late' : t.type === tFilter))
        .filter((t) => !needle || [t.text, t.patientName, t.pid, t.roomNumber].some((v) => String(v || '').toLowerCase().includes(needle)))
        .sort((a, b) => {
          const ma = minutesTo(a); const mb = minutesTo(b);
          return (ma == null) - (mb == null) || (ma ?? 0) - (mb ?? 0);
        });
      const count = (k) => shownOpen.filter((t) => (k === 'late' ? stateOf(t) === 'late' : t.type === k)).length;
      const chip = (key, label, n) => h(`button.chip${tFilter === key ? '.on' : ''}`, { type: 'button', onclick: () => { tFilter = key; drawBody(); } }, `${label} (${n})`);
      return [
        h('div.chips', { style: { margin: '0 0 12px', gap: '6px' } },
          chip('all', tr('All tasks', 'جميع المهام'), shownOpen.length), chip('medication', s.taskTypeLabel('medication'), count('medication')),
          chip('vitals', s.taskTypeLabel('vitals'), count('vitals')), chip('note', s.taskTypeLabel('note'), count('note')), chip('late', tr('Late', 'المتأخرة'), count('late')),
          state.user?.role === 'Nurse' || state.user?.role === 'Admin' ? button(s.missedDoses, { kind: 'text', small: true, icon: 'medication_outlined', onClick: () => ctx.openScreen('missed-doses') }) : null),
        h('div.rx-table-wrap', h(`table.rx-table${compact ? '.compact' : ''}`, { style: { minWidth: '1000px' } },
          h('thead', h('tr', [tr('Due', 'الاستحقاق'), tr('Patient', 'المريض'), tr('Type', 'النوع'), tr('Treatment / follow-up', 'تفاصيل العلاج / المتابعة'), tr('Status', 'الحالة'), tr('Actions', 'الإجراءات')].map((x) => h('th', x)))),
          h('tbody', !list.length ? h('tr', h('td.rx-empty', { colSpan: 6 }, tr('No open tasks', 'لا توجد مهام مفتوحة'))) : list.map((t) => {
            const p = byPid.get(t.pid) || { pid: t.pid, pName: t.patientName };
            const st = stateOf(t);
            const [label, tone] = STATE[st]();
            const m = minutesTo(t);
            const d = parseServerDate(t.dueAt);
            const allergy = t.type === 'medication' && hasAllergy(p);
            const done = canCompleteTasks();
            return h(`tr${st === 'late' ? '.nurse-late' : st === 'soon' ? '.nurse-soon' : ''}`,
              h('td', { style: { whiteSpace: 'nowrap' } },
                d ? h('b', { dir: 'ltr' }, `${pad2(d.getHours())}:${pad2(d.getMinutes())}`) : h('span.muted', '—'),
                d && d.toDateString() !== new Date().toDateString() ? h('div.muted', { style: { fontSize: '11.5px' }, dir: 'ltr' }, `${pad2(d.getDate())}/${pad2(d.getMonth() + 1)}`) : null,
                m != null ? h('div', { style: { fontSize: '12px', fontWeight: 800, color: m < 0 ? 'var(--surgery)' : 'var(--text-muted)' } }, lateText(m)) : null),
              h('td', h('button.nurse-link', { type: 'button', onclick: () => openPatient(t.pid) }, p.pName || t.patientName || t.pid),
                h('div.muted', { style: { fontSize: '12px' } }, [t.pid, t.roomNumber ? s.roomFloorShort(t.roomNumber, t.floor) : null].filter(Boolean).join(' · '))),
              h('td', statusBadge(s.taskTypeLabel(t.type), taskTone(t.type), { ic: taskIcon(t.type), dense: true })),
              h('td', h('b', { style: { whiteSpace: 'pre-line' } }, t.text),
                t.repeatHours != null ? h('div.muted', { style: { fontSize: '12px' } }, s.repeatsEvery(t.repeatHours)) : null,
                h('div.faint', { style: { fontSize: '11.5px' } }, s.byUser(t.createdBy)),
                allergy ? h('div', { style: { marginTop: '4px' } }, statusBadge(tr('Allergy on record — check the drug', 'تحذير حساسية — تحقق من الدواء'), 'surgery', { ic: 'warning_amber_rounded', solid: true, dense: true })) : null),
              h('td', statusBadge(label, tone, { dense: true })),
              h('td.rx-actions',
                done ? h('button.rx-act.green', { type: 'button', onclick: () => give(t, p) }, icon('check_rounded', 14), t.type === 'medication' ? tr('Give / record', 'إعطاء / تسجيل') : tr('Done', 'إكمال')) : null,
                canCancelTask(t) ? h('button.rx-act.amber', { type: 'button', onclick: () => after(cancelTask(t)) }, tr('Cancel', 'إلغاء')) : null));
          })))),
      ];
    }

    put(host,
      h('div.nurse-top', tabs,
        h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center', flexWrap: 'wrap' } },
          floors.length > 1 ? h('div.select-wrap', { style: { width: '170px' } }, floorSel, icon('expand_more', 20)) : null,
          h('label.check-row', { style: { border: 0, padding: 0, fontSize: '13px' } }, compactCb, h('span', tr('Compact', 'جدول مضغوط'))))),
      h('div.rx-stats.nurse-stats',
        kpi(tr('Patients in hospital', 'المرضى المتواجدون حالياً'), shownPatients.length, '#0F766E', 'local_hospital_outlined', () => { view = 'patients'; pFilter = 'all'; draw(); }),
        kpi(tr('Late treatments and tasks', 'علاجات ومهام متأخرة'), lateN, '#DC2626', 'alarm_rounded', () => { view = 'tasks'; tFilter = 'late'; draw(); }),
        kpi(tr('Due now (within the hour)', 'مستحقة الآن (خلال ساعة)'), soonN, '#D97706', 'schedule_rounded', () => { view = 'tasks'; tFilter = 'all'; draw(); }),
        kpi(tr('Open medicine doses', 'جرعات أدوية مفتوحة'), dosesN, '#7C3AED', 'medication_outlined', () => { view = 'tasks'; tFilter = 'medication'; draw(); })),
      h('div.card.rx-card',
        h('div.rx-card-head',
          h('b', icon(view === 'patients' ? 'local_hospital_outlined' : 'checklist_rounded', 19, 'var(--brand)'),
            view === 'patients' ? tr('Patients in hospital now', 'قائمة المرضى المتواجدين حالياً في المستشفى') : tr('Treatments and follow-up', 'قائمة المهام – العلاجات والمتابعة للمرضى')),
          h('div.nurse-search', { style: { width: '280px' } }, search)),
        error && tasks == null ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : tasks == null ? spinner() : body));
    if (tasks != null) drawBody();
  }

  const stopPatients = watchPatients(() => draw());
  loadTasks();
  const timer = setInterval(() => { if (!document.hidden) loadTasks(); }, 15000);
  const tick = setInterval(() => { if (!document.hidden && tasks) draw(); }, 60000); // "late by" keeps counting
  return () => { stopPatients(); clearInterval(timer); clearInterval(tick); };
}

