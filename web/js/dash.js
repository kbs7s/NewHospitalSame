// The dashboards' pieces (app/lib/widgets/dash_kit.dart, work_home.dart,
// stat_widgets.dart, ui_kit.dart AppAlert): summary column layout, the
// greeting card, number cards, department buttons, cards and tables.
import { h, icon } from './ui.js';
import { s } from './i18n.js';

/** SummaryLayout: the page's work, and the narrow summary column at the end. */
export function summaryLayout(summary, children) {
  return h('div.summary-layout',
    h('div.summary-main', children),
    summary && summary.length ? h('div.summary-side', summary) : null);
}

export function dashTop({ title, subtitle, pillLabel, pillValue, actions = [] }) {
  return h('div.card.dash-top',
    h('div.dash-top-text', h('div.dash-top-title', title), subtitle ? h('div.dash-top-sub', subtitle) : null),
    actions,
    pillLabel || pillValue != null ? h('div.dash-pill', pillLabel ? h('span', pillLabel) : null, pillValue != null ? h('b', String(pillValue)) : null) : null);
}

/** AppAlert: kind = info | warning | error | success */
export function appAlert({ kind = 'info', icon: ic, title, text, action, onAction, child }) {
  const tone = { info: 'brand', warning: 'warning', error: 'surgery', success: 'success' }[kind];
  return h(`div.app-alert.alert-${tone}`,
    icon(ic || { info: 'info_outline_rounded', warning: 'warning_amber_rounded', error: 'error_outline_rounded', success: 'check_circle_outline_rounded' }[kind], 22),
    h('div.app-alert-text', title ? h('b', title) : null, h(title ? 'span.muted' : 'span.strong', text), child || null),
    action ? h('button.btn.btn-outlined.btn-sm.app-alert-action', { type: 'button', onclick: onAction }, action) : null);
}

export function kpiGrid(cells) {
  const grid = h('div.card.kpi-grid2', cells);
  grid.style.setProperty('--kpi-n', Math.min(cells.length, 4));
  return grid;
}

export function kpi({ value, label, detail, onClick }) {
  return h(`div.kpi2${onClick ? '.click' : ''}`, { onclick: onClick },
    h('div.kpi-label', label), h('div.kpi-value', String(value)), detail ? h('div.kpi-sub', detail) : null);
}

/** DayTrend: ▲ +n vs yesterday */
export function dayTrend(series, upIsGood = true) {
  if (!series || series.length < 2) return null;
  const diff = series[series.length - 1] - series[series.length - 2];
  if (diff === 0) return h('span', s.dashSameAsYesterday);
  const good = (diff > 0) === upIsGood;
  return h('span', h('span', { style: { color: good ? 'var(--success)' : 'var(--surgery)', fontWeight: 700 } }, diff > 0 ? `▲ +${diff}` : `▼ ${diff}`), `  ${s.dashVsYesterday}`);
}

/** balancedColumns (dash_kit.dart) */
export function balancedColumns(n, max, min = 2) {
  if (n <= max) return Math.max(1, Math.min(n, max));
  for (let c = max; c >= min; c--) if (n % c === 0) return c;
  let best = max;
  for (let c = max; c >= min; c--) if (n % c > n % best) best = c;
  return best;
}

/** QuickGrid of QuickButtons; the column count follows the width (5/3/2). */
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
    h('span.quick-icon', icon(ic, 28), badge > 0 ? h('span.quick-badge', badge) : null),
    h('span.quick-label', label),
    caption ? h('span.quick-caption', caption) : null);
}

export function dashCard({ title, icon: ic, iconColor, action, child }) {
  const color = iconColor || 'var(--brand)';
  return h('div.card.dash-card',
    h('div.dash-card-head', h('span.title-bar', { style: { background: color } }), icon(ic, 18, color), h('b', title), action || null),
    h('div.dash-card-rule'),
    child);
}

export function linkButton(label, onClick) {
  return h('button.btn.btn-outlined.link-btn', { type: 'button', onclick: onClick }, h('span', label), icon('arrow_forward_rounded', 15));
}

/** DashTable: dark head, rows with hover. rows = [{cells, onClick}] */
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

// ---- WorkHome (widgets/work_home.dart): the summary column, the jobs card, the day's list ----
const UP_IS_BAD = new Set(['overdueTasks', 'openErrors', 'noRoom', 'waitingForRoom', 'pendingOrders', 'pendingExams', 'unpaidInvoices', 'lockedAccounts', 'changesWaiting']);

/** MetricCards: one KPI cell per metric (with the day's trend), up to 6 a row. */
export function metricCards(metrics, series = {}, alerts = 0) {
  const cells = Object.entries(metrics).map(([k, v]) => kpi({
    label: s.roleMetric(k),
    value: k === 'bloodCheckDone' ? (v === 1 ? s.yes : s.no) : v,
    detail: series[k] && series[k].length >= 2 ? dayTrend(series[k], !UP_IS_BAD.has(k)) : null,
  }));
  if (alerts > 0) cells.push(kpi({ label: s.needsAttention, value: alerts }));
  return kpiGrid(cells);
}

/** actions: [{label, icon, onClick, caption, badge, primary, add}] in groups [{title?, actions}] */
export function workHome({ summary = [], notices = [], actionsTitle, groups = [], actionsFooter, listTitle, listIcon = 'today_outlined', listCount, listAction, list, below = [] }) {
  const listCard = dashCard({ title: listCount == null ? listTitle : `${listTitle} (${listCount})`, icon: listIcon, action: listAction, child: list });
  return summaryLayout(
    [...summary.slice(0, 1), ...notices, ...summary.slice(1)].filter(Boolean),
    [groups.some((g) => g.actions.length) ? actionsCard(actionsTitle, groups, actionsFooter) : null, listCard, ...below].filter(Boolean));
}

const TONES = ['var(--brand)', 'var(--floor)', 'var(--warning)', '#475569', 'var(--success)', '#0891B2'];

function actionsCard(title, groups, footer) {
  const filled = groups.flatMap((g) => g.actions).find((a) => a.primary || a.add);
  const card = h('div.card.work-actions',
    h('div.dash-card-head', h('span.title-bar', { style: { background: 'var(--brand)' } }), h('b', title)),
    h('div.dash-card-rule', { style: { margin: '12px 0 14px' } }),
    groups.map((g, i) => h('div.work-group',
      g.title ? h('div.work-group-title', g.title) : null,
      h('div.work-grid', g.actions.map((a) => actionTile(a, TONES[i % TONES.length], a === filled))))),
    footer ? h('div', { style: { marginTop: '14px' } }, footer) : null);
  const fit = () => {
    const w = card.clientWidth - 32;
    const cols = w >= 340 ? Math.max(2, Math.min(5, Math.floor(w / 230))) : 1;
    card.querySelectorAll('.work-grid').forEach((g) => {
      g.style.gridTemplateColumns = `repeat(${cols}, minmax(0, 1fr))`;
      g.querySelectorAll('.work-tile.primary').forEach((t) => { t.style.gridColumn = cols >= 3 ? 'span 2' : ''; });
    });
  };
  new ResizeObserver(fit).observe(card);
  return card;
}

function actionTile(a, groupTone, solid) {
  const tone = a.color || (a.add ? 'var(--add)' : groupTone);
  return h(`button.work-tile${a.primary ? '.primary' : ''}${solid ? '.solid' : ''}`, { type: 'button', onclick: a.onClick, style: { '--tone': tone } },
    h('span.work-icon', icon(a.icon, a.primary ? 20 : 18)),
    h('span.work-text', h('b', a.label), a.caption ? h('small', a.caption) : null),
    a.badge > 0 ? h('span.work-badge', a.badge > 99 ? '99+' : a.badge) : a.primary ? icon('chevron_right', 18) : null);
}

/** RequestTable (ui_kit.dart): name + sub, time, type, a status pill. rows: [{name, sub, time, type, status, tone, onClick}] */
export function requestTable({ rows, nameHeader, timeHeader, typeHeader, statusHeader, empty }) {
  if (!rows.length) return h('div.muted', { style: { padding: '12px 0' } }, empty);
  return h('div.req-table',
    h('div.req-row.req-head', h('span', nameHeader), h('span', timeHeader), h('span', typeHeader), h('span', statusHeader)),
    rows.map((r) => h(`div.req-row${r.onClick ? '.click' : ''}`, { onclick: r.onClick },
      h('div.req-name', r.avatar || null, h('div', { style: { minWidth: 0 } }, h('b.ellipsis', r.name), r.sub ? h('small.ellipsis', r.sub) : null)),
      h('span.muted', { style: { fontSize: '12.5px' } }, r.time),
      h('span.ellipsis', r.type),
      h('span', h(`span.badge.tone-${r.tone}`, r.status)))));
}
