// Roles (admin_roles_screen.dart): a card per role with its people, who is
// online and today's numbers; one role's control page (users, access
// switches, notifications, view as this role); the approvals page
// (approvals_screen.dart); and the Overview tab (dashboard_summary_screen.dart).
import { api } from '../api.js';
import { s, fmtDateTime, isArabic } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, emptyState, spinner, field } from '../ui.js';
import { state, hospitalName, money } from '../state.js';
import { statusBadge, sectionCard } from './patient_detail.js';
import { summaryLayout, dashTop, appAlert, kpiGrid, kpi, dayTrend, dashTag } from '../dash.js';
import { roleIcon } from '../patient_status.js';
import { greetingTitle, backupWarning } from './admin_home.js';
import { patientCard, cardGrid } from '../patient_card.js';
import { insMoney } from '../insurance.js';
import { accMoney } from '../accounts.js';

const soft = (c) => `color-mix(in srgb, ${c} 14%, transparent)`;
const UP_IS_BAD = new Set(['overdueTasks', 'openErrors', 'noRoom', 'waitingForRoom', 'pendingOrders', 'pendingExams', 'unpaidInvoices', 'lockedAccounts', 'changesWaiting']);
const head = (ctx, title, actions) => (ctx.layer ? h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title), actions ? h('div.head-actions', actions) : null) : null);

export function render(el, ctx) {
  if (ctx.name === 'role-control') return control(el, ctx);
  if (ctx.name === 'approvals') return approvals(el, ctx);
  if (ctx.name === 'overview') return overview(el, ctx);
  return roles(el, ctx);
}

// ---------------------------------------------------------------- every role
function roles(el, ctx) {
  const h1 = head(ctx, s.rolesHome);
  if (h1) el.append(h1);
  const host = h('div', { style: { flex: 1 } });
  el.append(host);
  const open = (role) => ctx.openScreen('role-control', { role, onClose: load });
  function draw(cards) {
    const total = cards.reduce((n, r) => n + r.users, 0);
    const online = cards.reduce((n, r) => n + r.online, 0);
    const attention = cards.reduce((n, r) => n + r.alerts, 0);
    const restricted = cards.reduce((n, r) => n + (r.restricted || 0), 0);
    const day = [['Reception', 'registrationsToday'], ['Doctor', 'inSurgery'], ['Lab', 'resultsToday'], ['Radiology', 'reportsToday'], ['Writer', 'lettersToday'], ['Insurance', 'casesToday']]
      .map(([role, key]) => { const r = cards.find((c) => c.role === role); return r && r.metrics?.[key] != null ? { role, key, v: r.metrics[key], series: r.series?.[key] } : null; }).filter(Boolean);
    put(host, h('div.page-pad', summaryLayout([
      dashTop({ title: greetingTitle(state.user?.username || ''), subtitle: `${s.longDate(new Date())}  ·  ${s.rolesDaySummary(online, attention)}` }),
      kpiGrid([kpi({ value: total, label: s.rolesTotalUsers }), kpi({ value: online, label: s.rolesOnlineNow }), kpi({ value: attention, label: s.needsAttention }), kpi({ value: restricted, label: s.rolesRestricted })]),
      day.length ? [h('b', { style: { fontSize: '16px', display: 'block', margin: '8px 0' } }, s.hospitalToday),
        kpiGrid(day.map((d) => kpi({ value: d.v, label: `${s.roleMetric(d.key)} · ${s.roleLabel(d.role)}`, detail: dayTrend(d.series, !UP_IS_BAD.has(d.key)) })))] : null,
      attention > 0 ? appAlert({ kind: 'warning', icon: 'notifications_active_outlined', title: s.needsAttention, text: s.rolesHomeHint,
        child: h('div.alert-chips', cards.filter((r) => r.alerts > 0).map((r) => h('button.alert-chip', { type: 'button', onclick: () => open(r.role) }, icon(roleIcon(r.role)), `${s.roleLabel(r.role)}  ${r.alerts}`))) }) : null,
    ], h('div.role-grid', cards.map((r) => h('button.card.role-card', { type: 'button', onclick: () => open(r.role) },
      h('div', { style: { display: 'flex', alignItems: 'center', gap: '10px' } },
        h('span', { style: { width: '38px', height: '38px', borderRadius: '10px', background: 'var(--brand-soft)', color: 'var(--brand)', display: 'flex', alignItems: 'center', justifyContent: 'center', flex: 'none' } }, icon(roleIcon(r.role), 22)),
        h('b', { style: { flex: 1, fontSize: '16px', textAlign: 'start', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' } }, s.roleLabel(r.role)),
        r.alerts > 0 ? h('span', { style: { display: 'inline-flex', alignItems: 'center', gap: '2px', color: 'var(--surgery)' } }, icon('notifications_active_outlined', 20), h('span.count-badge', String(r.alerts))) : null),
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '6px', margin: '10px 0' } },
        statusBadge(s.roleUsers(r.users), 'brand', { dense: true, ic: 'people_outline' }), statusBadge(s.roleOnline(r.online), r.online > 0 ? 'success' : 'neutral', { dense: true, dot: true }),
        r.disabled > 0 ? statusBadge(s.roleDisabledUsers(r.disabled), 'neutral', { dense: true }) : null, r.restricted > 0 ? statusBadge(s.roleRestricted(r.restricted), 'warning', { dense: true }) : null),
      Object.entries(r.metrics || {}).map(([k, v]) => h('div', { style: { display: 'flex', alignItems: 'center', padding: '1.5px 0' } },
        h('span.muted', { style: { flex: 1, fontSize: '13px', textAlign: 'start', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' } }, s.roleMetric(k)),
        k === 'bloodCheckDone' ? icon(v === 1 ? 'check_circle_rounded' : 'cancel_rounded', 18, v === 1 ? 'var(--success)' : 'var(--surgery)') : h('b', String(v))))))))));
  }
  async function load() {
    try { draw(await api.get('/api/admin/roles')); } catch (e) {
      if (e.status === 404) put(host, h('div', { style: { height: '60vh' } }, emptyState('system_update_alt_rounded', s.needsServer112)));
      else if (!host.firstChild || host.querySelector('.spinner')) put(host, h('div.empty', s.couldNotLoad(e.message)));
    }
  }
  put(host, spinner());
  load();
  const timer = setInterval(() => { if (!document.hidden) load(); }, 30000);
  return () => clearInterval(timer);
}

// ---------------------------------------------------------------- one role
function control(el, ctx) {
  const role = ctx.params.role;
  let d = null;
  let tab = 0;
  let busy = false;
  const preview = async () => {
    try {
      const r = await api.post('/api/admin/preview', { role });
      window.open(`${location.pathname}?preview=${encodeURIComponent(r.token)}`, '_blank');
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  };
  el.append(head(ctx, s.roleLabel(role), role !== 'Admin' ? button(s.viewAsRole, { kind: 'text', icon: 'visibility_outlined', onClick: preview }) : null) || h('div'));
  const tabsHost = h('div');
  const body = h('div', { style: { maxWidth: '900px', margin: '0 auto', padding: '16px', width: '100%' } });
  el.append(tabsHost, body);
  async function load() {
    try { d = await api.get(`/api/admin/roles/${role}`); draw(); } catch (e) { if (!d) put(body, h('div.empty', s.couldNotLoad(e.message))); }
  }
  async function run(fn, done) {
    busy = true; draw();
    try { await fn(); if (done) toast(done, 'success'); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    busy = false;
    await load();
  }
  async function userDialog(username) {
    const name = field(s.username, { value: username || '', readOnly: !!username });
    const pass = field(s.password, { type: 'password', autocomplete: 'new-password' });
    const err = h('div', { style: { color: 'var(--surgery)', fontSize: '12.5px' } });
    return dialog({
      title: username ? s.resetPassword : s.addUserToRole,
      content: () => h('div', { style: { width: '380px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '14px' } }, name, pass, err),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.save, { onClick: () => {
        if (!name.input.value.trim() || pass.input.value.length < 4) { err.textContent = s.usernamePasswordRequired; return; }
        close([name.input.value.trim(), pass.input.value]);
      } })],
    });
  }
  function userMenu(u, anchor) {
    document.querySelectorAll('.menu.role-user-menu').forEach((m) => m.remove());
    const item = (label, fn) => h('button.menu-item', { type: 'button', onclick: () => { menu.remove(); fn(); } }, h('span', label));
    const menu = h('div.menu.role-user-menu',
      item(s.resetPassword, async () => { const r = await userDialog(u.username); if (r) run(() => api.put(`/api/users/${u.id}`, { password: r[1] }), s.saved); }),
      item(s.signOutNow, () => run(async () => { const r = await api.post(`/api/admin/users/${u.id}/signout`, {}); toast(s.signedOutN(Number(r?.signedOut || 0))); })),
      u.id !== state.user?.id ? item(u.disabled ? s.enableUser : s.disableUser, () => run(() => api.post(`/api/admin/users/${u.id}/disable`, { disabled: !u.disabled }))) : null);
    const r = anchor.getBoundingClientRect();
    Object.assign(menu.style, { position: 'fixed', top: `${r.bottom + 4}px`, [isArabic() ? 'left' : 'right']: `${isArabic() ? r.left : window.innerWidth - r.right}px`, zIndex: 300 });
    document.body.append(menu);
    setTimeout(() => document.addEventListener('click', function off(e) { if (!menu.contains(e.target)) { menu.remove(); document.removeEventListener('click', off); } }), 0);
  }
  const sw = (on, label, sub, onChange) => {
    const cb = h('input', { type: 'checkbox' });
    cb.checked = on;
    cb.disabled = busy;
    cb.onchange = () => onChange(cb.checked);
    return h('label.switch-row', h('div', h('div', label), sub ? h('div.muted', { style: { fontSize: '12px' } }, sub) : null), h('span.switch', cb, h('span.switch-track')));
  };
  function draw() {
    put(tabsHost, h('div.band.inner-band', h('div.band-tabs', [s.roleTabUsers, s.roleTabAccess, s.roleTabNotifications].map((l, i) => h(`button.band-tab${tab === i ? '.on' : ''}`, { type: 'button', onclick: () => { tab = i; draw(); } }, h('span', l))))));
    if (!d) return put(body, spinner());
    if (tab === 0) {
      const users = d.userList || [];
      const add = button(s.addUserToRole, { icon: 'person_add_alt_1_rounded', onClick: async () => { const r = await userDialog(); if (r) run(() => api.post('/api/users', { username: r[0], password: r[1], role }), s.saved); } });
      add.disabled = busy;
      put(body, h('div', { style: { marginBottom: '12px' } }, add),
        !users.length ? h('div', { style: { height: '200px' } }, emptyState('people_outline', s.roleUsers(0)))
          : users.map((u) => h('div.card.list-tile', { style: { marginBottom: '8px' } },
            h('span', { style: { width: '12px', height: '12px', borderRadius: '50%', flex: 'none', background: u.online ? 'var(--success)' : u.disabled ? 'var(--surgery)' : 'var(--text-faint)' } }),
            h('div', { style: { flex: 1 } },
              h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '6px', alignItems: 'center' } }, h('b', u.username), u.disabled ? statusBadge(s.disabledLabel, 'surgery', { dense: true }) : null, u.online ? statusBadge(s.onlineNow, 'success', { dense: true }) : null),
              h('div.muted', { style: { fontSize: '13px' } }, u.lastSeen ? `${s.lastSeen}: ${fmtDateTime(u.lastSeen)}` : s.neverSeen)),
            (() => { const b = iconButton('more_vert_rounded', { title: s.actions }); b.onclick = () => userMenu(u, b); return b; })())));
    } else if (tab === 1) {
      if (role === 'Admin') return put(body, h('div.muted', s.adminNotRestricted));
      const access = d.access || [];
      const reset = button(s.resetToDefault, { kind: 'text', small: true, onClick: () => run(() => api.post(`/api/admin/roles/${role}/access/reset`, {})) });
      reset.disabled = busy || access.every((a) => a.enabled);
      put(body,
        sectionCard({ title: s.roleTabAccess, icon: 'tune_rounded', trailing: reset, children: access.map((a) => sw(a.enabled === true, s.feature(a.feature), a.appOnly ? s.appOnlyNote : null, (v) => run(() => api.put(`/api/admin/roles/${role}/access`, { [a.feature]: v })))) }),
        h('div', { style: { height: '12px' } }),
        sectionCard({ title: s.lockedRulesTitle, icon: 'lock_outline_rounded', children: s.lockedRules(role).map((rule) => h('div', { style: { display: 'flex', gap: '10px', alignItems: 'center', padding: '6px 0', fontSize: '13.5px' } }, icon('lock_outline_rounded', 18, 'var(--text-muted)'), rule)) }),
        (d.accessLog || []).length ? [h('div', { style: { height: '12px' } }), sectionCard({ title: s.editLog, icon: 'history_rounded', children: d.accessLog.map((l) => h('div.muted', { style: { fontSize: '12.5px' } }, `${fmtDateTime(l.at)} · ${l.username} · ${s.feature(l.feature)}: ${l.enabled ? s.enableUser : s.disableUser}`)) })] : null);
    } else {
      const list = d.notifications || [];
      put(body, !list.length ? h('div.muted', s.noNotifications) : h('div.card.card-pad', list.map((n) => sw(n.enabled === true, s.notificationTitle(String(n.type)), null, (v) => run(() => api.put('/api/notifications/settings', { [n.type]: v }))))));
    }
  }
  draw();
  load();
}

// ---------------------------------------------------------------- approvals
const KIND_ICON = { invoice_edit: 'edit_note_rounded', invoice_cancel: 'cancel_outlined', price_add: 'sell_outlined', price_edit: 'sell_outlined', refund: 'currency_exchange_rounded', sheet_edit: 'calculate_outlined',
  ins_case_edit: 'health_and_safety_outlined', ins_case_cancel: 'health_and_safety_outlined', ins_price: 'sell_outlined', ins_price_delete: 'sell_outlined', pharmacy_edit: 'medication_outlined', pharmacy_cancel: 'medication_outlined',
  charge_cancel: 'request_quote_outlined', drug_price: 'sell_outlined', payment_reverse: 'undo_rounded' };
const RED_KINDS = new Set(['invoice_cancel', 'refund', 'ins_case_cancel', 'ins_price_delete', 'pharmacy_cancel', 'payment_reverse']);
const statusTone = (st) => (st === 'pending' ? 'warning' : st === 'approved' ? 'success' : st === 'stale' || st === 'failed' ? 'neutral' : 'surgery');

function changeRows(r) {
  const d = r.details || {};
  const m = (v) => (typeof v === 'number' ? money(v) : '—');
  const ins = (v) => (typeof v === 'number' ? insMoney(v) : '—');
  const acc = (v) => (typeof v === 'number' ? accMoney(v) : '—');
  const insRow = (label, key) => (d[`${key}Before`] === d[`${key}After`] ? null : [label, ins(d[`${key}Before`]), ins(d[`${key}After`])]);
  const k = r.kind;
  let rows = [];
  if (k === 'invoice_edit' || k === 'pharmacy_edit') rows = [[s.total, m(d.totalBefore), m(d.totalAfter)], d.discountBefore !== d.discountAfter ? [s.discount, m(d.discountBefore), m(d.discountAfter)] : null];
  else if (['invoice_cancel', 'pharmacy_cancel', 'charge_cancel'].includes(k)) rows = [[s.total, m(d.total)], [s.reason, String(d.reason ?? '')]];
  else if (k === 'drug_price') rows = [[s.price, m(d.priceBefore), m(d.priceAfter)], d.nameAfter != null && d.nameAfter !== d.name ? [s.name, String(d.name ?? ''), String(d.nameAfter)] : null];
  else if (k === 'price_add') rows = [[s.name, String(d.name ?? '')], [s.price, m(d.priceAfter)]];
  else if (k === 'price_edit') rows = [d.priceAfter !== d.priceBefore ? [s.price, m(d.priceBefore), m(d.priceAfter)] : null, d.nameAfter !== d.name ? [s.name, String(d.name ?? ''), String(d.nameAfter ?? '')] : null,
    d.activeAfter !== d.activeBefore ? [s.activeLabel, d.activeBefore === true ? s.yes : s.no, d.activeAfter === true ? s.yes : s.no] : null];
  else if (k === 'payment_reverse') rows = [[s.amount, m(d.amount)], d.method != null ? [s.paymentMethodLabel, s.paymentMethod(String(d.method))] : null, [s.reason, String(d.reason ?? '')]];
  else if (k === 'refund') rows = [[s.amount, m(d.amount)], [s.onDeposit, m(d.deposit)], d.method != null ? [s.paymentMethodLabel, s.paymentMethod(String(d.method))] : null, [s.reason, String(d.reason ?? '')]];
  else if (k === 'sheet_edit') rows = [[s.total, acc(d.totalBefore), acc(d.totalAfter)]];
  else if (k === 'ins_case_edit' || k === 'ins_case_cancel') rows = [insRow(s.insTotal, 'total'), insRow(s.insDirPct, 'dirPct'), insRow(s.insDirectorate, 'dirShare'), insRow(s.insPatientPays, 'patientShare'), insRow(s.insLab, 'labFee'),
    d.statusBefore !== d.statusAfter ? [s.status, String(d.statusBefore ?? '—'), String(d.statusAfter ?? '—')] : null];
  else if (k === 'ins_price') rows = d.totalBefore == null && d.labFeeBefore == null ? [[s.insTotal, ins(d.totalAfter)], d.labFeeAfter != null ? [s.insLab, ins(d.labFeeAfter)] : null] : [insRow(s.insTotal, 'total'), insRow(s.insLab, 'labFee')];
  else if (k === 'ins_price_delete') rows = [[s.insTotal, ins(d.total)], d.labFee != null ? [s.insLab, ins(d.labFee)] : null];
  return rows.filter(Boolean);
}

function changeCard(r, { busy, onDecide, openScreen }) {
  const d = r.details || {};
  const pending = r.status === 'pending';
  const tone = RED_KINDS.has(r.kind) ? 'var(--surgery)' : 'var(--brand)';
  const title = [s.changeKindLabel(r.kind), d.number != null ? String(d.number) : null, r.kind === 'sheet_edit' ? s.accKind(String(d.kind)) : null, d.name != null ? String(d.name) : d.patient != null ? String(d.patient) : null].filter(Boolean).join('  ·  ');
  const rows = changeRows(r);
  const items = (k) => (Array.isArray(d[k]) ? d[k] : []);
  const itemList = (list) => list.map((it) => h('div', { style: { fontSize: '12.5px', lineHeight: 1.5 } }, `${it.description}  ×${it.qty}  ·  ${typeof it.unitPrice === 'number' ? money(it.unitPrice) : '—'}`));
  const invoiceId = r.target && String(r.target).startsWith('invoice:') ? Number(String(r.target).slice(8)) : null;
  const refuse = onDecide && pending ? button(s.refuse, { kind: 'danger', icon: 'close_rounded', onClick: () => onDecide(false) }) : null;
  const approve = onDecide && pending ? button(s.approve, { icon: 'check_rounded', onClick: () => onDecide(true) }) : null;
  if (refuse) refuse.disabled = busy;
  if (approve) { approve.disabled = busy; approve.style.background = 'var(--save)'; }
  return h('div.card', { style: { padding: '18px', marginBottom: '12px', border: `1px solid ${pending ? 'color-mix(in srgb, var(--warning) 35%, var(--surface))' : 'var(--border)'}` } },
    h('div', { style: { display: 'flex', gap: '12px', alignItems: 'flex-start' } },
      h('span', { style: { width: '40px', height: '40px', borderRadius: 'var(--r-sm)', background: soft(tone), color: tone, display: 'flex', alignItems: 'center', justifyContent: 'center', flex: 'none' } }, icon(KIND_ICON[r.kind] || 'approval_outlined', 21)),
      h('div', { style: { flex: 1, minWidth: 0 } }, h('b', { style: { display: 'block', fontSize: '15px' } }, title), h('div.muted', { style: { fontSize: '12.5px' } }, s.changeAskedBy(r.requestedBy || '', fmtDateTime(r.requestedAt)))),
      h('div', { style: { maxWidth: '50%' } }, dashTag([s.changeStatusLabel(r.status), !pending && r.decidedBy ? s.changeDecidedBy(r.decidedBy) : null].filter(Boolean).join(' · '), statusTone(r.status)))),
    rows.length ? h('div', { style: { marginTop: '12px' } }, rows.map(([label, before, after]) => h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', padding: '3px 0' } },
      h('span.muted', { style: { width: '120px', flex: 'none', fontSize: '13px', fontWeight: 600 } }, label),
      h('span', { style: after == null ? { fontWeight: 700 } : { color: 'var(--text-muted)', textDecoration: 'line-through' } }, before),
      after != null ? [icon(isArabic() ? 'arrow_back_rounded' : 'arrow_forward_rounded', 16, 'var(--text-faint)'), h('b', after)] : null))) : null,
    items('itemsBefore').length || items('itemsAfter').length ? h('div', { style: { display: 'flex', gap: '12px', marginTop: '10px', padding: '12px', borderRadius: '10px', background: 'var(--surface-alt)' } },
      h('div', { style: { flex: 1 } }, h('b.muted', { style: { fontSize: '12px' } }, s.beforeLabel), itemList(items('itemsBefore'))),
      h('div', { style: { flex: 1 } }, h('b', { style: { fontSize: '12px', color: 'var(--brand)' } }, s.afterLabel), itemList(items('itemsAfter')))) : null,
    r.note ? h('div.muted', { style: { fontSize: '12.5px', marginTop: '8px' } }, `${s.reason}: ${r.note}`) : null,
    invoiceId || approve ? h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', justifyContent: 'flex-end', marginTop: '12px' } },
      invoiceId ? button(s.invoice, { kind: 'text', icon: 'receipt_long_outlined', onClick: () => openScreen('invoice', { id: invoiceId }) }) : null, refuse, approve) : null);
}

function approvals(el, ctx) {
  const admin = state.user?.role === 'Admin';
  const title = admin ? s.approvalsTitle : s.myChangeRequests;
  const h1 = head(ctx, title);
  if (h1) el.append(h1);
  const body = h('div', { style: { maxWidth: '980px', margin: '0 auto', padding: '16px 20px 32px', width: '100%' } });
  el.append(body);
  let pending = null;
  let decided = [];
  let discounts = [];
  const busy = new Set();
  async function load() {
    try {
      const all = await api.get('/api/changes', { status: 'all' }).catch((e) => { if (e.status === 404) return []; throw e; });
      let disc = [];
      if (['Admin', 'Billing'].includes(state.user?.role)) { try { disc = await api.get('/api/billing/approvals'); } catch { /* none */ } }
      pending = all.filter((c) => c.status === 'pending').reverse();
      decided = all.filter((c) => c.status !== 'pending');
      discounts = disc;
      draw();
    } catch (e) { put(body, h('div.empty', s.couldNotLoad(e.message))); }
  }
  async function decide(c, ok) {
    let note = null;
    if (!ok) {
      const f = field(s.refuseWhy, {});
      note = await dialog({
        title: `${s.refuse} — ${s.changeKindLabel(c.kind)}`,
        content: () => h('div', { style: { width: '400px', maxWidth: '100%' } }, f),
        actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.refuse, { kind: 'danger', onClick: () => close(f.input.value.trim()) })],
      });
      if (note == null) return;
    }
    busy.add(c.id); draw();
    try { await api.post(`/api/changes/${c.id}/decide`, { decision: ok ? 'approve' : 'refuse', ...(note ? { note } : {}) }); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    busy.delete(c.id);
    load();
  }
  async function decideDiscount(i, ok) {
    try { await api.post(`/api/billing/invoices/${i.id}/discount`, { decision: ok ? 'approve' : 'refuse' }); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    load();
  }
  function draw() {
    const nothing = !pending.length && !decided.length && (!discounts.length || !admin);
    put(body, dashTop({ title, subtitle: s.approvalsHint, pillLabel: s.changeStatusLabel('pending'), pillValue: pending.length + (admin ? discounts.length : 0) }),
      h('div', { style: { height: '20px' } }),
      nothing ? emptyState('task_alt_rounded', s.noChangeRequests) : null,
      pending.map((r) => changeCard(r, { busy: busy.has(r.id), onDecide: admin ? (ok) => decide(r, ok) : null, openScreen: ctx.openScreen })),
      admin ? discounts.map((i) => {
        const ok = button(s.approve, { onClick: () => decideDiscount(i, true) });
        ok.style.background = 'var(--save)';
        return h('div.card', { style: { display: 'flex', alignItems: 'center', gap: '12px', padding: '18px', marginBottom: '12px', border: '1px solid color-mix(in srgb, var(--warning) 35%, var(--surface))' } },
          h('span', { style: { width: '40px', height: '40px', borderRadius: 'var(--r-sm)', background: 'var(--warning-tint)', color: 'var(--warning)', display: 'flex', alignItems: 'center', justifyContent: 'center', flex: 'none' } }, icon('percent_rounded', 21)),
          h('div', { style: { flex: 1 } }, h('b', { style: { display: 'block', fontSize: '15px' } }, `${s.discount}  ·  ${i.number}  ·  ${i.patientName || i.pid}`),
            h('div.muted', { style: { fontSize: '12.5px' } }, `${money(i.discount)} / ${money(i.subtotal)}${i.discountReason ? `  ·  ${i.discountReason}` : ''}  ·  ${s.byUser(i.createdBy || '')}`)),
          button(s.refuse, { kind: 'danger', onClick: () => decideDiscount(i, false) }), ok);
      }) : null,
      decided.length ? [h('b', { style: { display: 'block', fontSize: '16px', margin: '8px 0 10px' } }, s.decidedRecently), decided.slice(0, 40).map((r) => changeCard(r, { openScreen: ctx.openScreen }))] : null);
  }
  put(body, spinner());
  load();
}

// ---------------------------------------------------------------- overview
function overview(el, ctx) {
  const host = h('div.page-pad');
  el.append(host);
  const tile = (label, value, ic, color) => h('div.card.stat-tile', { style: { padding: '16px', display: 'flex', flexDirection: 'column', gap: '8px', minHeight: '112px' } },
    h('span', { style: { width: '40px', height: '40px', borderRadius: '12px', background: soft(color), color, display: 'flex', alignItems: 'center', justifyContent: 'center' } }, icon(ic, 22)),
    h('div', { style: { fontSize: '28px', fontWeight: 700, color } }, String(value)), h('div.muted', { style: { fontSize: '13px' } }, label));
  const warn = state.user?.role === 'Admin' ? backupWarning(ctx.openScreen) : null;
  async function load() {
    let sm = null;
    try { sm = await api.get('/api/dashboard/summary', null, { background: true }); } catch (e) { if (!host.firstChild) put(host, h('div', { style: { color: 'var(--surgery)', textAlign: 'center', padding: '40px' } }, e.message)); return; }
    const n = (k) => Number(sm?.[k] ?? 0);
    const recent = Array.isArray(sm?.recent) ? sm.recent : [];
    const now = new Date();
    put(host, dashTop({ title: s.greeting(now.getHours(), state.user?.username || ''), subtitle: `${hospitalName()}  ·  ${new Intl.DateTimeFormat(isArabic() ? 'ar' : 'en', { weekday: 'long', year: 'numeric', month: 'long', day: 'numeric' }).format(now)}` }),
      warn,
      h('div', { style: { display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(200px, 1fr))', gap: '12px', marginTop: '20px' } },
        tile(s.statActive, n('totalActive'), 'groups_rounded', 'var(--brand)'), tile(s.statInSurgery, n('inSurgeryCount'), 'medical_services_rounded', 'var(--surgery)'),
        tile(s.statAwaitingRoom, n('unassignedCount'), 'hourglass_top_rounded', 'var(--warning)'), tile(s.statRoomsAssigned, n('assignedCount'), 'bed_rounded', 'var(--floor)'),
        tile(s.statTodayAdmissions, n('todayAdmissions'), 'login_rounded', 'var(--brand)'), tile(s.statTodayDischarges, n('todayDischarges'), 'home_rounded', 'var(--success)'),
        tile(s.statOccupiedRooms, n('occupiedRooms'), 'meeting_room_rounded', 'var(--floor)')),
      h('b', { style: { display: 'block', fontSize: '16px', margin: '28px 0 8px' } }, s.recentAdmissions),
      !recent.length ? h('div.muted', s.noPatientsYet) : cardGrid(recent.slice(0, 6).map((p) => patientCard(p, { onClick: () => ctx.openScreen('patient', { pid: p.pid }) }))));
  }
  put(host, spinner());
  load();
  const timer = setInterval(() => { if (!document.hidden) load(); }, 10000);
  return () => clearInterval(timer);
}
