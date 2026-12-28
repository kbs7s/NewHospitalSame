// Admin tools and the small Admin pages behind it:
// users, sign-in audit, Admin corrections, notification settings, doctors,
// the display board, imaging exams, WhatsApp recipients and log, data kept.
import { api } from '../api.js';
import { s, fmtDateTime, isArabic } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, fab, emptyState, spinner, field, select, confirmDialog } from '../ui.js';
import { state } from '../state.js';
import { statusBadge, sectionCard } from './patient_detail.js';
import { notificationIcon } from '../notifications.js';
import { modalityIcon } from '../imaging.js';

const soft = (c) => `color-mix(in srgb, ${c} 14%, transparent)`;
export const ROLES = ['Reception', 'Nurse', 'RoomManager', 'Doctor', 'ResidentDoctor', 'Lab', 'Radiology', 'Billing', 'Writer', 'Accountant', 'Insurance', 'Theatre', 'Pharmacist', 'Display', 'Admin'];

/** A page opened on top: the bar with back, then a centred column. */
export function adminPage(el, ctx, title, { maxWidth = 820, actions } = {}) {
  const body = h('div', { style: { maxWidth: `${maxWidth}px`, margin: '0 auto', padding: '16px 12px 96px', width: '100%' } });
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title), actions ? h('div.head-actions', actions) : null), body);
  return body;
}

/** A list row in a card: a round tinted avatar, title, subtitle, trailing buttons. */
export function tile({ color = 'var(--brand)', lead, title, subtitle, trailing, onClick, faded }) {
  return h('div.card.list-tile', { style: { cursor: onClick ? 'pointer' : null, marginBottom: '8px' }, onclick: onClick },
    h('span.room-avatar', { style: { background: soft(color), color, fontWeight: 800 } }, typeof lead === 'string' && lead.length <= 2 ? lead : icon(lead, 22)),
    h('div', { style: { flex: 1, minWidth: 0 } },
      h('b', { style: { display: 'block', color: faded ? 'var(--text-faint)' : null, textDecoration: faded ? 'line-through' : null } }, title),
      subtitle ? h('div.muted', { style: { fontSize: '13px', marginTop: '3px' } }, subtitle) : null),
    trailing ? h('div', { style: { display: 'flex', gap: '2px' }, onclick: (e) => e.stopPropagation() }, trailing) : null);
}

/** A paged list with Load more (LoadMoreButton). */
function pagedList(host, path, row, { empty, pageSize = 100 } = {}) {
  let items = [];
  let total = 0;
  let hasMore = false;
  let loading = false;
  const draw = () => put(host, !items.length ? h('div', { style: { height: '50vh' } }, empty) : [items.map(row),
    h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(items.length, total)), hasMore ? Object.assign(button(s.loadMore, { kind: 'outlined', small: true, onClick: more }), { disabled: loading }) : null)]);
  async function more() {
    loading = true;
    try { const p = await api.page(path, {}, items.length, pageSize); items = items.concat(p.items); total = p.total; hasMore = p.hasMore; } catch (e) { toast(s.couldNotLoad(e.message), 'error'); }
    loading = false; draw();
  }
  put(host, spinner());
  more();
}

export function render(el, ctx) {
  const pages = { 'admin-tools': hub, users, 'audit-log': auditLog, 'edit-log': editLog, 'notification-settings': notificationSettings, doctors, 'display-settings': displaySettings, 'rad-exams': radExams, 'wa-recipients': waRecipients, 'wa-log': waLog, retention };
  return pages[ctx.name](el, ctx);
}

// ---------------------------------------------------------------- the hub
function hub(el, ctx) {
  const go = (name, params = {}) => () => ctx.openScreen(name, params);
  // 1.38.0: an older database has no maintenance account; then the
  // Maintenance page is offered to the Admins, so one of them can take it.
  const u = state.user;
  if (u?.role === 'Admin' && !u.maintenance && state.maintenanceChecked !== u.id) {
    state.maintenanceChecked = u.id;
    state.maintenanceFree = false;
    api.get('/api/maintenance/status').then((st) => {
      if (st.exists || state.user?.id !== u.id) return;
      state.maintenanceFree = true;
      el.replaceChildren();
      hub(el, ctx);
    }).catch(() => {});
  }
  const T = (ic, title, hint, open) => ({ ic, title, hint, open });
  const groups = [
    [s.adminGroupPeople, [
      T('admin_panel_settings_outlined', s.rolesHome, s.rolesHomeHint, go('roles')),
      T('manage_accounts_outlined', s.manageUsers, s.manageUsersHint, go('users')),
      T('history_rounded', s.loginAudit, s.loginAuditHint, go('audit-log')),
      T('rule_rounded', s.editLog, s.editLogHint, go('edit-log')),
      T('notifications_active_outlined', s.notificationSettings, s.notificationSettingsHint, go('notification-settings')),
    ]],
    [s.adminGroupHospital, [
      T('local_hospital_outlined', s.hospitalProfile, s.hospitalProfileHint, go('hospital-profile')),
      T('meeting_room_outlined', s.manageRooms, s.manageRoomsHint, go('admin-rooms')),
      T('medical_information_outlined', s.manageDoctors, s.manageDoctorsHint, go('doctors')),
      T('description_outlined', s.patientDocuments, s.patientDocumentsHint, go('documents')),
      T('tv_rounded', s.displaySettings, s.displaySettingsHint, go('display-settings')),
    ]],
    [s.adminGroupClinical, [
      T('biotech_outlined', s.labTests, s.labTestsHint, go('lab', { page: 2 })),
      T('medical_information_outlined', s.radiologyWorklist, s.imagingHint, go('rad-orders')),
      T('list_alt_rounded', s.radiologyExams, s.radiologyExamsHint, go('rad-exams')),
      T('bloodtype_outlined', s.bloodBank, s.bloodBankHint, go('blood')),
      T('tune_rounded', s.bloodSettings, s.bloodSettingsHint, go('blood-settings')),
      T('receipt_long_outlined', s.bloodLog, s.bloodLogHint, go('blood-log')),
      T('upload_file_rounded', s.bloodImport, s.bloodImportHint, go('blood-import')),
      T('medication_outlined', s.missedDoses, s.missedDosesHint, go('missed-doses')),
    ]],
    [s.adminGroupBilling, [
      T('approval_outlined', s.approvalsTitle, s.approvalsHint, go('approvals')),
      T('space_dashboard_outlined', s.billingDashboard, s.awaitingApproval, go('billing-home')),
      T('receipt_long_outlined', s.tabInvoices, s.invoicesHint, go('invoices')),
      T('sell_outlined', s.priceList, s.priceListHint, go('prices')),
      T('health_and_safety_outlined', s.insuranceCompanies, s.insuranceCompaniesHint, go('insurers')),
      T('account_balance_wallet_outlined', s.billingReport, s.billingReportHint, go('billing-report')),
      T('table_chart_outlined', s.moneyReports, s.moneyReportsHint, go('money-reports')),
      T('point_of_sale_outlined', s.cashShifts, s.cashShiftsHint, go('shifts')),
      T('tune_rounded', s.billingSettings, s.billingSettingsHint, go('billing-settings')),
      T('history_edu_outlined', s.billingLog, s.billingLogHint, go('billing-log')),
    ]],
    [s.adminGroupAccounts, [
      T('calculate_outlined', s.accounts, s.accountsHint, go('accounts')),
      T('upload_file_rounded', s.accImport, s.accImportHint, go('acc-import')),
      T('history_rounded', s.accLog, s.accLogHint, go('acc-log')),
      T('health_and_safety_outlined', s.healthInsurance, s.insSearchHint, go('ins-home')),
      T('upload_file_rounded', s.insImport, s.insImportNever, go('ins-import')),
    ]],
    [s.adminGroupMessaging, [
      T('mail_outline_rounded', s.letters, s.lettersHint, go('letters')),
      T('draw_outlined', s.letterSettingsTitle, s.letterSettingsHint, go('letter-settings')),
      T('drive_folder_upload_outlined', s.importAccessTitle, s.importAccessHint, go('letter-import-access')),
      T('upload_file_rounded', s.htmlImportTitle, s.htmlImportHint, go('letter-import-html')),
      T('chat_outlined', s.whatsappRecipients, s.whatsappRecipientsHint, go('wa-recipients')),
      T('forum_outlined', s.whatsappLog, s.whatsappLogHint, go('wa-log')),
    ]],
    [s.adminGroupData, [
      T('query_stats_outlined', isArabic() ? 'لوحة الإدارة' : 'Management dashboard', isArabic() ? 'الدخول والخروج والإيرادات والتحصيل والمختبر والأشعة والعمليات شهرياً' : 'Admissions, revenue, collections, lab, imaging and operations by month', go('management')),
      T('insights_outlined', s.reports, s.reportsHint, go('reports')),
      T('security_outlined', isArabic() ? 'مركز الأمان' : 'Security Center', isArabic() ? 'حالة كل حماية، الإغلاق الطارئ، المفاتيح، اختبار الاسترجاع، سجل الأمان' : 'Every protection\'s state, lockdown, keys, restore test, security log', go('security-center')),
      T('cloud_outlined', 'Firebase', isArabic() ? 'نسخ احتياطية مشفرة خارج المستشفى، وتنبيهات الهاتف دون بيانات المرضى' : 'Encrypted backup copies off-site, and phone alerts without patient data', go('cloud-settings')),
      T('backup_outlined', s.backups, s.backupsHint, go('admin-backup')),
      T('print_outlined', s.printingAndPdfs, s.printingAndPdfsHint, go('admin-printing')),
      T('auto_delete_outlined', s.dataKept, s.dataKeptToolHint, go('retention')),
      T('bug_report_outlined', s.errorLog, s.errorLogHint, go('error-log')),
      // 1.38.0: the maintenance account's own page (an older database: any
      // Admin sees it, to make their account the maintenance account).
      state.user?.maintenance || (state.maintenanceFree && state.maintenanceChecked === state.user?.id)
        ? T('construction_rounded', isArabic() ? 'الصيانة' : 'Maintenance', isArabic() ? 'الخادم وقاعدة البيانات وسجل الخادم؛ لحساب الصيانة فقط' : 'Server, database and server log; for the maintenance account only', go('maintenance'))
        : null,
    ].filter(Boolean)],
  ];
  const body = adminPage(el, ctx, s.adminTools, { maxWidth: 900 });
  body.style.padding = '20px';
  put(body, groups.map(([title, tools]) => [
    h('div', { style: { color: 'var(--text-muted)', fontWeight: 800, fontSize: '13px', margin: '0 4px 8px' } }, title),
    h('div.tool-grid', tools.map((t) => h('button.card.tool-card', { type: 'button', onclick: t.open },
      h('span.tool-icon', icon(t.ic, 24)),
      h('div', { style: { flex: 1, minWidth: 0, textAlign: 'start' } }, h('b', { style: { display: 'block' } }, t.title), h('div.muted', { style: { fontSize: '12.5px', marginTop: '2px' } }, t.hint)),
      icon('chevron_right_rounded', 22, 'var(--text-faint)')))),
    h('div', { style: { height: '24px' } }),
  ]));
}

// ---------------------------------------------------------------- users
function users(el, ctx) {
  const body = adminPage(el, ctx, s.manageUsers);
  const colorOf = (r) => ({ Admin: 'var(--brand)', Doctor: 'var(--surgery)', Nurse: 'var(--floor)', Reception: 'var(--warning)', Billing: 'var(--success)', Lab: 'var(--floor)', Writer: 'var(--brand)' })[r] || 'var(--text-muted)';
  async function editor(existing) {
    const username = field(s.username, { value: existing?.username || '', readOnly: !!existing });
    const password = field(existing ? s.newPasswordOptional : s.password, { type: 'password', autocomplete: 'new-password' });
    let role = ROLES.includes(existing?.role) ? existing.role : 'Reception';
    const roleSel = select(s.role, ROLES.map((r) => [r, s.roleLabel(r)]), { value: role, onChange: (v) => { role = v; } });
    const ok = await dialog({
      title: existing ? s.editUser : s.addUser,
      content: () => h('div', { style: { width: '380px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '14px' } }, username,
        h('div', password, existing ? h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, s.resetPasswordHint) : null), roleSel),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(existing ? s.save : s.add, { onClick: () => close(true) })],
    });
    if (!ok) return;
    try {
      if (!existing) {
        if (!username.input.value.trim() || !password.input.value) { toast(s.usernamePasswordRequired, 'warning'); return; }
        await api.post('/api/users', { username: username.input.value.trim(), password: password.input.value, role });
      } else {
        const b = {};
        if (role !== existing.role) b.role = role;
        if (password.input.value) b.password = password.input.value;
        await api.put(`/api/users/${existing.id}`, b);
      }
      load();
    } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
  }
  async function remove(u) {
    if (!(await confirmDialog(s.deleteUserQ(u.username), s.deleteUserBody, { ok: s.delete, danger: true }))) return;
    try { await api.del(`/api/users/${u.id}`); load(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }
  async function load() {
    let list;
    try { list = await api.get('/api/users'); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); list = []; }
    put(body, !list.length ? h('div', { style: { height: '50vh' } }, emptyState('group_outlined', s.noUsers)) : list.map((u) => {
      const me = state.user?.id === u.id;
      return tile({
        color: colorOf(u.role), lead: (u.username || '?').slice(0, 1).toUpperCase(),
        title: h('span', { style: { display: 'inline-flex', alignItems: 'center', gap: '8px' } }, u.username, me ? statusBadge(s.you, 'neutral', { dense: true }) : null,
          u.maintenance ? statusBadge(isArabic() ? 'الصيانة' : 'Maintenance', 'warning', { dense: true }) : null),
        subtitle: statusBadge(s.roleLabel(u.role), u.role === 'Doctor' ? 'surgery' : u.role === 'Billing' ? 'success' : u.role === 'Reception' ? 'warning' : ['Nurse', 'Lab'].includes(u.role) ? 'floor' : ['Admin', 'Writer'].includes(u.role) ? 'brand' : 'neutral', { dense: true }),
        trailing: [iconButton('edit_outlined', { title: s.edit, onClick: () => editor(u) }), me ? null : iconButton('delete_outline_rounded', { title: s.delete, onClick: () => remove(u) })],
      });
    }));
  }
  el.append(fab(s.addUser, 'person_add_alt_1_rounded', () => editor()));
  put(body, spinner());
  load();
}

// ---------------------------------------------------------------- logs
function auditLog(el, ctx) {
  const body = adminPage(el, ctx, s.loginAudit);
  pagedList(body, '/api/audit', (e) => {
    const ok = e.status === 'SUCCESS';
    const locked = e.status === 'LOCKED';
    const color = ok ? 'var(--success)' : 'var(--surgery)';
    return tile({ color, lead: ok ? 'login_rounded' : locked ? 'lock_clock_rounded' : 'block_rounded', title: e.username || '', subtitle: fmtDateTime(e.timestamp),
      trailing: statusBadge(ok ? s.loginSuccess : locked ? s.loginLocked : s.loginFailed, ok ? 'success' : 'surgery', { dense: true }) });
  }, { empty: emptyState('history_rounded', s.noDataYet) });
}

function editLog(el, ctx) {
  const body = adminPage(el, ctx, s.editLog);
  put(body, spinner());
  api.page('/api/audit/edits', {}, 0, 200).then(({ items }) => put(body, !items.length ? h('div', { style: { height: '50vh' } }, emptyState('rule_rounded', s.noEditLog))
    : items.map((e) => h('div.card.list-tile', { style: { marginBottom: '8px' } }, icon('rule_rounded', 24, 'var(--brand)'),
      h('div', { style: { flex: 1 } }, h('b', { style: { display: 'block' } }, `${s.editArea(String(e.area))}  ·  ${e.ref ?? ''}`),
        h('div.muted', { style: { fontSize: '13px' } }, `${e.details ?? ''}  ·  ${s.byUser(String(e.username))}  ·  ${fmtDateTime(e.at)}`))))))
    .catch((e) => put(body, h('div.empty', s.couldNotLoad(e.message))));
}

function waLog(el, ctx) {
  const body = adminPage(el, ctx, s.whatsappLog);
  pagedList(body, '/api/whatsapp/log', (e) => h('div.card.card-pad', { style: { display: 'flex', gap: '12px', alignItems: 'flex-start', marginBottom: '8px' } },
    h('span.room-avatar', { style: { background: 'var(--success-tint)', color: 'var(--success)' } }, icon('chat_rounded', 22)),
    h('div', { style: { flex: 1, minWidth: 0 } },
      h('b', { dir: 'ltr', style: { display: 'block', textAlign: 'start' } }, e.recipientNumber || ''),
      h('div.muted', { style: { fontSize: '13px', lineHeight: 1.5, marginTop: '4px', whiteSpace: 'pre-line' } }, e.message || ''),
      h('div.faint', { style: { fontSize: '11.5px', marginTop: '6px' } }, [fmtDateTime(e.timestamp), e.sentBy ? s.byUser(e.sentBy) : null].filter(Boolean).join('  ·  ')))),
  { empty: emptyState('forum_outlined', s.noWhatsappSent) });
}

// ---------------------------------------------------------------- notification settings
function notificationSettings(el, ctx) {
  const body = adminPage(el, ctx, s.notificationSettings, { maxWidth: 760 });
  const draw = (types) => put(body, h('div.muted', { style: { fontSize: '12.5px', marginBottom: '8px' } }, s.notificationsLanOnly),
    types.map((t) => {
      const cb = h('input', { type: 'checkbox' });
      cb.checked = t.enabled === true;
      cb.onchange = async () => {
        try { draw((await api.put('/api/notifications/settings', { [t.type]: cb.checked })).types); } catch (e) { cb.checked = !cb.checked; toast(s.actionFailed(e.message), 'error'); }
      };
      return h('label.card', { style: { display: 'flex', alignItems: 'center', gap: '14px', padding: '12px 16px', marginBottom: '6px', cursor: 'pointer' } },
        icon(notificationIcon(String(t.type)), 24, 'var(--brand)'),
        h('div', { style: { flex: 1 } }, h('div', { style: { fontWeight: 600 } }, s.notificationTitle(String(t.type))), h('div.muted', { style: { fontSize: '12.5px' } }, (t.roles || []).map((r) => s.roleLabel(String(r))).join(' · '))),
        h('span.switch', cb, h('span.switch-track')));
    }));
  put(body, spinner());
  api.get('/api/notifications/settings').then((r) => draw(r.types)).catch((e) => put(body, h('div.empty', s.couldNotLoad(e.message))));
}

// ---------------------------------------------------------------- doctors
function doctors(el, ctx) {
  const body = adminPage(el, ctx, s.manageDoctors);
  async function editor(existing) {
    const name = field(s.doctorName, { value: existing?.name || '' });
    let type = existing?.type || 'surgeon';
    const typeSel = select(s.specialty, ['surgeon', 'anesthesia', 'both'].map((t) => [t, s.doctorTypeLabel(t)]), { value: type, onChange: (v) => { type = v; } });
    const user = existing ? field(s.doctorSignInNotify, { value: existing.username || '', dir: 'ltr' }) : null;
    // 1.32.0: the new-patient WhatsApp message goes straight to this doctor.
    const wa = field(isArabic() ? 'رقم واتساب (مثل 07701234567)' : 'WhatsApp number (e.g. 07701234567)', { value: existing?.whatsapp || '', dir: 'ltr', type: 'tel' });
    const ok = await dialog({
      title: existing ? s.editDoctor : s.addDoctor,
      content: () => h('div', { style: { width: '380px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '14px' } }, name, typeSel,
        h('div', wa, h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, isArabic() ? 'يصل للطبيب رسالة واتساب عند تسجيل مريض جديد باسمه.' : 'The doctor gets a WhatsApp message when a new patient is registered under their name.')),
        user ? h('div', user, h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, s.doctorSignInNotifyHint)) : null),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
    });
    if (!ok || !name.input.value.trim()) return;
    try {
      if (!existing) await api.post('/api/doctors', { name: name.input.value.trim(), type, whatsapp: wa.input.value.trim() });
      else {
        const b = { name: name.input.value.trim(), type, whatsapp: wa.input.value.trim() };
        if (user.input.value.trim() !== (existing.username || '')) b.username = user.input.value.trim();
        await api.put(`/api/doctors/${existing.id}`, b);
      }
      load();
    } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
  }
  const toggle = async (d) => { try { await api.put(`/api/doctors/${d.id}`, { active: !d.active }); load(); } catch (e) { toast(s.actionFailed(e.message), 'error'); } };
  async function load() {
    let list;
    try { list = await api.get('/api/doctors', { includeInactive: 'true' }); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); list = []; }
    put(body, !list.length ? h('div', { style: { height: '50vh' } }, emptyState('medical_information_outlined', s.noDoctors, s.noDoctorsHint)) : list.map((d) => tile({
      color: d.active ? 'var(--brand)' : 'var(--text-faint)', lead: 'medical_information_outlined', title: d.name, faded: !d.active,
      subtitle: h('span', { style: { display: 'inline-flex', gap: '6px', alignItems: 'center' } }, statusBadge(s.doctorTypeLabel(d.type), 'floor', { dense: true }), d.active ? null : statusBadge(s.hidden, 'neutral', { dense: true }),
        d.whatsapp ? h('span', { dir: 'ltr', style: { display: 'inline-flex', gap: '3px', alignItems: 'center', color: 'var(--success)', fontSize: '12.5px' } }, icon('chat_rounded', 14), '+' + d.whatsapp) : null),
      trailing: [iconButton('edit_outlined', { title: s.edit, onClick: () => editor(d) }), iconButton(d.active ? 'visibility_off_outlined' : 'visibility_outlined', { title: d.active ? s.hideFromList : s.showInList, onClick: () => toggle(d) })],
    })));
  }
  el.append(fab(s.addDoctor, 'add_rounded', () => editor()));
  put(body, spinner());
  load();
}

// ---------------------------------------------------------------- display board
function displaySettings(el, ctx) {
  const body = adminPage(el, ctx, s.displaySettings, { maxWidth: 640 });
  let available = ['name', 'room', 'doctor', 'status', 'admitted'];
  let columns = new Set();
  let seconds = 15;
  let saving = false;
  function draw() {
    const save = button(s.save, { icon: 'check_rounded', onClick: async () => {
      saving = true; draw();
      try { await api.put('/api/display/settings', { columns: available.filter((c) => columns.has(c)), pageSeconds: seconds }); toast(s.saved, 'success'); } catch (e) { toast(e.message, 'error'); }
      saving = false; draw();
    } });
    save.disabled = saving || !columns.size;
    put(body, h('div.card.card-pad', { style: { display: 'flex', flexDirection: 'column', gap: '4px' } },
      h('b', { style: { fontSize: '16px', marginBottom: '6px' } }, s.displayColumnsLabel),
      available.map((c) => { const cb = h('input', { type: 'checkbox' }); cb.checked = columns.has(c); cb.onchange = () => { if (cb.checked) columns.add(c); else columns.delete(c); draw(); }; return h('label.check-row', cb, h('span', s.displayColumn(c))); }),
      h('div.muted', { style: { fontSize: '12.5px' } }, s.displayColumnsNote),
      h('div', { style: { height: '16px' } }),
      h('div.muted', { style: { fontWeight: 700, fontSize: '12.5px' } }, s.displayPageSeconds),
      h('div.stepper', { style: { display: 'inline-flex', alignItems: 'center', gap: '6px' } },
        iconButton('remove_rounded', { onClick: () => { seconds = Math.max(5, seconds - 1); draw(); } }), h('b', { style: { minWidth: '36px', textAlign: 'center' } }, String(seconds)), iconButton('add_rounded', { onClick: () => { seconds = Math.min(120, seconds + 1); draw(); } })),
      h('div', { style: { display: 'flex', justifyContent: 'flex-end', marginTop: '16px' } }, save)));
  }
  put(body, spinner());
  api.get('/api/display/settings').then((r) => { available = (r.available || available).map(String); columns = new Set((r.columns || []).map(String)); seconds = r.pageSeconds || 15; draw(); })
    .catch((e) => put(body, h('div.empty', s.couldNotLoad(e.message))));
}

// ---------------------------------------------------------------- imaging exams
function radExams(el, ctx) {
  const body = adminPage(el, ctx, s.radiologyExams, { maxWidth: 760 });
  const label = (e) => (isArabic() && e.nameAr ? e.nameAr : e.name);
  async function editor(e) {
    const name = field(s.examNameEn, { value: e?.name || '', dir: 'ltr' });
    const nameAr = field(s.examNameAr, { value: e?.nameAr || '', dir: 'rtl' });
    let modality = e?.modality || 'xray';
    const mod = select(s.modalityLabel, ['xray', 'us', 'ct', 'mri', 'other'].map((m) => [m, s.modality(m)]), { value: modality, onChange: (v) => { modality = v; } });
    const part = field(s.bodyPart, { value: e?.bodyPart || '' });
    const active = h('input', { type: 'checkbox' });
    active.checked = e?.active ?? true;
    const err = h('div', { style: { color: 'var(--surgery)', fontSize: '12.5px' } });
    await dialog({
      title: e ? s.editExam : s.addExam,
      content: () => h('div', { style: { width: '420px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '14px' } }, name, err, nameAr, mod, part,
        e ? h('label.switch-row', h('span', s.showInList), h('span.switch', active, h('span.switch-track'))) : null),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close() }), button(s.save, { onClick: async () => {
        if (!name.input.value.trim()) { err.textContent = s.required; return; }
        const f = { name: name.input.value.trim(), nameAr: nameAr.input.value.trim() || null, modality, bodyPart: part.input.value.trim() || null, active: active.checked };
        try { if (e) await api.put(`/api/radiology/exams/${e.id}`, f); else await api.post('/api/radiology/exams', f); close(); load(); } catch (x) { err.textContent = x.message; }
      } })],
    });
  }
  async function load() {
    let list;
    try { list = await api.get('/api/radiology/exams', { includeInactive: 'true' }); } catch { list = []; }
    put(body, list.map((e) => h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px' }, onclick: () => editor(e) },
      icon(modalityIcon(e.modality), 24, e.active ? 'var(--brand)' : 'var(--text-faint)'),
      h('div', { style: { flex: 1 } }, h('div', { style: { fontWeight: 700, color: e.active ? null : 'var(--text-muted)' } }, label(e)),
        h('div.muted', { style: { fontSize: '13px' } }, [s.modality(e.modality), e.bodyPart, isArabic() ? e.name : e.nameAr, e.active ? null : s.inactive].filter(Boolean).join('  ·  '))))));
  }
  el.append(fab(s.addExam, 'add_rounded', () => editor()));
  put(body, spinner());
  load();
}

// ---------------------------------------------------------------- WhatsApp recipients
function waRecipients(el, ctx) {
  const body = adminPage(el, ctx, s.whatsappRecipients);
  async function editor(r) {
    const label = field(s.recipientLabel, { value: r?.label || '' });
    const phone = field(s.phoneNumber, { value: r?.phoneNumber || '', type: 'tel', dir: 'ltr', placeholder: '9647701234567' });
    const ok = await dialog({
      title: r ? s.editRecipient : s.addRecipient,
      content: () => h('div', { style: { width: '380px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '14px' } }, label, h('div', phone, h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, s.phoneWithCountryCode))),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
    });
    if (!ok || !label.input.value.trim() || !phone.input.value.trim()) return;
    try {
      const b = { label: label.input.value.trim(), phoneNumber: phone.input.value.trim() };
      if (r) await api.put(`/api/whatsapp/recipients/${r.id}`, b); else await api.post('/api/whatsapp/recipients', b);
      load();
    } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
  }
  const toggle = async (r) => { try { await api.put(`/api/whatsapp/recipients/${r.id}`, { active: !r.active }); load(); } catch (e) { toast(s.actionFailed(e.message), 'error'); } };
  async function load() {
    let list;
    try { list = await api.get('/api/whatsapp/recipients', { includeInactive: 'true' }); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); list = []; }
    put(body, !list.length ? h('div', { style: { height: '50vh' } }, emptyState('chat_outlined', s.noRecipients, s.noRecipientsHint)) : list.map((r) => tile({
      color: r.active ? 'var(--success)' : 'var(--text-faint)', lead: 'chat_rounded', title: r.label, faded: !r.active,
      subtitle: h('span', { style: { display: 'inline-flex', gap: '8px', alignItems: 'center' } }, h('span', { dir: 'ltr' }, r.phoneNumber), r.active ? null : statusBadge(s.hidden, 'neutral', { dense: true })),
      trailing: [iconButton('edit_outlined', { title: s.edit, onClick: () => editor(r) }), iconButton(r.active ? 'notifications_off_outlined' : 'notifications_active_outlined', { title: r.active ? s.pause : s.resume, onClick: () => toggle(r) })],
    })));
  }
  el.append(fab(s.addRecipient, 'add_rounded', () => editor()));
  put(body, spinner());
  load();
}

// ---------------------------------------------------------------- data kept
function retention(el, ctx) {
  const body = adminPage(el, ctx, s.dataKept, { maxWidth: 640 });
  const RECORDS = new Set(['patientMovements', 'billingAudit']);
  const inputs = {};
  let busy = false;
  function show(data) {
    const last = data.lastRun;
    const removed = Object.values(last?.deleted || {}).reduce((a, v) => a + Number(v || 0), 0);
    const run = async (call, done) => {
      busy = true;
      try { show(await call()); toast(done, 'success'); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
      busy = false;
    };
    const save = button(s.save, { icon: 'check_rounded', onClick: () => {
      const days = {};
      for (const [k, i] of Object.entries(inputs)) {
        const d = Number(i.value.trim());
        if (!/^\d+$/.test(i.value.trim()) || d > 36500) { toast(s.invalidDays, 'warning'); return; }
        days[k] = d;
      }
      run(() => api.put('/api/settings/retention', days), s.saved);
    } });
    const now = button(s.cleanUpNow, { kind: 'outlined', icon: 'cleaning_services_outlined', onClick: () => run(() => api.post('/api/settings/retention/run', {}), s.saved) });
    save.disabled = now.disabled = busy;
    put(body, h('div.muted', s.dataKeptHint), h('div', { style: { height: '12px' } }),
      sectionCard({ title: s.dataKept, icon: 'auto_delete_outlined', children: data.rules.map((r) => {
        const i = inputs[r.key] = h('input', { type: 'text', inputMode: 'numeric', placeholder: ' ', value: String(r.days) });
        return h('div', { style: { display: 'flex', gap: '12px', alignItems: 'flex-start', marginBottom: '14px' } },
          h('div', { style: { flex: 1 } }, h('div', { style: { fontWeight: 600 } }, s.retentionLabel(r.key)), h('div.muted', { style: { fontSize: '12.5px' } }, r.days === 0 ? s.keptForever : s.keptForDays(r.days)),
            RECORDS.has(r.key) ? h('div', { style: { color: 'var(--warning)', fontSize: '12px' } }, s.clinicalRecordNote) : null),
          h('label.field', { style: { width: '120px' } }, i, h('span.field-label', s.daysLabel)));
      }) }),
      h('div.muted', { style: { fontSize: '13px', margin: '12px 0 16px' } }, last == null ? s.notCleanedYet : s.lastCleanUp(fmtDateTime(last.at), removed)),
      h('div', { style: { display: 'flex', gap: '8px', flexWrap: 'wrap' } }, save, now));
  }
  put(body, spinner());
  api.get('/api/settings/retention').then(show).catch((e) => put(body, h('div', { style: { color: 'var(--surgery)', textAlign: 'center', padding: '40px' } }, s.couldNotLoad(e.message))));
}
