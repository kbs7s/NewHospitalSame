// Upgraded Surgery Command Board & Ward/Floor Board:
// Adds live departmental KPI strips, OR schedule banner, floor grouping toggle,
// and architectural clinical patient cards.
import { api } from '../api.js';
import { s, isArabic, parseServerDate, pad2 } from '../i18n.js';
import { h, icon, button, emptyState, spinner } from '../ui.js';
import { watchPatients, surgeryPatients, activePatients, patientsLoaded, patientsChanged } from '../patients_store.js';
import { patientCard, cardGrid } from '../patient_card.js';
import { finishSurgery, assignRoom, discharge } from '../patient_actions.js';
import { perms } from '../perms.js';
import { surgeryState } from '../patient_status.js';

const tr = (en, ar) => (isArabic() ? ar : en);
const since = (p) => parseServerDate(p.timeInSurgery) || parseServerDate(p.timeIn);

function todaySchedule(openScreen) {
  const el = h('div');
  const from = new Date(); from.setHours(0, 0, 0, 0);
  const to = new Date(from.getTime() + 86400000);
  api.all('/api/or/bookings', { from: from.toISOString(), to: to.toISOString() }).then((list) => {
    const now = new Date();
    const upcoming = list.filter((b) => b.status === 'scheduled' && new Date(b.endAt || b.end) > now)
      .sort((a, b) => new Date(a.startAt || a.start) - new Date(b.startAt || b.start));
    const hm = (v) => { const d = new Date(v); return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`; };
    el.replaceChildren(h('div.card.board-banner',
      h('span.board-banner-ic', icon('event_note_outlined', 21)),
      h('div.board-banner-text',
        h('b', s.todaysSchedule(list.length)),
        upcoming.length
          ? h('div.muted', s.nextSurgeryAt(hm(upcoming[0].startAt || upcoming[0].start), upcoming[0].roomName || ''))
          : h('div.muted', tr('All scheduled operating rooms tracked live', 'متابعة مباشرة لجميع غرف العمليات اليوم'))),
      button(s.viewSchedule, { kind: 'outlined', small: true, icon: 'calendar_month_outlined', onClick: () => openScreen('or-schedule') })));
  }).catch(() => {});
  return el;
}

export function render(el, ctx) {
  return ctx.name === 'surgery' ? surgeryBoard(el, ctx) : floorBoard(el, ctx);
}

function surgeryBoard(el, ctx) {
  const banner = todaySchedule(ctx.openScreen);
  const listEl = h('div');
  el.append(h('div.dept-shell', banner, listEl));
  const open = (p) => ctx.openScreen('patient', { pid: p.pid, onClose: patientsChanged });

  const draw = () => {
    const list = surgeryPatients().slice().sort((a, b) => (since(a) && since(b) ? since(a) - since(b) : 0));
    const allActive = activePatients();
    const awaiting = allActive.filter((p) => surgeryState(p) === 'waiting').length;
    const finished = allActive.filter((p) => surgeryState(p) === 'done').length;

    if (!patientsLoaded() && !list.length) return listEl.replaceChildren(spinner());

    const stats = h('div.dept-kpi-row', { style: { '--kpi-cols': '3', marginBottom: '16px' } },
      h('div.card.dept-kpi-card',
        h('div.kpi-label', s.statInSurgery),
        h('div.kpi-value', { style: { color: 'var(--surgery)' } }, String(list.length)),
        h('div.kpi-sub', tr('Active inside operating rooms', 'داخل صالات العمليات حالياً'))),
      h('div.card.dept-kpi-card',
        h('div.kpi-label', s.surgeryWaiting),
        h('div.kpi-value', { style: { color: 'var(--warning)' } }, String(awaiting)),
        h('div.kpi-sub', tr('Pre-operative queue', 'بانتظار الدخول للعملية'))),
      h('div.card.dept-kpi-card',
        h('div.kpi-label', s.surgeryDone),
        h('div.kpi-value', { style: { color: 'var(--success)' } }, String(finished)),
        h('div.kpi-sub', tr('Transferred to post-op wards', 'أنهوا العملية وفي الإفاقة / الأجنحة'))));

    if (!list.length) {
      return listEl.replaceChildren(stats, h('div.card', emptyState('medical_services_outlined', s.noPatientsInSurgery, s.noPatientsInSurgeryHint)));
    }

    listEl.replaceChildren(
      stats,
      h('div.board-head', icon('medical_services_rounded', 18, 'var(--surgery)'), h('b', s.inSurgeryCount(list.length))),
      cardGrid(list.map((p) => patientCard(p, {
        onClick: () => open(p),
        trailing: h('div.pc-trail',
          since(p) ? h('span.elapsed', s.elapsed(Date.now() - since(p))) : null,
          h('button.btn.btn-line-surgery.btn-sm', {
            type: 'button',
            onclick: async (e) => { e.stopPropagation(); if (await finishSurgery(p)) patientsChanged(); },
          }, icon('check_rounded', 16), h('span', s.finish))),
      }))));
  };

  const stop = watchPatients(draw);
  const tick = setInterval(draw, 60000);
  return () => { stop(); clearInterval(tick); };
}

function floorBoard(el, ctx) {
  let filter = 'all';
  let surgery = 'all';
  let grouped = false;
  const hasRoom = (p) => !!(p.roomNumber || p.floor);
  const body = h('div.dept-shell');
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
    const alertsCount = everyone.filter((p) => String(p.alerts || '').trim().length > 0).length;

    const menu = (p, anchor) => {
      const m = h('div.menu',
        canAssign ? h('button.menu-item', { type: 'button', onclick: async () => { m.remove(); if (await assignRoom(p)) patientsChanged(); } }, hasRoom(p) ? s.editRoom : s.assignRoom) : null,
        canDischarge ? h('button.menu-item', { type: 'button', onclick: async () => { m.remove(); if (await discharge(p)) patientsChanged(); } }, s.dischargePatient) : null);
      const r = anchor.getBoundingClientRect();
      Object.assign(m.style, { top: r.bottom + 4 + 'px', left: Math.max(8, Math.min(r.left - 180, window.innerWidth - 240)) + 'px' });
      document.body.append(m);
      setTimeout(() => document.addEventListener('click', function off(e) { if (!m.contains(e.target)) { m.remove(); document.removeEventListener('click', off); } }), 0);
    };

    const renderCard = (p) => patientCard(p, {
      onClick: () => open(p),
      trailing: !canAssign && !canDischarge ? null : h('button.icon-btn', {
        type: 'button',
        title: s.actions,
        onclick: (e) => { e.stopPropagation(); menu(p, e.currentTarget); },
      }, icon('more_vert_rounded', 20)),
    });

    if (!patientsLoaded() && !everyone.length) return body.replaceChildren(spinner());

    const stats = h('div.dept-kpi-row', { style: { '--kpi-cols': '4' } },
      h(`div.card.dept-kpi-card.click${filter === 'all' ? '.active-kpi' : ''}`, { onclick: () => { filter = 'all'; draw(); } },
        h('div.kpi-label', s.inHospitalNow),
        h('div.kpi-value', String(everyone.length)),
        h('div.kpi-sub', tr('All active ward patients', 'جميع المرضى الراقدين'))),
      h(`div.card.dept-kpi-card.click${filter === 'waiting' ? '.active-kpi' : ''}`, { onclick: () => { filter = 'waiting'; draw(); } },
        h('div.kpi-label', s.statusAwaitingRoom),
        h('div.kpi-value', { style: { color: waiting.length ? 'var(--warning)' : 'inherit' } }, String(waiting.length)),
        h('div.kpi-sub', tr('Pending bed placement', 'بانتظار تخصيص غرفة'))),
      h(`div.card.dept-kpi-card.click${filter === 'assigned' ? '.active-kpi' : ''}`, { onclick: () => { filter = 'assigned'; draw(); } },
        h('div.kpi-label', s.roomAssigned),
        h('div.kpi-value', { style: { color: 'var(--floor)' } }, String(assigned.length)),
        h('div.kpi-sub', tr('Placed in ward rooms', 'موزعون على الأجنحة'))),
      h('div.card.dept-kpi-card',
        h('div.kpi-label', tr('Clinical alerts', 'تنبيهات سريرية')),
        h('div.kpi-value', { style: { color: alertsCount ? 'var(--surgery)' : 'var(--success)' } }, String(alertsCount)),
        h('div.kpi-sub', tr('Allergy or high-risk flags', 'حساسية أو حالات عالية الخطورة'))));

    const seg = (f, label) => h(`button.seg${surgery === f ? '.on' : ''}`, {
      type: 'button',
      onclick: () => { surgery = f; draw(); },
    }, `${label} (${everyone.filter((p) => f === 'all' || surgeryState(p) === f).length})`);

    const controls = h('div.card.board-controls',
      h('div.segmented',
        seg('all', s.filterAll),
        seg('done', s.surgeryDone),
        seg('waiting', s.surgeryWaiting),
        seg('none', s.surgeryNone)),
      h('div.board-controls-end',
        h('div.segmented',
          h(`button.seg${!grouped ? '.on' : ''}`, { type: 'button', onclick: () => { grouped = false; draw(); } }, icon('dashboard_outlined', 15), tr('Grid', 'شبكة')),
          h(`button.seg${grouped ? '.on' : ''}`, { type: 'button', onclick: () => { grouped = true; draw(); } }, icon('layers_outlined', 15), tr('By floor', 'حسب الطابق')))));

    let content;
    if (!list.length) {
      content = h('div.card', emptyState('bed_outlined', s.noPatientsOnFloor));
    } else if (grouped) {
      const byFloor = new Map();
      for (const p of list) {
        const key = String(p.floor || '').trim() || '__unassigned__';
        if (!byFloor.has(key)) byFloor.set(key, []);
        byFloor.get(key).push(p);
      }
      content = h('div.board-groups', [...byFloor.entries()].map(([k, items]) => h('section.board-floor-sec',
        h('div.board-floor-head',
          icon(k === '__unassigned__' ? 'hourglass_top_rounded' : 'layers_outlined', 17, k === '__unassigned__' ? 'var(--warning)' : 'var(--floor)'),
          h('b', k === '__unassigned__' ? s.statusAwaitingRoom : s.floorTitle(k)),
          h('span.muted', `· ${items.length}`)),
        cardGrid(items.map(renderCard)))));
    } else {
      content = cardGrid(list.map(renderCard));
    }

    body.replaceChildren(stats, controls, content);
  };

  return watchPatients(draw);
}
