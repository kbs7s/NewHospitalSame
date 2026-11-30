// Notifications (app/lib/screens/notifications_screen.dart,
// providers/notification_provider.dart, models/app_notification.dart):
// checked every 10 seconds, the bell's count, the panel under the bell.
import { api } from './api.js';
import { s, isArabic, fmtDateTime } from './i18n.js';
import { h, icon, button, toast } from './ui.js';
import { money, state } from './state.js';

const store = { items: [], unread: 0, after: 0, timer: null, listeners: new Set(), first: true };

export const unreadCount = () => store.unread;
export function onNotifications(fn) { store.listeners.add(fn); return () => store.listeners.delete(fn); }
const changed = () => store.listeners.forEach((fn) => fn());

async function poll() {
  try {
    const j = await api.get('/api/notifications', { after: store.after, limit: 100 }, { background: true });
    const fresh = j.items || [];
    if (fresh.length) {
      const known = new Set(store.items.map((n) => n.id));
      const added = fresh.filter((n) => !known.has(n.id));
      store.items = [...added, ...store.items].sort((a, b) => b.id - a.id).slice(0, 200);
      store.after = Math.max(store.after, ...fresh.map((n) => n.id));
      // New ones while working show as a toast (the app's in-app banner).
      if (!store.first) added.filter((n) => !n.read).slice(0, 2).forEach((n) => toast(`${title(n)} — ${body(n)}`, n.abnormal ? 'warning' : 'info'));
    }
    store.unread = j.unread ?? store.unread;
    store.first = false;
    changed();
  } catch { /* the next round tries again */ }
}

export function startNotifications() {
  stopNotifications();
  Object.assign(store, { items: [], unread: 0, after: 0, first: true });
  poll();
  store.timer = setInterval(() => { if (!document.hidden) poll(); }, 10000);
}
export function stopNotifications() { clearInterval(store.timer); store.timer = null; }

async function markRead(n) {
  if (n.read) return;
  n.read = true;
  try {
    const r = await api.post(`/api/notifications/${n.id}/read`, {});
    store.unread = r.unread ?? Math.max(0, store.unread - 1);
  } catch { /* ignore */ }
  changed();
}
async function markAllRead() {
  try { await api.post('/api/notifications/read-all', {}); } catch { /* ignore */ }
  store.items.forEach((n) => { n.read = true; });
  store.unread = 0;
  changed();
}

const abnormal = (n) => n.params?.abnormal === true || n.params?.urgent === true || n.params?.urgency === 'emergency';

export function notificationIcon(type) {
  if (['patient_admitted', 'patient_assigned'].includes(type)) return 'person_add_alt_1_outlined';
  if (['room_assigned', 'transfer'].includes(type)) return 'bed_outlined';
  if (type === 'bed_to_clean') return 'cleaning_services_outlined';
  if (type === 'doctor_order') return 'assignment_outlined';
  if (type === 'medication_due') return 'medication_outlined';
  if (['lab_order', 'lab_result'].includes(type)) return 'science_outlined';
  if (type === 'or_booking_changed') return 'event_note_outlined';
  if (type === 'appointments_today') return 'event_available_outlined';
  if (['paper_ready', 'document_issued'].includes(type)) return 'print_outlined';
  if (type === 'letter_unanswered') return 'mark_email_unread_outlined';
  if (type === 'account_locked') return 'lock_person_outlined';
  if (['backup_failed', 'print_failed'].includes(type)) return 'error_outline_rounded';
  if (type === 'shift_left_open') return 'point_of_sale_outlined';
  if (type.startsWith('rad_')) return 'medical_information_outlined';
  if (type.startsWith('blood_')) return 'bloodtype_outlined';
  if (type.startsWith('insurance_')) return 'health_and_safety_outlined';
  if (type.startsWith('change_')) return 'approval_outlined';
  return 'account_balance_wallet_outlined';
}

export const title = (n) => s.notificationTitle(n.type, { approved: n.params?.approved === true, abnormal: abnormal(n) });

/** AppNotification.body */
export function body(n) {
  const p = n.params || {};
  const t = (en, ar) => (isArabic() ? ar : en);
  const P = (k) => (p[k] == null ? '' : String(p[k]));
  const name = p.name || n.pid || '';
  const m = (k) => money(Number(p[k]) || 0);
  switch (n.type) {
    case 'discharge_approved': return t(`${name} may leave: the discharge was allowed.`, `يمكن لـ ${name} الخروج: تم السماح بالخروج.`);
    case 'patient_cleared': return t(`${name} has paid everything.`, `${name} سدّد كل ما عليه.`);
    case 'paper_ready': return t(`${P('number')} for ${name} is ready to print.`, `${P('number')} لـ ${name} جاهز للطباعة.`);
    case 'appointments_today': return t(`${P('count')} appointments today.`, `عدد المواعيد اليوم: ${P('count')}.`);
    case 'patient_admitted': return t(`${name} was admitted.`, `دخل ${name} المستشفى.`);
    case 'room_assigned': return t(`${name}: room ${P('room')} · floor ${P('floor')}.`, `${name}: غرفة ${P('room')} · طابق ${P('floor')}.`);
    case 'transfer': return t(`${name} moved from room ${P('fromRoom')} to room ${P('room')} · floor ${P('floor')}.`, `نُقل ${name} من غرفة ${P('fromRoom')} إلى غرفة ${P('room')} · طابق ${P('floor')}.`);
    case 'bed_to_clean': return t(`${name} left room ${P('room')} · floor ${P('floor')}.`, `غادر ${name} غرفة ${P('room')} · طابق ${P('floor')}.`);
    case 'doctor_order': case 'medication_due': return `${name}: ${P('task')}`;
    case 'patient_assigned': return t(`${name} is your patient.`, `${name} مريضك.`);
    case 'lab_result': return `${name}: ${P('test')} = ${P('value')}`;
    case 'or_booking_changed': {
      const ch = P('change');
      return t(`${name}: booking ${ch === 'cancelled' ? 'cancelled' : ch === 'changed' ? 'changed' : 'made'} · ${fmtDateTime(p.startAt)}`,
        `${name}: ${ch === 'cancelled' ? 'أُلغي الحجز' : ch === 'changed' ? 'تغيّر الحجز' : 'حجز جديد'} · ${fmtDateTime(p.startAt)}`);
    }
    case 'lab_order': return `${name}: ${P('tests')}`;
    case 'discharge_blocked': case 'discharge_override': return t(`${name} still owes ${m('owed')}.`, `على ${name} ${m('owed')}.`);
    case 'discount_decided': case 'discount_pending': return `${P('number')} · ${m('discount')}${p.name == null ? '' : ` · ${name}`}`;
    case 'change_pending': return [s.changeKindLabel(P('kind')), p.number != null ? P('number') : null, p.name != null ? name : null].filter(Boolean).join(' · ');
    case 'change_decided': return [s.changeKindLabel(P('kind')), p.number != null ? P('number') : null, s.changeStatusLabel(P('status'))].filter(Boolean).join(' · ');
    case 'stay_invoice_final': return t(`${name}: ${P('number')} is final — take payment.`, `${name}: ${P('number')} أصبحت نهائية — استلم الدفعة.`);
    case 'shift_left_open': return t(`Your cash shift #${P('shift')} from ${fmtDateTime(p.openedAt)} is still open.`, `صندوقك رقم ${P('shift')} منذ ${fmtDateTime(p.openedAt)} ما زال مفتوحاً.`);
    case 'letter_unanswered': return t(`${P('number')} · ${P('subject')} — no reply after 3 days.`, `${P('number')} · ${P('subject')} — بلا رد منذ 3 أيام.`);
    case 'document_issued': return t(`${P('number')} for ${name}.`, `${P('number')} لـ ${name}.`);
    case 'account_locked': return t(`${P('username')}: too many wrong passwords.`, `${P('username')}: محاولات دخول خاطئة كثيرة.`);
    case 'backup_failed': return P('error');
    case 'print_failed': return `${P('kind')}: ${P('error')}`;
    case 'rad_order': return `${p.urgent === true ? `${s.urgent} · ` : ''}${name}: ${P('exams')}`;
    case 'rad_result': return `${name}: ${P('exam')}${abnormal(n) ? ` · ${s.abnormalLabel}` : ''}`;
    case 'rad_cancelled': return `${name}: ${P('exam')} — ${P('reason')}`;
    case 'insurance_approved': case 'insurance_cancelled': return t(`Case ${P('number')} · ${name}`, `القيد ${P('number')} · ${name}`);
    case 'blood_request': return `${p.urgency === 'routine' ? '' : `${s.urgency(P('urgency'))} · `}${name}: ${P('bags')} × ${s.component(P('component'))}`;
    case 'blood_ready': return t(`${name}: bag ${P('unitNo')} (${s.component(P('component'))}) is crossmatched and ready.`, `${name}: الكيس ${P('unitNo')} (${s.component(P('component'))}) مُطابَق وجاهز.`);
    case 'blood_low': return t(`${s.component(P('component'))} ${P('group')}: ${P('n')} in stock, minimum ${P('min')}.`, `${s.component(P('component'))} ${s.bg(P('group'))}: المتوفر ${P('n')}، الحد الأدنى ${P('min')}.`);
    case 'blood_temp': return t(`Fridge ${P('fridge')} °C (allowed ${P('fridgeMin')} – ${P('fridgeMax')})${p.freezer == null ? '' : ` · freezer ${P('freezer')} °C`}.`,
      `الثلاجة ${P('fridge')} °م (المسموح ${P('fridgeMin')} – ${P('fridgeMax')})${p.freezer == null ? '' : ` · المجمدة ${P('freezer')} °م`}.`);
    case 'blood_check_due': return s.checkNotDone;
    default: return name;
  }
}

/** Where a notification leads (openNotification). */
export function openNotification(n, openScreen) {
  const invoice = typeof n.params?.invoice === 'number' ? n.params.invoice : null;
  const role = state.user?.role;
  const map = {
    change_pending: ['approvals'], discharge_blocked: n.pid ? ['patient-account', { pid: n.pid }] : null,
    discharge_override: n.pid ? ['patient-account', { pid: n.pid }] : null,
    lab_order: ['lab'], rad_order: ['rad-orders'], blood_request: ['blood'], blood_low: ['blood'], blood_temp: ['blood'], blood_check_due: ['blood'],
    shift_left_open: ['my-shift'], letter_unanswered: ['letters'], document_issued: ['letters'], account_locked: ['admin-users'],
    backup_failed: ['admin-backup'], print_failed: ['admin-printing'],
  };
  let target = map[n.type] || null;
  if (n.type === 'change_decided') target = invoice != null ? ['invoice', { id: invoice }] : ['approvals'];
  if (['discount_pending', 'discount_decided', 'stay_invoice_final'].includes(n.type) && invoice != null) target = ['invoice', { id: invoice }];
  if (n.type === 'rad_result' && typeof n.params?.order === 'number') target = ['rad-order', { id: n.params.order }];
  if (!target && n.pid && role !== 'Writer' && role !== 'Lab') target = ['patient', { pid: n.pid }];
  if (target) openScreen(target[0], target[1] || {});
}

/** The panel under the bell (showNotificationsPanel). */
export function showPanel(anchor, openScreen) {
  document.querySelector('.notif-panel-back')?.remove();
  const back = h('div.notif-panel-back');
  const panel = h('div.notif-panel');
  back.append(panel);
  const close = () => { back.remove(); stop(); };
  back.addEventListener('mousedown', (e) => { if (e.target === back) close(); });
  const draw = () => {
    const items = store.items.slice(0, 30);
    panel.replaceChildren(
      h('div.notif-panel-head', icon('notifications_outlined', 19, 'var(--brand)'), h('b', s.notifications),
        store.unread > 0 ? h('span.notif-count', store.unread) : null, h('span', { style: { flex: 1 } }),
        h('button.btn.btn-text.btn-sm', { type: 'button', disabled: store.unread === 0, onclick: markAllRead }, s.markAllRead)),
      items.length ? h('div.notif-list', items.map((n) => {
        const tone = abnormal(n) ? 'surgery' : 'brand';
        return h(`div.notif-item${n.read ? '' : '.unread'}`, { onclick: () => { markRead(n); close(); openNotification(n, openScreen); } },
          h('span.notif-dot-icon', { style: { background: `var(--${tone}-tint)`, color: `var(--${tone})` } }, icon(notificationIcon(n.type), 18)),
          h('div', { style: { flex: 1, minWidth: 0 } },
            h('div.ellipsis', { style: { fontWeight: n.read ? 600 : 800, fontSize: '13.5px' } }, title(n)),
            h('div.notif-body', body(n)),
            h('div.faint', { style: { fontSize: '11.5px' } }, fmtDateTime(n.createdAt))),
          n.read ? null : h('span.unread-dot'));
      })) : h('div.muted', { style: { padding: '28px', textAlign: 'center' } }, s.noNotifications),
      h('div.notif-panel-foot', button(s.seeAll, { kind: 'text', onClick: () => { close(); openScreen('notifications'); } })));
  };
  const stop = onNotifications(draw);
  draw();
  const r = anchor.getBoundingClientRect();
  const width = Math.min(400, window.innerWidth - 16);
  const rtl = document.dir === 'rtl';
  const left = Math.max(8, Math.min(rtl ? r.left : r.right - width, window.innerWidth - width - 8));
  Object.assign(panel.style, { left: left + 'px', top: r.bottom + 8 + 'px', width: width + 'px', maxHeight: Math.max(160, Math.min(560, window.innerHeight - r.bottom - 24)) + 'px' });
  document.body.append(back);
}

/** The full list (NotificationsScreen). */
export function renderPage(el, ctx) {
  const list = h('div.narrow-page');
  el.append(h('div.sheet-head', h('button.icon-btn', { type: 'button', onclick: () => ctx.close() }, icon('arrow_back_rounded')), h('h1', s.notifications),
    button(s.markAllRead, { kind: 'text', onClick: markAllRead })), list);
  const draw = () => list.replaceChildren(...(store.items.length ? store.items.map((n) => h(`div.card.notif${n.read ? '' : '.unread'}`, {
    style: { marginBottom: '8px' },
    onclick: () => { markRead(n); openNotification(n, ctx.openScreen); },
  }, h('span.notif-icon', icon(notificationIcon(n.type), 20)), h('div.notif-main', h('b', title(n)), h('div.muted', body(n))), h('span.notif-time', fmtDateTime(n.createdAt)))) : [h('div.empty', s.noNotifications)]));
  draw();
  return onNotifications(draw);
}
