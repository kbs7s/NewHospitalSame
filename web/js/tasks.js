// Nursing tasks, medication and vitals (app/lib/widgets/task_widgets.dart).
import { api } from './api.js';
import { s, parseServerDate, fmtDateTime, pad2 } from './i18n.js';
import { h, icon, button, dialog, field, select, toast, confirmDialog } from './ui.js';
import { state } from './state.js';

export const taskIcon = (type) => ({ medication: 'medication_outlined', vitals: 'monitor_heart_outlined' })[type] || 'sticky_note_2_outlined';
export const taskTone = (type) => ({ medication: 'warning', vitals: 'floor' })[type] || 'brand';
const outcomeTone = (o) => ({ given: 'success', given_late: 'warning' })[o] || 'surgery';

export const canCompleteTasks = () => ['Nurse', 'Admin'].includes(state.user?.role);
export const canCancelTask = (t) => state.user?.role === 'Admin' || t.createdBy === state.user?.username;

function shortDue(v) {
  const d = parseServerDate(v);
  if (!d) return '';
  const now = new Date();
  const today = d.toDateString() === now.toDateString();
  return today ? `${pad2(d.getHours())}:${pad2(d.getMinutes())}` : `${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

const tag = (label, tone, ic) => h(`span.badge.dense.tone-${tone}`, ic ? icon(ic, 12) : null, label);

export function taskTile(t, { showPatient, onDone, onCancel, onClick } = {}) {
  const open = t.status === 'open';
  const highlight = !open ? null : t.overdue ? 'surgery' : t.dueSoon ? 'warning' : null;
  const tone = taskTone(t.type);
  const meta = [
    showPatient ? (t.patientName || t.pid) : null,
    t.dueAt ? s.dueAt(shortDue(t.dueAt)) : null,
    t.repeatHours != null ? s.repeatsEvery(t.repeatHours) : null,
    s.byUser(t.createdByRole ? `${t.createdBy} (${s.roleLabel(t.createdByRole)})` : t.createdBy),
  ].filter(Boolean).join('  ·  ');
  return h('div.card.task-tile', { style: highlight ? { background: `var(--${highlight}-tint)` } : null, onclick: onClick },
    h('span.task-icon', { style: { background: `var(--${tone}-tint)`, color: `var(--${tone})` } }, icon(taskIcon(t.type), 19)),
    h('div.task-main',
      h('div.badges',
        tag(s.taskTypeLabel(t.type), tone),
        open && t.overdue ? tag(s.overdue, 'surgery', 'alarm_rounded') : null,
        open && t.dueSoon ? tag(s.dueSoon, 'warning', 'schedule_rounded') : null,
        !open && !t.outcome ? tag(s.taskStatusLabel(t.status), 'neutral') : null,
        t.outcome ? tag(s.outcomeLabel(t.outcome), outcomeTone(t.outcome)) : null),
      h('div.task-text', { style: { color: open ? 'var(--text)' : 'var(--text-muted)', textDecoration: t.status === 'done' ? 'line-through' : null } }, t.text),
      h('div.task-meta', meta),
      t.outcomeNote ? h('div', { style: { fontSize: '12.5px' } }, t.outcomeNote) : null,
      !open && t.doneBy ? h('div.faint', { style: { fontSize: '11.5px' } }, `${s.byUser(t.doneBy)} · ${fmtDateTime(t.doneAt)}`) : null),
    onDone ? h('button.icon-btn', { type: 'button', title: s.markDone, onclick: (e) => { e.stopPropagation(); onDone(); } }, icon('check_circle_outline_rounded', 22, 'var(--success)')) : null,
    onCancel ? h('button.icon-btn', { type: 'button', title: s.cancelTask, onclick: (e) => { e.stopPropagation(); onCancel(); } }, icon('more_vert_rounded', 22)) : null);
}

export async function addTaskDialog(patient) {
  let type = 'note';
  let due = null;
  let dueLabel = null;
  let repeat = '';
  const text = field(s.taskDetails, { multiline: true, rows: 3, placeholder: s.taskDetailsHint });
  text.input.maxLength = 1000;
  const err = h('div', { style: { color: 'var(--surgery)', marginTop: '8px' }, hidden: true });
  const segs = h('div.segmented.full');
  const dueChips = h('div.chips');
  const repeatBox = h('div', { style: { marginTop: '12px' } });
  const timeInput = h('input', { type: 'time', style: { position: 'absolute', opacity: 0, pointerEvents: 'none', width: '1px' } });

  const draw = () => {
    segs.replaceChildren(...['note', 'medication', 'vitals'].map((t) => h(`button.seg${type === t ? '.on' : ''}`, { type: 'button', onclick: () => { type = t; draw(); } }, icon(taskIcon(t), 18), s.taskTypeLabel(t))));
    const now = new Date();
    const chip = (label, value) => h(`button.chip${dueLabel === label ? '.on' : ''}`, { type: 'button', onclick: () => { due = value; dueLabel = label; draw(); } }, label);
    dueChips.replaceChildren(
      chip(s.noDueTime, null), chip(s.dueNow, now),
      ...[1, 2, 4].map((hr) => chip(s.inHours(hr), new Date(now.getTime() + hr * 3600000))),
      h(`button.chip${dueLabel === s.pickTime ? '.on' : ''}`, { type: 'button', onclick: () => (timeInput.showPicker ? timeInput.showPicker() : timeInput.click()) },
        icon('schedule_rounded', 18), dueLabel === s.pickTime && due ? `${pad2(due.getHours())}:${pad2(due.getMinutes())}` : s.pickTime),
      timeInput);
    repeatBox.replaceChildren(type === 'note' ? '' : select(s.repeat, [['', s.repeatNone], ...[4, 6, 8, 12, 24].map((x) => [String(x), s.everyHours(x)])], { value: repeat, onChange: (v) => { repeat = v; } }));
  };
  timeInput.addEventListener('change', () => {
    if (!timeInput.value) return;
    const [hh, mm] = timeInput.value.split(':').map(Number);
    const now = new Date();
    let t = new Date(now.getFullYear(), now.getMonth(), now.getDate(), hh, mm);
    if (t < new Date(now.getTime() - 60000)) t = new Date(t.getTime() + 86400000);
    due = t;
    dueLabel = s.pickTime;
    draw();
  });
  draw();
  return dialog({
    title: s.addTask,
    content: () => h('div',
      h('div.muted', { style: { fontWeight: 700, marginBottom: '12px' } }, patient.pName || patient.pid),
      segs, h('div', { style: { height: '12px' } }), text,
      h('div.muted', { style: { fontSize: '13px', margin: '12px 0 6px' } }, s.dueTime), dueChips, repeatBox, err),
    actions: (close) => [
      button(s.cancel, { kind: 'text', onClick: () => close(false) }),
      button(s.save, {
        onClick: async (e) => {
          if (!text.input.value.trim()) { err.textContent = s.taskTextRequired; err.hidden = false; return; }
          e.currentTarget.disabled = true;
          try {
            await api.post('/api/tasks', {
              pid: patient.pid, type, text: text.input.value.trim(),
              ...(due ? { dueAt: due.toISOString() } : {}),
              ...(type !== 'note' && repeat ? { repeatHours: Number(repeat) } : {}),
            });
            close(true);
          } catch (ex) {
            err.textContent = ex.message; err.hidden = false; e.target.closest('button').disabled = false;
          }
        },
      }),
    ],
  }).then((v) => !!v);
}

export async function completeTask(t) {
  let outcome = null;
  let note = '';
  if (t.type === 'medication') {
    const answer = await medicationOutcome(t);
    if (!answer) return false;
    [outcome, note] = answer;
  }
  try {
    await api.post(`/api/tasks/${t.id}/done`, outcome ? { outcome, ...(note ? { note } : {}) } : undefined);
    return true;
  } catch (e) { toast(s.actionFailed(e.message), 'error'); return false; }
}

function medicationOutcome(t) {
  let outcome = null;
  const note = field(s.outcomeNoteLabel, { placeholder: s.outcomeNoteHint });
  note.input.maxLength = 500;
  const chips = h('div.chips');
  const hint = h('div.muted', { style: { fontSize: '12.5px', marginTop: '6px' }, hidden: true }, s.nextDoseStillScheduled);
  let ok;
  const draw = () => {
    chips.replaceChildren(...['given', 'given_late', 'refused', 'not_given'].map((o) => h(`button.chip${outcome === o ? '.on-' + outcomeTone(o) : ''}`, { type: 'button', onclick: () => { outcome = o; draw(); } }, s.outcomeLabel(o))));
    hint.hidden = !(t.repeatHours != null && (outcome === 'refused' || outcome === 'not_given'));
    if (ok) ok.disabled = !outcome;
  };
  draw();
  return dialog({
    title: s.medicationOutcomeQ,
    content: () => h('div', h('div.muted', { style: { fontWeight: 700, marginBottom: '12px' } }, t.text), chips, h('div', { style: { height: '12px' } }), note, hint),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), (ok = button(s.markDone, { disabled: true, onClick: () => close([outcome, note.input.value.trim()]) }))],
  });
}

export async function cancelTask(t) {
  if (!(await confirmDialog(s.cancelTaskQ, t.text, { ok: s.yes }))) return false;
  try { await api.del(`/api/tasks/${t.id}`); return true; } catch (e) { toast(s.actionFailed(e.message), 'error'); return false; }
}
