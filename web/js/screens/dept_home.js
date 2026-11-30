// A department's home (app/lib/screens/department_home_screen.dart): the
// greeting and its numbers, the department's jobs, the day's list.
import { api } from '../api.js';
import { s, fmtTime } from '../i18n.js';
import { h, spinner } from '../ui.js';
import { state } from '../state.js';
import { workHome, dashTop, metricCards, appAlert, requestTable } from '../dash.js';
import { greetingTitle } from './admin_home.js';
import { watchPatients, activePatients } from '../patients_store.js';
import { patientStatus, avatar } from '../patient_status.js';

export async function render(el, ctx) {
  const dept = ctx.params.tab.homeOf;
  const group = ctx.params.group;
  let home = null;
  let lab = null;
  let rad = null;
  let error = null;

  const load = async () => {
    try {
      if (dept === 'lab') lab = (await api.page('/api/lab/orders', { status: 'ordered' }, 0, 40)).items;
      if (dept === 'imaging') rad = (await api.page('/api/radiology/orders', { status: 'open' }, 0, 40)).items;
      try {
        home = await api.get(`/api/dept/${dept}`);
      } catch (e) {
        if (e.status !== 404 && e.status !== 403) throw e;
        let own = null;
        if (e.status === 404) try { own = await api.get('/api/home-stats'); } catch { /* ignore */ }
        home = { metrics: own?.metrics || {}, alerts: own?.alerts || 0, days: [] };
      }
      error = null;
    } catch (e) { error = e.message; }
    draw();
  };

  function list() {
    const urgentFirst = (a, b) => (b.priority === 'urgent') - (a.priority === 'urgent');
    if (dept === 'lab') {
      if (!lab) return [s.labWorklist, 'biotech_outlined', null, error ? '' : spinner()];
      return [s.labWorklist, 'biotech_outlined', lab.length, requestTable({
        nameHeader: s.patientName, timeHeader: s.timeLabel, typeHeader: s.testLabel, statusHeader: s.status, empty: s.noWorkToday,
        rows: lab.slice().sort(urgentFirst).map((o) => ({
          name: o.patientName || o.pid, sub: o.roomNumber || '', time: fmtTime(o.orderedAt), type: o.testName || o.name || '',
          status: o.priority === 'urgent' ? s.urgent : s.workPending, tone: o.priority === 'urgent' ? 'surgery' : 'warning',
          avatar: avatar(o.patientName || o.pid, 30), onClick: () => ctx.openScreen('patient', { pid: o.pid, onClose: load }),
        })),
      })];
    }
    if (dept === 'imaging') {
      if (!rad) return [s.radiologyWorklist, 'medical_information_outlined', null, error ? '' : spinner()];
      return [s.radiologyWorklist, 'medical_information_outlined', rad.length, requestTable({
        nameHeader: s.patientName, timeHeader: s.timeLabel, typeHeader: s.radiologyWorklist, statusHeader: s.status, empty: s.noWorkToday,
        rows: rad.slice().sort(urgentFirst).map((o) => ({
          name: o.patientName || o.pid, sub: [o.modality, o.roomNumber].filter(Boolean).join(' · '), time: fmtTime(o.orderedAt), type: o.examName || '',
          status: o.priority === 'urgent' ? s.urgent : s.workPending, tone: o.priority === 'urgent' ? 'surgery' : 'warning',
          avatar: avatar(o.patientName || o.pid, 30), onClick: () => ctx.openScreen('rad-order', { id: o.id, onClose: load }),
        })),
      })];
    }
    const patients = activePatients().filter((p) => !p.discharged)
      .sort((a, b) => String(b.updatedAt || b.timeIn || '').localeCompare(String(a.updatedAt || a.timeIn || '')));
    return [s.latestPatients, 'people_outline', patients.length, requestTable({
      nameHeader: s.patientName, timeHeader: s.timeLabel, typeHeader: s.doctor, statusHeader: s.status, empty: s.noWorkToday,
      rows: patients.slice(0, 40).map((p) => {
        const st = patientStatus(p);
        return {
          name: p.pName || p.pid, sub: [p.roomNumber, p.surgType].filter(Boolean).join(' · '), time: fmtTime(p.timeIn), type: p.doctorName || '—',
          status: st.label, tone: st.tone, avatar: avatar(p.pName || p.pid, 30), onClick: () => ctx.openScreen('patient', { pid: p.pid }),
        };
      }),
    })];
  }

  function draw() {
    const [title, ic, count, body] = list();
    const metrics = home?.metrics || {};
    const days = home?.days || [];
    const alerts = home?.alerts || 0;
    const series = {};
    for (const [k, v] of Object.entries(home?.series || {})) series[k] = (v || []).map(Number);
    const shortcuts = group.tabs.filter((t) => !t.homeOf).map((t, i) => ({
      label: t.title, icon: t.icon, badge: t.badge || 0, primary: i === 0, onClick: () => ctx.selectTab(ctx.tabs.indexOf(t)),
    }));
    if (dept === 'lab' || dept === 'imaging') {
      shortcuts.push({
        label: s.addTest, icon: 'add_circle_outline_rounded', add: true,
        onClick: async () => {
          const { pickPatient, orderTestsDialog } = await import('../lab_dialogs.js');
          const p = await pickPatient();
          if (!p) return;
          const done = dept === 'lab' ? await orderTestsDialog(p) : await (await import('../imaging.js')).orderImagingDialog(p);
          if (done) load();
        },
      });
    }
    shortcuts.push({ label: s.chargeRequest, icon: 'request_quote_outlined', onClick: () => import('../charges.js').then((m) => m.chargeRequestDialog()) });
    el.replaceChildren(workHome({
      summary: [
        dashTop({ title: greetingTitle(state.user.username), subtitle: `${group.title}  ·  ${s.longDate(new Date())}`, pillLabel: days.length ? s.today : null, pillValue: days.length ? (days[days.length - 1].count || 0) : null }),
        Object.keys(metrics).length ? metricCards(metrics, series) : null,
      ],
      notices: [
        error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : null,
        alerts > 0 ? appAlert({ kind: 'warning', icon: 'notifications_active_outlined', text: s.deptAlerts(alerts) }) : null,
      ],
      actionsTitle: s.deptWork,
      groups: [{ actions: shortcuts }],
      listTitle: title, listIcon: ic, listCount: count, list: body,
    }));
  }

  draw();
  const stop = dept === 'floor' ? watchPatients(draw) : () => {};
  await load();
  const timer = setInterval(() => { if (!document.hidden) load(); }, 30000);
  return () => { stop(); clearInterval(timer); };
}
