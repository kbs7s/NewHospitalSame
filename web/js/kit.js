// The department programs' pieces (dash_kit.dart ActionBar, BigButton,
// QuickRecall, RowChip; money_widgets.dart askReason; approvals'
// "sent for approval"), shared by pharmacy, billing, insurance, letters…
import { h, icon, button, dialog, field, toast } from './ui.js';
import { s } from './i18n.js';

/** A card with big coloured buttons at the start and the quick recall at the end. */
export function actionBar(buttons, recall) {
  return h('div.card.action-bar', h('div.action-buttons', buttons), recall || null);
}

/** BigButton: solid in its colour, or outlined with the colour on its icon. */
export function bigButton(label, ic, { color = 'var(--brand)', onClick, filled = true, disabled } = {}) {
  return filled
    ? h('button.btn.big-btn', { type: 'button', onclick: onClick, disabled, style: { background: color, color: '#fff' } }, icon(ic, 19), h('span', label))
    : h('button.btn.btn-outlined.big-btn.big-outline', { type: 'button', onclick: onClick, disabled }, icon(ic, 19, disabled ? null : color), h('span', label));
}

/** QuickRecall: type a number and press Enter. */
export function quickRecall(label, hint, onRecall) {
  const input = h('input.box', { type: 'text', inputMode: 'numeric', placeholder: hint });
  const go = () => { const v = input.value.trim(); if (v) onRecall(v); };
  input.addEventListener('keydown', (e) => { if (e.key === 'Enter') go(); });
  return h('div.quick-recall', h('b', label), input, h('button.icon-btn', { type: 'button', onclick: go, title: label }, icon('search_rounded', 20)));
}

/** RowChip: a small soft action in a row. */
export function rowChip(label, color = 'var(--brand)', onClick) {
  return h('button.row-chip', { type: 'button', onclick: onClick, style: { '--tone': color } }, label);
}

/** askReason: a reason is required; resolves to it, or null. */
export async function askReason({ title, body, action }) {
  const f = field(s.reason);
  const ok = await dialog({
    title,
    content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px', paddingTop: '6px' } }, body ? h('p.dialog-text', body) : null, f),
    actions: (close) => [
      button(s.cancel, { kind: 'text', onClick: () => close(false) }),
      button(action, { onClick: () => { if (!f.input.value.trim()) { f.classList.add('error'); toast(s.reasonRequired, 'warning'); } else close(true); } }),
    ],
  });
  return ok ? f.input.value.trim() : null;
}

export const sentForApproval = () => toast(s.sentForApproval, 'info');

/** A search box that runs `onSearch` on Enter (or as you type with `live`). */
export function searchBox(hint, onSearch, { live = false, width = 300, value = '' } = {}) {
  const input = h('input', { type: 'text', placeholder: hint, value });
  let t;
  if (live) input.addEventListener('input', () => { clearTimeout(t); t = setTimeout(() => onSearch(input.value), 250); });
  input.addEventListener('keydown', (e) => { if (e.key === 'Enter') onSearch(input.value); });
  const box = h('label.search-box', { style: { flex: `0 1 ${width}px`, minWidth: '200px' } }, icon('search_rounded'), input);
  box.input = input;
  return box;
}

/** A choice chip (filter): on = selected. */
export function chip(label, on, onClick, ic) {
  return h(`button.chip${on ? '.on' : ''}`, { type: 'button', onclick: onClick }, ic ? icon(ic, 16) : null, label);
}

/** Today as YYYY-MM-DD (the server PC's day format). */
export function today() {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

/** A simple date field (YYYY-MM-DD). */
export function dateField(label, value, onChange) {
  const f = field(label, { value, type: 'date' });
  f.input.addEventListener('change', () => onChange(f.input.value));
  return f;
}
