// The surgery board and the floor board (app/lib/screens/surgery_list_screen.dart,
// floor_list_screen.dart).
import { api } from '../api.js';
import { s, parseServerDate, pad2 } from '../i18n.js';
import { h, icon, emptyState, spinner } from '../ui.js';
import { watchPatients, surgeryPatients, activePatients, patientsLoaded, patientsChanged } from '../patients_store.js';
import { patientCard, cardGrid } from '../patient_card.js';
import { finishSurgery, assignRoom, discharge } from '../patient_actions.js';
import { perms } from '../perms.js';
import { surgeryState } from '../patient_status.js';

const since = (p) => parseServerDate(p.timeInSurgery) || parseServerDate(p.timeIn);

/** TodayScheduleBanner (or_schedule_screen.dart) */
function todaySchedule(openScreen) {
  const el = h('div');
  const from = new Date(); from.setHours(0, 0, 0, 0);
  const to = new Date(from.getTime() + 86400000);
  api.all('/api/or/bookings', { from: from.toISOString(), to: to.toISOString() }).then((list) => {
    const now = new Date();
    const upcoming = list.filter((b) => b.status === 'scheduled' && new Date(b.endAt || b.end) > now)
      .sort((a, b) => new Date(a.startAt || a.start) - new Date(b.startAt || b.start));
    const hm = (v) => { const d = new Date(v); return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`; };
    el.replaceChildren(h('div.card.list-tile',
      icon('event_note_outlined', 24, 'var(--brand)'),
      h('div', { style: { flex: 1 } }, h('b', s.todaysSchedule(list.length)),
        upcoming.length ? h('div.muted', s.nextSurgeryAt(hm(upcoming[0].startAt || upcoming[0].start), upcoming[0].roomName || '')) : null),
      h('button.btn.btn-text', { type: 'button', onclick: () => openScreen('or-schedule') }, s.viewSchedule)));
  }).catch(() => {});
  return el;
}

export function render(el, ctx) {
  return ctx.name === 'surgery' ? surgeryBoard(el, ctx) : floorBoard(el, ctx);
}

function surgeryBoard(el, ctx) {
  const banner = todaySchedule(ctx.openScreen);
  const listEl = h('div');
  el.append(h('div.board-page', banner, listEl));
  const open = (p) => ctx.openScreen('patient', { pid: p.pid, onClose: patientsChanged });
  const draw = () => {
    const list = surgeryPatients().slice().sort((a, b) => (since(a) && since(b) ? since(a) - since(b) : 0));
    if (!patientsLoaded() && !list.length) return listEl.replaceChildren(spinner());
    if (!list.length) return listEl.replaceChildren(emptyState('medical_services_outlined', s.noPatientsInSurgery, s.noPatientsInSurgeryHint));
    listEl.replaceChildren(
      h('div.board-head', icon('medical_services_rounded', 18, 'var(--surgery)'), h('b', s.inSurgeryCount(list.length))),
      cardGrid(list.map((p) => patientCard(p, {
        onClick: () => open(p),
        trailing: h('div.pc-trail',
          since(p) ? h('span.elapsed', s.elapsed(Date.now() - since(p))) : null,
          h('button.btn.btn-line-surgery.btn-sm', { type: 'button', onclick: async (e) => { e.stopPropagation(); if (await finishSurgery(p)) patientsChanged(); } }, icon('check_rounded', 18), h('span', s.finish))),
      }))));
  };
  const stop = watchPatients(draw);
  const tick = setInterval(draw, 60000);
  return () => { stop(); clearInterval(tick); };
}

function floorBoard(el, ctx) {
  let filter = 'all';
  let surgery = 'all';
  const hasRoom = (p) => !!(p.roomNumber || p.floor);
  const body = h('div.board-page');
  el.append(body);
  const open = (p) => ctx.openScreen('patient', { pid: p.pid, onClose: patientsChanged });
  const canAssign = perms.canAssignRooms();
  const canDischarge = perms.isNurse();

  const draw = () => {
    const everyone = activePatients();
    const active = everyone.filter((p) => surgery === 'all' || surgeryState(p) === surgery);
    const waiting = active.filter((p) => !hasRoom(p));
    const assigned = active.filter(hasRoom);
    const list = filter === 'waiting' ? waiting : filter === 'assigned' ? assigned : [...waiting, ...assigned];
    const chip = (f, label, n, tone) => h(`button.chip.count-chip${filter === f ? '.on' : ''}`, { type: 'button', onclick: () => { filter = f; draw(); } },
      h('span.count-dot', { style: { background: `var(--${tone})` } }, n), label);
    const sChip = (f, label, ic) => h(`button.chip${surgery === f ? '.on' : ''}`, { type: 'button', onclick: () => { surgery = f; draw(); } },
      icon(ic, 16), `${label} (${everyone.filter((p) => f === 'all' || surgeryState(p) === f).length})`);
    const menu = (p, anchor) => {
      const m = h('div.menu',
        canAssign ? h('button.menu-item', { type: 'button', onclick: async () => { m.remove(); if (await assignRoom(p)) patientsChanged(); } }, hasRoom(p) ? s.editRoom : s.assignRoom) : null,
        canDischarge ? h('button.menu-item', { type: 'button', onclick: async () => { m.remove(); if (await discharge(p)) patientsChanged(); } }, s.dischargePatient) : null);
      const r = anchor.getBoundingClientRect();
      Object.assign(m.style, { top: r.bottom + 4 + 'px', left: Math.max(8, Math.min(r.left - 180, window.innerWidth - 240)) + 'px' });
      document.body.append(m);
      setTimeout(() => document.addEventListener('click', function off(e) { if (!m.contains(e.target)) { m.remove(); document.removeEventListener('click', off); } }), 0);
    };
    if (!patientsLoaded() && !everyone.length) return body.replaceChildren(spinner());
    body.replaceChildren(
      h('div.chips', { style: { marginBottom: '12px' } },
        chip('all', s.filterAll, active.length, 'brand'), chip('waiting', s.statusAwaitingRoom, waiting.length, 'warning'), chip('assigned', s.roomAssigned, assigned.length, 'floor')),
      h('div.chips', { style: { marginBottom: '12px', alignItems: 'center' } },
        h('span.muted', { style: { fontWeight: 700, marginInlineEnd: '8px' } }, s.surgeryFilterLabel),
        sChip('all', s.filterAll, 'all_inclusive_rounded'), sChip('done', s.surgeryDone, 'check_circle_outline_rounded'),
        sChip('waiting', s.surgeryWaiting, 'schedule_rounded'), sChip('none', s.surgeryNone, 'remove_circle_outline_rounded')),
      list.length ? cardGrid(list.map((p) => patientCard(p, {
        onClick: () => open(p),
        trailing: !canAssign && !canDischarge ? null : h('button.icon-btn', { type: 'button', title: s.actions, onclick: (e) => { e.stopPropagation(); menu(p, e.currentTarget); } }, icon('more_vert_rounded', 22)),
      }))) : h('div', { style: { height: '360px' } }, emptyState('bed_outlined', s.noPatientsOnFloor)));
  };
  return watchPatients(draw);
}
