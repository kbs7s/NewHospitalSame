// The Admin's home (app/lib/screens/admin_home_screen.dart): the greeting,
// what waits, today's four numbers and who is online in the summary
// column; a button for every department and the latest patients.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, icon } from '../ui.js';
import { state, hospitalName } from '../state.js';
import { summaryLayout, dashTop, appAlert, kpiGrid, kpi, dayTrend, quickGrid, quickButton, dashCard, linkButton, dashTable, dashTag, topBars } from '../dash.js';
import { patientStatus, roleIcon, roomText } from '../patient_status.js';

const DEPT_METRIC = {
  patients: ['Reception', 'registrationsToday'], floor: ['Nurse', 'inHospital'], clinic: ['Doctor', 'inSurgery'],
  theatre: ['Theatre', 'inTheatre'], pharmacy: ['Pharmacist', 'rxToday'], lab: ['Lab', 'pendingOrders'],
  imaging: ['Radiology', 'pendingExams'], blood: ['Lab', 'bloodCheckDone'], billing: ['Billing', 'unpaidInvoices'],
  accounts: ['Accountant', 'sheetsToday'], letters: ['Writer', 'lettersToday'], insurance: ['Insurance', 'casesToday'],
};

export function greetingTitle(name) {
  const hr = new Date().getHours();
  return hr < 12 ? s.goodMorning(name) : hr < 17 ? s.goodAfternoon(name) : s.goodEvening(name);
}

/** BackupWarning (dashboard_summary_screen.dart) */
export function backupWarning(openScreen) {
  const el = h('div');
  api.get('/api/backup/status').then((st) => {
    if (!st || (st.failed !== true && st.stale !== true)) return;
    const failed = st.failed === true;
    const tone = failed ? 'surgery' : 'warning';
    el.append(h('div.backup-warn', {
      style: { background: `var(--${tone}-tint)`, color: `var(--${tone})` },
      onclick: () => openScreen('admin-backup'),
    }, icon('warning_amber_rounded'),
    h('span', failed ? s.backupFailedAt(fmtDateTime(st.lastErrorAt)) : (st.lastSuccessAt == null ? s.backupNever : s.backupStale)),
    h('small', s.backups), icon('chevron_right_rounded')));
  }).catch(() => {});
  return el;
}

export async function render(el, ctx) {
  let cards = [];
  let summary = null;
  const openPatient = (p) => ctx.openScreen('patient', { pid: p.pid });

  const draw = () => {
    const card = (role) => cards.find((r) => r.role === role);
    const count = (k) => (summary && summary[k] != null ? summary[k] : 0);
    const inHospital = count('totalActive');
    const attention = cards.reduce((n, r) => n + (r.alerts || 0), 0);
    const changes = card('Admin')?.metrics?.changesWaiting || 0;
    const registrations = card('Reception')?.series?.registrationsToday;
    const caption = (g) => {
      const [role, key] = DEPT_METRIC[g.id] || ['', ''];
      const v = card(role)?.metrics?.[key];
      if (v == null) return s.dashPages(g.tabs.length);
      return `${s.roleMetric(key)}: ${key === 'bloodCheckDone' ? (v === 1 ? s.yes : s.no) : v}`;
    };
    const online = cards.filter((r) => r.users > 0).map((r) => [s.roleLabel(r.role), r.online]).sort((a, b) => b[1] - a[1]);
    const recent = (summary && summary.recent) || [];
    const patientsG = ctx.groups.find((g) => g.id === 'patients');
    const rolesTab = ctx.tabs.find((t) => t.screen === 'roles');

    const side = [
      dashTop({ title: greetingTitle(state.user.username), subtitle: `${hospitalName()}  ·  ${s.longDate(new Date())}`, pillLabel: s.statActive, pillValue: inHospital }),
      backupWarning(ctx.openScreen),
      changes > 0 ? appAlert({ kind: 'warning', icon: 'approval_outlined', title: s.approvalsTitle, text: s.approvalsWaiting(changes), action: s.reviewRequests, onAction: () => ctx.openScreen('approvals', { onClose: load }) }) : null,
      attention > 0 ? appAlert({
        kind: 'warning', icon: 'notifications_active_outlined', title: s.needsAttention, text: s.rolesHomeHint,
        child: h('div.alert-chips', cards.filter((r) => r.alerts > 0).map((r) => h('button.alert-chip', { type: 'button', onclick: () => ctx.openScreen('role-control', { role: r.role, onClose: load }) }, icon(roleIcon(r.role)), `${s.roleLabel(r.role)}  ${r.alerts}`))),
      }) : null,
      kpiGrid([
        kpi({ value: inHospital, label: s.statActive, detail: `${s.statRoomsAssigned}: ${count('assignedCount')}` }),
        kpi({ value: count('todayAdmissions'), label: s.statTodayAdmissions, detail: registrations ? dayTrend(registrations) : `${s.statTodayDischarges}: ${count('todayDischarges')}` }),
        kpi({ value: count('inSurgeryCount'), label: s.statInSurgery, detail: `${s.statTodayDischarges}: ${count('todayDischarges')}` }),
        kpi({ value: count('unassignedCount'), label: s.statAwaitingRoom, detail: `${s.statOccupiedRooms}: ${count('occupiedRooms')}` }),
      ]),
      online.length ? dashCard({
        title: s.dashOnlineByRole, icon: 'wifi_tethering_rounded', iconColor: 'var(--success)',
        action: rolesTab ? linkButton(s.rolesHome, () => ctx.selectTab(ctx.tabs.indexOf(rolesTab))) : null,
        child: topBars(online, s.insNoData),
      }) : null,
    ].filter(Boolean);

    const departments = ctx.groups.filter((g) => g.id !== 'admin');
    const main = [
      h('div',
        h('div.section-title', icon('apartment_rounded', 19), s.dashDepartments),
        quickGrid(departments.map((g) => quickButton({ icon: g.icon, label: g.title, caption: caption(g), onClick: () => ctx.selectGroup(g.id) })))),
      dashCard({
        title: s.recentAdmissions, icon: 'history_rounded',
        action: patientsG ? linkButton(s.tabPatientsTitle, () => ctx.selectGroup('patients')) : null,
        child: dashTable({
          columns: [s.fileNumber, s.patientName, s.date, s.room, s.status], flex: [2, 4, 3, 2, 3], empty: s.noPatientsYet,
          rows: recent.slice(0, 7).map((p) => {
            const st = patientStatus(p);
            return {
              onClick: () => openPatient(p),
              cells: [h('b.pid', p.pid), h('span', { style: { fontWeight: 600 } }, p.pName || '—'), p.dt || '—', roomText(p), dashTag(st.label, st.tone, st.icon)],
            };
          }),
        }),
      }),
    ];
    el.replaceChildren(summaryLayout(side, main));
  };

  const load = async () => {
    const [c, sm] = await Promise.allSettled([api.get('/api/admin/roles'), api.get('/api/dashboard/summary', null, { background: true })]);
    if (c.status === 'fulfilled') cards = c.value;
    if (sm.status === 'fulfilled') summary = sm.value;
    draw();
  };
  draw();
  await load();
  const timer = setInterval(load, 30000);
  return () => clearInterval(timer);
}
