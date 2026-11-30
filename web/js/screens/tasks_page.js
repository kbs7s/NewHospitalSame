// Every open nursing task, by floor and room (app/lib/screens/tasks_screen.dart).
import { api } from '../api.js';
import { s } from '../i18n.js';
import { h, icon, emptyState, spinner } from '../ui.js';
import { state } from '../state.js';
import { taskTile, completeTask, cancelTask, canCompleteTasks, canCancelTask } from '../tasks.js';
import { cardGrid } from '../patient_card.js';

const natural = (a, b) => {
  const na = Number(a), nb = Number(b);
  if (a !== '' && b !== '' && !isNaN(na) && !isNaN(nb)) return na - nb;
  return a.localeCompare(b);
};

export function render(el, ctx) {
  let urgentOnly = false;
  let tasks = null;
  let error = null;
  const body = h('div.board-page');
  el.append(body);

  const load = async () => {
    try { tasks = await api.all('/api/tasks', null, { background: true }); error = null; } catch (e) { error = e.message; }
    draw();
  };
  const after = async (pr) => { if (await pr) load(); };
  const urgent = (t) => t.status === 'open' && (t.overdue || t.dueSoon);

  function draw() {
    if (tasks == null && !error) return body.replaceChildren(spinner());
    const all = tasks || [];
    const shown = urgentOnly ? all.filter(urgent) : all;
    const chip = (u, label, n, tone) => h(`button.chip.count-chip${urgentOnly === u ? '.on' : ''}`, { type: 'button', onclick: () => { urgentOnly = u; draw(); } },
      h('span.count-dot', { style: { background: `var(--${tone})` } }, n), label);
    const head = h('div.chips', { style: { marginBottom: '12px', alignItems: 'center' } },
      chip(false, s.filterAll, all.length, 'brand'), chip(true, s.urgentTasks, all.filter(urgent).length, 'surgery'),
      ['Nurse', 'Admin'].includes(state.user.role) ? h('button.btn.btn-text.btn-sm', { type: 'button', onclick: () => ctx.openScreen('missed-doses') }, icon('medication_outlined', 18), h('span', s.missedDoses)) : null);
    if (error && !all.length) return body.replaceChildren(head, h('div', { style: { color: 'var(--surgery)' } }, error));
    if (!shown.length) return body.replaceChildren(head, h('div', { style: { height: '360px' } }, emptyState('task_alt_rounded', s.noOpenTasks, s.noOpenTasksHint)));

    // floor -> room -> tasks ('' = no room yet)
    const groups = new Map();
    for (const t of shown) {
      const floor = (t.floor || '').trim();
      const room = (t.roomNumber || '').trim();
      if (!groups.has(floor)) groups.set(floor, new Map());
      const rooms = groups.get(floor);
      if (!rooms.has(room)) rooms.set(room, []);
      rooms.get(room).push(t);
    }
    const floors = [...groups.keys()].sort((a, b) => (a === '' ? 1 : b === '' ? -1 : natural(a, b)));
    body.replaceChildren(head, ...floors.flatMap((floor) => [
      h('div.group-title', floor === '' ? s.noRoomYet : s.floorTitle(floor)),
      cardGrid([...groups.get(floor).keys()].sort(natural).map((room) => {
        const list = groups.get(floor).get(room);
        return h('div',
          room ? h('div.room-title', icon('meeting_room_outlined', 16), h('span', s.roomTitle(room)), list.some(urgent) ? icon('notifications_active_rounded', 16, 'var(--surgery)') : null) : null,
          list.map((t) => taskTile(t, {
            showPatient: true,
            onClick: () => ctx.openScreen('patient', { pid: t.pid, onClose: load }),
            onDone: canCompleteTasks() ? () => after(completeTask(t)) : null,
            onCancel: canCancelTask(t) ? () => after(cancelTask(t)) : null,
          })));
      })),
    ]));
  }

  draw();
  load();
  const timer = setInterval(() => { if (!document.hidden) load(); }, 10000);
  return () => clearInterval(timer);
}
