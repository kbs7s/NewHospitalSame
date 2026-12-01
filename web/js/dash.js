// Department & Dashboard UI Engine — Editorial Clinical Workspaces
// Powers Floor, Lab, Imaging, Billing, Blood Bank, Insurance, Accounts, Theatre & Roles.
import { h, icon } from './ui.js';
import { s } from './i18n.js';

/**
 * Modern full-width department layout:
 * Automatically promotes the header (`dashTop`) and first metric strip (`kpiGrid`)
 * to spacious full-width top bands, keeping extra side widgets (drawers, top lists,
 * notices) in a balanced contextual rail only when present.
 */
export function summaryLayout(summary, children) {
  const flat = (Array.isArray(summary) ? summary : [summary]).flat().filter(Boolean);
  const tops = [];
  const kpis = [];
  const alerts = [];
  const aside = [];

  for (const node of flat) {
    if (!(node instanceof Element)) { aside.push(node); continue; }
    if (node.classList.contains('dash-top')) tops.push(node);
    else if (node.classList.contains('kpi-grid2') && kpis.length === 0) kpis.push(node);
    else if (node.classList.contains('app-alert') || node.classList.contains('backup-warn')) alerts.push(node);
    else aside.push(node);
  }

  const mainChildren = (Array.isArray(children) ? children : [children]).flat().filter(Boolean);

  return h('div.dept-shell',
    tops.length ? h('div.dept-tops', tops) : null,
    kpis.length ? h('div.dept-kpis', kpis) : null,
    alerts.length ? h('div.dept-alerts', alerts) : null,
    aside.length
      ? h('div.dept-workspace.has-aside',
        h('div.dept-main', mainChildren),
        h('div.dept-aside', aside))
      : h('div.dept-workspace',
        h('div.dept-main', mainChildren)));
}

export function dashTop({ title, subtitle, pillLabel, pillValue, actions = [] }) {
  return h('div.card.dash-top.dept-hero',
    h('div.dash-top-text',
      h('div.dash-top-title', title),
      subtitle ? h('div.dash-top-sub', subtitle) : null),
    actions && actions.length ? h('div.dept-hero-actions', actions) : null,
    pillLabel || pillValue != null ? h('div.dept-hero-stat',
      pillLabel ? h('span.dept-hero-stat-label', pillLabel) : null,
      pillValue != null ? h('b.dept-hero-stat-val', String(pillValue)) : null) : null);
}

/** AppAlert: kind = info | warning | error | success */
export function appAlert({ kind = 'info', icon: ic, title, text, action, onAction, child }) {
  const tone = { info: 'brand', warning: 'warning', error: 'surgery', success: 'success' }[kind];
  return h(`div.app-alert.alert-${tone}`,
    h('span.app-alert-ic', icon(ic || { info: 'info_outline_rounded', warning: 'warning_amber_rounded', error: 'error_outline_rounded', success: 'check_circle_outline_rounded' }[kind], 20)),
    h('div.app-alert-text', title ? h('b', title) : null, h(title ? 'span.muted' : 'span.strong', text), child || null),
    action ? h('button.btn.btn-outlined.btn-sm.app-alert-action', { type: 'button', onclick: onAction }, action) : null);
}

export function kpiGrid(cells) {
  const valid = (cells || []).filter(Boolean);
  const grid = h('div.kpi-grid2.dept-kpi-row', valid);
  const cols = valid.length <= 2 ? Math.max(1, valid.length) : valid.length === 3 ? 3 : valid.length === 5 ? 5 : valid.length === 6 ? 6 : 4;
  grid.style.setProperty('--kpi-cols', String(Math.min(cols, 4)));
  grid.style.setProperty('--kpi-n', String(Math.min(valid.length, 4)));
  return grid;
}

export function kpi({ value, label, detail, onClick }) {
  return h(`div.card.kpi2.dept-kpi-card${onClick ? '.click' : ''}`, { onclick: onClick },
    h('div.kpi-label', label),
    h('div.kpi-value', String(value)),
    detail ? h('div.kpi-sub', detail) : null);
}

/** DayTrend: ▲ +n vs yesterday */
export function dayTrend(series, upIsGood = true) {
  if (!series || series.length < 2) return null;
  const diff = series[series.length - 1] - series[series.length - 2];
  if (diff === 0) return h('span', s.dashSameAsYesterday);
  const good = (diff > 0) === upIsGood;
  return h('span', h('span', { style: { color: good ? 'var(--success)' : 'var(--surgery)', fontWeight: 700 } }, diff > 0 ? `▲ +${diff}` : `▼ ${diff}`), `  ${s.dashVsYesterday}`);
}

/** balancedColumns */
export function balancedColumns(n, max, min = 2) {
  if (n <= max) return Math.max(1, Math.min(n, max));
  for (let c = max; c >= min; c--) if (n % c === 0) return c;
  let best = max;
  for (let c = max; c >= min; c--) if (n % c > n % best) best = c;
  return best;
}

/** QuickGrid of QuickButtons */
export function quickGrid(buttons) {
  const grid = h('div.quick-grid', buttons);
  const fit = () => {
    const w = grid.clientWidth || 800;
    const max = w >= 1000 ? 5 : w >= 600 ? 3 : 2;
    grid.style.gridTemplateColumns = `repeat(${balancedColumns(buttons.length, max)}, minmax(0, 1fr))`;
  };
  new ResizeObserver(fit).observe(grid);
  return grid;
}

export function quickButton({ icon: ic, label, caption, onClick, badge = 0 }) {
  return h('button.quick-btn', { type: 'button', onclick: onClick },
    h('span.quick-icon', icon(ic, 24), badge > 0 ? h('span.quick-badge', badge) : null),
    h('span.quick-label', label),
    caption ? h('span.quick-caption', caption) : null);
}

export function dashCard({ title, icon: ic, iconColor, action, child }) {
  const color = iconColor || 'var(--dept-accent, var(--brand))';
  return h('div.card.dash-card',
    h('div.dash-card-head',
      ic ? h('span.dash-card-ic', { style: { '--ic-tone': color } }, icon(ic, 18)) : null,
      h('b', title),
      action || null),
    h('div.dash-card-rule'),
    child);
}

export function linkButton(label, onClick) {
  return h('button.btn.btn-outlined.link-btn', { type: 'button', onclick: onClick }, h('span', label), icon('arrow_forward_rounded', 15));
}

/** DashTable: clean scannable clinical grid */
export function dashTable({ columns, flex, rows, empty, numeric = [] }) {
  const tpl = flex.map((f) => `minmax(0, ${f}fr)`).join(' ');
  const line = (cells, cls) => h(`div.dt-row${cls || ''}`, { style: { gridTemplateColumns: tpl } },
    cells.map((c, i) => h(`div.dt-cell${numeric.includes(i) ? '.num' : ''}`, c)));
  return h('div.dash-table',
    line(columns.map((c) => h('span', c)), '.dt-head'),
    rows.length ? rows.map((r) => {
      const el = line(r.cells, r.onClick ? '.click' : '');
      if (r.onClick) el.addEventListener('click', r.onClick);
      return el;
    }) : h('div.dt-empty', empty));
}

export function dashTag(text, tone = 'brand', ic) {
  return h(`span.badge.tone-${tone}`, ic ? icon(ic, 13) : null, text);
}

/** TopBars: a name and a bar for each (name, n). */
export function topBars(items, empty) {
  if (!items.length) return h('div.dt-empty', empty);
  const max = items.reduce((m, [, n]) => Math.max(m, n), 1);
  return h('div.top-bars', items.map(([name, n]) => h('div.top-bar',
    h('span.top-bar-name', { title: name }, name),
    h('span.top-bar-track', h('span.top-bar-fill', { style: { width: `${(n / max) * 100}%` } })),
    h('b', String(n)))));
}

// ---- WorkHome: unified modern department home ----
const UP_IS_BAD = new Set(['overdueTasks', 'openErrors', 'noRoom', 'waitingForRoom', 'pendingOrders', 'pendingExams', 'unpaidInvoices', 'lockedAccounts', 'changesWaiting']);

export function metricCards(metrics, series = {}, alerts = 0) {
  const cells = Object.entries(metrics).map(([k, v]) => kpi({
    label: s.roleMetric(k),
    value: k === 'bloodCheckDone' ? (v === 1 ? s.yes : s.no) : v,
    detail: series[k] && series[k].length >= 2 ? dayTrend(series[k], !UP_IS_BAD.has(k)) : null,
  }));
  if (alerts > 0) cells.push(kpi({ label: s.needsAttention, value: alerts }));
  return kpiGrid(cells);
}

export function workHome({ summary = [], notices = [], actionsTitle, groups = [], actionsFooter, listTitle, listIcon = 'today_outlined', listCount, listAction, list, below = [] }) {
  const listCard = dashCard({
    title: listCount == null ? listTitle : `${listTitle} (${listCount})`,
    icon: listIcon,
    action: listAction,
    child: list,
  });
  return summaryLayout(
    [...summary.slice(0, 1), ...summary.slice(1), ...notices].filter(Boolean),
    [groups.some((g) => g.actions.length) ? actionsCard(actionsTitle, groups, actionsFooter) : null, listCard, ...below].filter(Boolean));
}

const TONES = ['var(--dept-accent, var(--brand))', 'var(--floor)', 'var(--warning)', '#475569', 'var(--success)', '#0891B2'];

function actionsCard(title, groups, footer) {
  const filled = groups.flatMap((g) => g.actions).find((a) => a.primary || a.add);
  const card = h('div.card.work-actions.dept-actions-card',
    h('div.dash-card-head',
      h('span.dash-card-ic', { style: { '--ic-tone': 'var(--dept-accent, var(--brand))' } }, icon('bolt_rounded', 18)),
      h('b', title)),
    h('div.dash-card-rule', { style: { margin: '12px 0 14px' } }),
    groups.map((g, i) => h('div.work-group',
      g.title ? h('div.work-group-title', g.title) : null,
      h('div.work-grid.dept-work-grid', g.actions.map((a) => actionTile(a, TONES[i % TONES.length], a === filled))))),
    footer ? h('div.dept-actions-footer', footer) : null);
  const fit = () => {
    const w = card.clientWidth - 32;
    const cols = w >= 420 ? Math.max(2, Math.min(4, Math.floor(w / 220))) : 1;
    card.querySelectorAll('.work-grid').forEach((g) => {
      g.style.gridTemplateColumns = `repeat(${cols}, minmax(0, 1fr))`;
      g.querySelectorAll('.work-tile.primary').forEach((t) => { t.style.gridColumn = cols >= 3 ? 'span 2' : ''; });
    });
  };
  new ResizeObserver(fit).observe(card);
  return card;
}

function actionTile(a, groupTone, solid) {
  const tone = a.color || (a.add ? 'var(--dept-accent, var(--brand))' : groupTone);
  return h(`button.work-tile.dept-action-tile${a.primary ? '.primary' : ''}${solid ? '.solid' : ''}`, {
    type: 'button',
    onclick: a.onClick,
    style: { '--tone': tone },
  },
  h('span.work-icon', icon(a.icon, a.primary ? 20 : 19)),
  h('span.work-text', h('b', a.label), a.caption ? h('small', a.caption) : null),
  a.badge > 0 ? h('span.work-badge', a.badge > 99 ? '99+' : a.badge) : icon('chevron_right_rounded', 18));
}

/** RequestTable: high-density clinical queue table */
export function requestTable({ rows, nameHeader, timeHeader, typeHeader, statusHeader, empty }) {
  if (!rows.length) return h('div.dt-empty', empty);
  return h('div.req-table',
    h('div.req-row.req-head', h('span', nameHeader), h('span', timeHeader), h('span', typeHeader), h('span', statusHeader)),
    rows.map((r) => h(`div.req-row${r.onClick ? '.click' : ''}`, { onclick: r.onClick },
      h('div.req-name', r.avatar || null, h('div', { style: { minWidth: 0 } }, h('b.ellipsis', r.name), r.sub ? h('small.ellipsis', r.sub) : null)),
      h('span.muted.num', { style: { fontSize: '12.5px' } }, r.time),
      h('span.ellipsis', r.type),
      h('span', h(`span.badge.tone-${r.tone}`, r.status)))));
}
