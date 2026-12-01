// Executive Hospital Command Overview (Admin Home):
// 4-column KPI strip, live patient-flow pipeline, department command matrix,
// recent admissions data table, priority alerts, and live staff presence.
import { api } from '../api.js';
import { s, isArabic, fmtDateTime } from '../i18n.js';
import { h, icon, button } from '../ui.js';
import { state, hospitalName } from '../state.js';
import { appAlert, dayTrend, dashCard, linkButton, dashTable, dashTag, topBars } from '../dash.js';
import { patientStatus, roleIcon, roomText } from '../patient_status.js';

const tr = (en, ar) => (isArabic() ? ar : en);

const DEPT_METRIC = {
  patients: ['Reception', 'registrationsToday'],
  floor: ['Nurse', 'inHospital'],
  clinic: ['Doctor', 'inSurgery'],
  theatre: ['Theatre', 'inTheatre'],
  pharmacy: ['Pharmacist', 'rxToday'],
  lab: ['Lab', 'pendingOrders'],
  imaging: ['Radiology', 'pendingExams'],
  blood: ['Lab', 'bloodCheckDone'],
  billing: ['Billing', 'unpaidInvoices'],
  accounts: ['Accountant', 'sheetsToday'],
  letters: ['Writer', 'lettersToday'],
  insurance: ['Insurance', 'casesToday'],
};

export function greetingTitle(name) {
  const hr = new Date().getHours();
  return hr < 12 ? s.goodMorning(name) : hr < 17 ? s.goodAfternoon(name) : s.goodEvening(name);
}

/** BackupWarning (reused across roles & admin views) */
export function backupWarning(openScreen) {
  const el = h('div');
  api.get('/api/backup/status').then((st) => {
    if (!st || (st.failed !== true && st.stale !== true)) return;
    const failed = st.failed === true;
    const tone = failed ? 'surgery' : 'warning';
    el.append(h('div.backup-warn', {
      style: { background: `var(--${tone}-tint)`, color: `var(--${tone})` },
      onclick: () => openScreen('admin-backup'),
    },
    icon('warning_amber_rounded'),
    h('span', failed ? s.backupFailedAt(fmtDateTime(st.lastErrorAt)) : (st.lastSuccessAt == null ? s.backupNever : s.backupStale)),
    h('small', s.backups),
    icon('chevron_right_rounded')));
  }).catch(() => {});
  return el;
}

export async function render(el, ctx) {
  let cards = [];
  let summary = null;
  const openPatient = (p) => ctx.openScreen('patient', { pid: p.pid, onClose: load });

  const draw = () => {
    const card = (role) => cards.find((r) => r.role === role);
    const count = (k) => (summary && summary[k] != null ? summary[k] : 0);
    const inHospital = count('totalActive');
    const todayAdmissions = count('todayAdmissions');
    const inSurgery = count('inSurgeryCount');
    const awaitingRoom = count('unassignedCount');
    const assignedRooms = count('assignedCount');
    const occupiedRooms = count('occupiedRooms');
    const todayDischarges = count('todayDischarges');
    const attention = cards.reduce((n, r) => n + (r.alerts || 0), 0);
    const changes = card('Admin')?.metrics?.changesWaiting || 0;
    const registrations = card('Reception')?.series?.registrationsToday;
    const recent = (summary && summary.recent) || [];
    const online = cards.filter((r) => r.users > 0).map((r) => [s.roleLabel(r.role), r.online]).sort((a, b) => b[1] - a[1]);

    const patientsG = ctx.groups.find((g) => g.id === 'patients');
    const rolesTab = ctx.tabs.find((t) => t.screen === 'roles');
    const departments = ctx.groups.filter((g) => g.id !== 'admin');

    const caption = (g) => {
      const [role, key] = DEPT_METRIC[g.id] || ['', ''];
      const v = card(role)?.metrics?.[key];
      if (v == null) return s.dashPages(g.tabs.length);
      return `${s.roleMetric(key)}: ${key === 'bloodCheckDone' ? (v === 1 ? s.yes : s.no) : v}`;
    };

    const kpiCard = ({ label, value, sub, ic, tone, onClick }) => h('div.card.cmd-kpi', {
      style: { '--tone': tone },
      onclick: onClick,
    },
    h('div.cmd-kpi-top', h('span', label), h('span.cmd-kpi-icon', icon(ic, 19))),
    h('div.cmd-kpi-val', String(value)),
    sub ? h('div.cmd-kpi-sub', sub) : null);

    const flowTotal = Math.max(1, inHospital + todayDischarges);
    const stages = [
      { label: s.statTodayAdmissions, val: todayAdmissions, tone: 'var(--brand)', onClick: () => ctx.selectGroup('patients') },
      { label: s.statAwaitingRoom, val: awaitingRoom, tone: 'var(--warning)', onClick: () => ctx.selectGroup('floor') },
      { label: s.statInSurgery, val: inSurgery, tone: 'var(--surgery)', onClick: () => ctx.selectGroup('clinic') },
      { label: s.statRoomsAssigned, val: assignedRooms, tone: 'var(--floor)', onClick: () => ctx.selectGroup('floor') },
      { label: s.statTodayDischarges, val: todayDischarges, tone: 'var(--success)', onClick: () => ctx.selectGroup('patients') },
    ];

    const hero = h('div.cmd-hero',
      h('div',
        h('h1.cmd-hero-title', greetingTitle(state.user.username)),
        h('div.cmd-hero-sub', `${hospitalName()} · ${s.longDate(new Date())}`)),
      h('div.cmd-hero-actions',
        button(s.newPatient, { kind: 'primary', icon: 'person_add_alt_1_rounded', onClick: () => ctx.openScreen('patient-form', { onClose: load }) }),
        button(tr('Nursing station', 'محطة التمريض'), { kind: 'outlined', icon: 'local_hospital_outlined', onClick: () => { const t = ctx.tabs.find((x) => x.screen === 'nursing'); if (t) ctx.selectTab(ctx.tabs.indexOf(t)); else ctx.selectGroup('floor'); } }),
        button(s.deptLab, { kind: 'outlined', icon: 'biotech_outlined', onClick: () => ctx.selectGroup('lab') }),
        button(s.deptBilling, { kind: 'outlined', icon: 'point_of_sale_outlined', onClick: () => ctx.selectGroup('billing') })));

    const kpiStrip = h('div.cmd-kpi-strip',
      kpiCard({
        label: s.statActive,
        value: inHospital,
        sub: `${s.statRoomsAssigned}: ${assignedRooms}`,
        ic: 'people_outline',
        tone: 'var(--brand)',
        onClick: () => ctx.selectGroup('patients'),
      }),
      kpiCard({
        label: s.statTodayAdmissions,
        value: todayAdmissions,
        sub: registrations ? dayTrend(registrations) : `${s.statTodayDischarges}: ${todayDischarges}`,
        ic: 'person_add_alt_1_outlined',
        tone: 'var(--success)',
        onClick: () => ctx.selectGroup('patients'),
      }),
      kpiCard({
        label: s.statInSurgery,
        value: inSurgery,
        sub: `${s.statTodayDischarges}: ${todayDischarges}`,
        ic: 'medical_services_outlined',
        tone: 'var(--surgery)',
        onClick: () => ctx.selectGroup('clinic'),
      }),
      kpiCard({
        label: s.statAwaitingRoom,
        value: awaitingRoom,
        sub: `${s.statOccupiedRooms}: ${occupiedRooms}`,
        ic: 'bed_outlined',
        tone: 'var(--warning)',
        onClick: () => ctx.selectGroup('floor'),
      }));

    const flowStrip = h('div.card.flow-card',
      h('div.flow-head',
        h('b', tr('Live patient-flow pipeline', 'مسار تدفق المرضى المباشر')),
        h('span.muted', { style: { fontSize: '12.5px' } }, tr('Click any stage to open department queue', 'انقر على أي مرحلة لفتح القسم المختص'))),
      h('div.flow-stages', stages.map((st) => h('button.flow-stage', {
        type: 'button',
        style: { '--stage-tone': st.tone },
        onclick: st.onClick,
      },
      h('div.flow-stage-top', h('span', st.label)),
      h('div.flow-stage-num', String(st.val)),
      h('div.flow-bar', h('span', { style: { width: `${Math.min(100, Math.max(st.val > 0 ? 12 : 0, Math.round((st.val / flowTotal) * 100)))}%` } }))))));

    const deptSection = h('section',
      h('div.section-title', icon('apartment_rounded', 19), s.dashDepartments),
      h('div.dept-matrix', departments.map((g) => h('button.dept-cmd-tile', {
        type: 'button',
        onclick: () => ctx.selectGroup(g.id),
      },
      h('span.dept-cmd-ic', icon(g.icon, 20)),
      h('div.dept-cmd-body',
        h('div.dept-cmd-title', g.title),
        h('div.dept-cmd-meta', caption(g))),
      icon('chevron_right_rounded', 18, 'var(--text-faint)')))));

    const recentTableCard = dashCard({
      title: s.recentAdmissions,
      icon: 'history_rounded',
      action: patientsG ? linkButton(s.tabPatientsTitle, () => ctx.selectGroup('patients')) : null,
      child: dashTable({
        columns: [s.fileNumber, s.patientName, s.date, s.room, s.status],
        flex: [2, 4, 3, 2, 3],
        empty: s.noPatientsYet,
        rows: recent.slice(0, 8).map((p) => {
          const st = patientStatus(p);
          return {
            onClick: () => openPatient(p),
            cells: [
              h('b.pid', p.pid),
              h('span', { style: { fontWeight: 600 } }, p.pName || '—'),
              p.dt || '—',
              roomText(p),
              dashTag(st.label, st.tone, st.icon),
            ],
          };
        }),
      }),
    });

    const sideCol = h('div.cmd-side-col',
      backupWarning(ctx.openScreen),
      changes > 0 ? appAlert({
        kind: 'warning',
        icon: 'approval_outlined',
        title: s.approvalsTitle,
        text: s.approvalsWaiting(changes),
        action: s.reviewRequests,
        onAction: () => ctx.openScreen('approvals', { onClose: load }),
      }) : null,
      attention > 0 ? appAlert({
        kind: 'warning',
        icon: 'notifications_active_outlined',
        title: s.needsAttention,
        text: s.rolesHomeHint,
        child: h('div.alert-chips', cards.filter((r) => r.alerts > 0).map((r) => h('button.alert-chip', {
          type: 'button',
          onclick: () => ctx.openScreen('role-control', { role: r.role, onClose: load }),
        }, icon(roleIcon(r.role)), `${s.roleLabel(r.role)}  ${r.alerts}`))),
      }) : null,
      online.length ? dashCard({
        title: s.dashOnlineByRole,
        icon: 'wifi_tethering_rounded',
        iconColor: 'var(--success)',
        action: rolesTab ? linkButton(s.rolesHome, () => ctx.selectTab(ctx.tabs.indexOf(rolesTab))) : null,
        child: topBars(online, s.insNoData),
      }) : null);

    el.replaceChildren(
      h('div.cmd-dash',
        hero,
        kpiStrip,
        flowStrip,
        deptSection,
        h('div.cmd-split', recentTableCard, sideCol)));
  };

  const load = async () => {
    const [c, sm] = await Promise.allSettled([
      api.get('/api/admin/roles'),
      api.get('/api/dashboard/summary', null, { background: true }),
    ]);
    if (c.status === 'fulfilled') cards = c.value;
    if (sm.status === 'fulfilled') summary = sm.value;
    draw();
  };

  draw();
  await load();
  const timer = setInterval(load, 30000);
  return () => clearInterval(timer);
}
