// Small building blocks shared by every screen: elements, icons, buttons,
// toasts, dialogs. They follow the app's widgets (ui_kit, dash_kit, toast).
import { ICONS } from './icons.js';
import { s } from './i18n.js';

/** h('div.card', {onclick}, child, 'text', [more]) */
export function h(tag, attrs, ...children) {
  const [name, ...classes] = tag.split('.');
  const el = document.createElement(name || 'div');
  if (classes.length) el.className = classes.join(' ');
  if (attrs && (typeof attrs !== 'object' || attrs instanceof Node || Array.isArray(attrs))) {
    children.unshift(attrs);
    attrs = null;
  }
  if (attrs) {
    for (const [k, v] of Object.entries(attrs)) {
      if (v == null || v === false) continue;
      if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2).toLowerCase(), v);
      else if (k === 'class') el.className += (el.className ? ' ' : '') + v;
      else if (k === 'style' && typeof v === 'object') {
        for (const [sk, sv] of Object.entries(v)) {
          if (sv == null) continue;
          if (sk.startsWith('--')) el.style.setProperty(sk, sv); else el.style[sk] = sv;
        }
      }
      else if (k === 'dataset') Object.assign(el.dataset, v);
      else if (k in el && k !== 'list' && typeof v !== 'string') el[k] = v;
      else el.setAttribute(k, v === true ? '' : v);
    }
  }
  append(el, children);
  return el;
}

/** replaceChildren that skips null/false and flattens arrays, as h() does. */
export function put(el, ...children) { el.replaceChildren(); append(el, children); return el; }

function append(el, children) {
  for (const c of children) {
    if (c == null || c === false) continue;
    if (Array.isArray(c)) append(el, c);
    else el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
}

/** A Material icon from the app's own icon font. */
export function icon(name, size, color) {
  const cp = ICONS[name] ?? ICONS[name.replace(/_(rounded|outlined)$/, '')];
  const el = document.createElement('i');
  el.className = 'mi' + (/(chevron|arrow)_(right|left|forward|back)/.test(name) ? ' mi-flip' : '');
  el.textContent = cp ? String.fromCodePoint(cp) : '';
  if (size) el.style.fontSize = size + 'px';
  if (color) el.style.color = color;
  el.setAttribute('aria-hidden', 'true');
  return el;
}

export function clear(el) { while (el.firstChild) el.removeChild(el.firstChild); return el; }

/** Buttons: kind = primary | outlined | text | tonal | danger | save | print | invoice | dark | glass */
export function button(label, { kind = 'primary', icon: ic, onClick, disabled, title, small, type = 'button', id } = {}) {
  return h(`button.btn.btn-${kind}${small ? '.btn-sm' : ''}`, { type, onclick: onClick, disabled, title, id },
    ic ? icon(ic, small ? 16 : 19) : null, label ? h('span', label) : null);
}

export function iconButton(name, { onClick, title, size = 20, cls = '' } = {}) {
  return h(`button.icon-btn${cls ? '.' + cls : ''}`, { type: 'button', onclick: onClick, title, 'aria-label': title }, icon(name, size));
}

// ---- Toasts (widgets/toast.dart): success, info, warning, error ----
let toastHost;
export function toast(message, kind = 'info', { duration, action, onAction } = {}) {
  if (!toastHost) toastHost = document.body.appendChild(h('div.toast-host'));
  const ic = { success: 'check_circle_rounded', error: 'error_outline_rounded', warning: 'warning_amber_rounded', info: 'info_outline_rounded' }[kind];
  const el = h(`div.toast.toast-${kind}`, icon(ic, 20), h('span', message),
    action ? h('button.btn.btn-text.btn-sm', { type: 'button', style: { color: 'inherit', fontWeight: 800, pointerEvents: 'auto' }, onclick: () => { el.remove(); onAction?.(); } }, action) : null);
  toastHost.append(el);
  const ms = duration || (kind === 'error' ? 5500 : 3200);
  setTimeout(() => el.classList.add('out'), ms);
  setTimeout(() => el.remove(), ms + 500);
}
export const errorToast = (e) => toast(s.actionFailed ? s.actionFailed(e.message || String(e)) : String(e.message || e), 'error');

// ---- Dialogs ----
/** Opens a dialog; content(close) builds its body. Resolves with what close() was given. */
export function dialog({ title, content, actions, wide, onOpen }) {
  return new Promise((resolve) => {
    const prev = document.activeElement;
    const back = h('div.dialog-back');
    const close = (v) => {
      back.classList.add('out');
      setTimeout(() => back.remove(), 150);
      document.removeEventListener('keydown', onKey, true);
      if (prev && prev.focus) prev.focus();
      resolve(v);
    };
    const onKey = (e) => { if (e.key === 'Escape') { e.stopPropagation(); close(undefined); } };
    const box = h(`div.dialog${wide ? '.dialog-wide' : ''}`, { role: 'dialog', 'aria-modal': 'true' },
      title ? h('h2.dialog-title', title) : null,
      h('div.dialog-body', content(close)),
      actions ? h('div.dialog-actions', actions(close)) : null);
    back.append(box);
    back.addEventListener('mousedown', (e) => { if (e.target === back) close(undefined); });
    document.addEventListener('keydown', onKey, true);
    document.body.append(back);
    const first = box.querySelector('input, select, textarea, button.btn-primary');
    if (first) first.focus();
    if (onOpen) onOpen(box, close);
  });
}

export function confirmDialog(title, body, { ok = s.ok, danger = false } = {}) {
  return dialog({
    title,
    content: () => h('p.dialog-text', body),
    actions: (close) => [
      button(s.cancel, { kind: 'text', onClick: () => close(false) }),
      button(ok, { kind: danger ? 'danger' : 'primary', onClick: () => close(true) }),
    ],
  });
}

// ---- Form fields: the app's outlined text boxes with a floating label ----
export function field(label, { value = '', type = 'text', prefix, suffix, required, placeholder, multiline, rows = 3, readOnly, onInput, onEnter, autocomplete, list, id, dir, min, max, step } = {}) {
  const input = multiline
    ? h('textarea', { rows, placeholder: placeholder || ' ', readOnly, id, dir })
    : h('input', { type, placeholder: placeholder || ' ', readOnly, autocomplete, id, dir, min, max, step });
  if (list) input.setAttribute('list', list);
  input.value = value ?? '';
  if (onInput) input.addEventListener('input', () => onInput(input.value));
  if (onEnter) input.addEventListener('keydown', (e) => { if (e.key === 'Enter' && !multiline) { e.preventDefault(); onEnter(); } });
  const wrap = h(`label.field${prefix ? '.has-prefix' : ''}${suffix ? '.has-suffix' : ''}${multiline ? '.multiline' : ''}`,
    prefix ? h('span.field-prefix', icon(prefix, 22)) : null,
    input,
    h('span.field-label', label + (required ? ' *' : '')),
    suffix || null);
  wrap.input = input;
  return wrap;
}

export function select(label, options, { value, onChange, required } = {}) {
  const sel = h('select', ...options.map(([v, text]) => h('option', { value: v }, text)));
  if (value != null) sel.value = value;
  if (onChange) sel.addEventListener('change', () => onChange(sel.value));
  const wrap = h('label.field.field-select', sel, h('span.field-label', label + (required ? ' *' : '')), h('span.field-caret', icon('expand_more', 20)));
  wrap.input = sel;
  return wrap;
}

// ---- Cards, badges, empty states ----
export const card = (...children) => h('div.card', ...children);

/** A soft tinted badge: tone = brand | surgery | floor | warning | success | neutral */
export function badge(text, tone = 'neutral', ic) {
  return h(`span.badge.tone-${tone}`, ic ? icon(ic, 14) : null, text);
}

export function emptyState(ic, title, hint) {
  return h('div.empty', h('div.empty-icon', icon(ic, 34)), h('div.empty-title', title), hint ? h('div.empty-hint', hint) : null);
}

export function spinner() { return h('div.spinner-wrap', h('div.spinner')); }

/** Initials for an avatar, as the app's patient cards. */
export function initials(name) {
  const parts = String(name || '').trim().split(/\s+/).filter(Boolean);
  if (!parts.length) return '?';
  return parts.length === 1 ? parts[0].slice(0, 2) : parts[0][0] + parts[1][0];
}

/** FloatingActionButton.extended: the page's main "add" button, bottom end corner. */
export function fab(label, ic, onClick) {
  return h('button.fab', { type: 'button', onclick: onClick }, icon(ic, 22), h('span', label));
}
