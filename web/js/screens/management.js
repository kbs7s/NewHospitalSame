// 1.33.0: the management dashboard — the hospital month by month.
// Stat tiles for "now", then one small single-series bar chart per measure
// (no two-scale charts; each chart's title names its measure), a hover
// tooltip on every bar, a table view, print and CSV. Counts and sums only.
import { api } from '../api.js';
import { isArabic, fmtInt } from '../i18n.js';
import { h, put, button, toast, spinner } from '../ui.js';
import { money } from '../state.js';
import { adminPage } from './admin.js';
import { downloadCsv } from '../csv.js';

const tr = (en, ar) => (isArabic() ? ar : en);
const MONTHS_AR = ['كانون الثاني', 'شباط', 'آذار', 'نيسان', 'أيار', 'حزيران', 'تموز', 'آب', 'أيلول', 'تشرين الأول', 'تشرين الثاني', 'كانون الأول'];
const MONTHS_EN = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const MONTHS_AR_SHORT = ['ك2', 'شباط', 'آذار', 'نيسان', 'أيار', 'حزيران', 'تموز', 'آب', 'أيلول', 'ت1', 'ت2', 'ك1'];
const monthName = (key, long) => {
  const [y, m] = key.split('-').map(Number);
  if (!long) return (isArabic() ? MONTHS_AR_SHORT : MONTHS_EN)[m - 1];
  return `${(isArabic() ? MONTHS_AR : MONTHS_EN)[m - 1]} ${y}`;
};

// The measures, in the order shown. kind: count | money | days.
const MEASURES = [
  ['admissions', 'Admissions', 'الدخول', 'count'],
  ['discharges', 'Discharges', 'الخروج', 'count'],
  ['avgStayDays', 'Average stay (days)', 'متوسط الإقامة (يوم)', 'days'],
  ['invoiced', 'Invoiced', 'المفوتر', 'money'],
  ['collected', 'Collected (payments + deposits − refunds)', 'المحصّل (دفعات + أمانات − إرجاع)', 'money'],
  ['lab', 'Lab samples and ward requests', 'عينات وطلبات المختبر', 'count'],
  ['imaging', 'Imaging orders', 'طلبات الأشعة', 'count'],
  ['operations', 'Operations', 'العمليات', 'count'],
  ['prescriptions', 'Prescriptions', 'الوصفات', 'count'],
  ['pharmacySales', 'Pharmacy sales', 'مبيعات الصيدلية', 'money'],
];
const fmt = (v, kind) => (kind === 'money' ? money(v) : kind === 'days' ? (Number(v) || 0).toFixed(1) : fmtInt(v));

const NS = 'http://www.w3.org/2000/svg';
function svg(tag, attrs = {}, ...kids) {
  const el = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v != null) el.setAttribute(k, v);
  for (const k of kids.flat()) if (k != null) el.append(k);
  return el;
}

/** Rounded "nice" top for the y-axis. */
function niceMax(v) {
  if (v <= 0) return 1;
  const p = 10 ** Math.floor(Math.log10(v));
  for (const m of [1, 2, 2.5, 5, 10]) if (m * p >= v) return m * p;
  return 10 * p;
}

/** One measure as bars over the months, with a hover tooltip. */
function barChart(months, key, kind, tip) {
  const W = 360, H = 150, L = 44, B = 22, T = 10, R = 6;
  const vals = months.map((m) => Number(m[key]) || 0);
  const max = niceMax(Math.max(...vals));
  const pw = W - L - R, ph = H - T - B;
  const step = pw / vals.length;
  const bw = Math.max(4, Math.min(28, step - 2)); // 2px gap between bars
  const y = (v) => T + ph - (v / max) * ph;
  const rtl = document.documentElement.dir === 'rtl';
  const xOf = (i) => (rtl ? L + pw - (i + 1) * step : L + i * step) + (step - bw) / 2;
  const short = (v) => (kind === 'money' ? (v >= 1e6 ? `${+(v / 1e6).toFixed(1)}M` : v >= 1e3 ? `${+(v / 1e3).toFixed(0)}K` : String(v)) : kind === 'days' ? v.toFixed(1) : fmtInt(v));
  const grid = [0, 0.5, 1].map((f) => svg('g', {},
    svg('line', { x1: L, x2: W - R, y1: y(max * f), y2: y(max * f), stroke: 'var(--divider, #e5e7eb)', 'stroke-width': 1 }),
    svg('text', { x: L - 6, y: y(max * f) + 3.5, 'text-anchor': 'end', 'font-size': 10, fill: 'var(--text-faint, #94a3b8)' }, short(max * f))));
  const last = vals.length - 1;
  const bars = vals.map((v, i) => {
    const top = y(v), hgt = T + ph - top;
    const x = xOf(i);
    // 4px rounded top, square at the baseline.
    const r = Math.min(4, bw / 2, hgt);
    const d = hgt <= 0 ? '' : `M${x},${T + ph}V${top + r}Q${x},${top} ${x + r},${top}H${x + bw - r}Q${x + bw},${top} ${x + bw},${top + r}V${T + ph}Z`;
    const g = svg('g', { tabindex: 0, 'data-i': i, style: 'cursor:default;outline:none' },
      svg('rect', { x: x - (step - bw) / 2, y: T, width: step, height: ph, fill: 'transparent' }), // hit area bigger than the bar
      d ? svg('path', { d, fill: i === last ? 'var(--brand)' : 'color-mix(in srgb, var(--brand) 55%, transparent)' }) : null);
    const show = (e) => tip.show(e, g, `${monthName(months[i].month, true)}`, fmt(v, kind));
    g.addEventListener('mouseenter', show);
    g.addEventListener('focus', show);
    g.addEventListener('mouseleave', tip.hide);
    g.addEventListener('blur', tip.hide);
    return g;
  });
  // Month initials under the axis; every other one when crowded.
  const labels = months.map((m, i) => (vals.length > 8 && (last - i) % 2 ? null
    : svg('text', { x: xOf(i) + bw / 2, y: H - 6, 'text-anchor': 'middle', 'font-size': 10, fill: 'var(--text-muted, #64748b)' }, monthName(m.month))));
  // Direct label: the current month's value only.
  const lastLabel = vals[last] > 0 ? svg('text', { x: xOf(last) + bw / 2, y: y(vals[last]) - 4, 'text-anchor': 'middle', 'font-size': 10.5, 'font-weight': 700, fill: 'var(--text, #0f172a)' }, short(vals[last])) : null;
  return svg('svg', { viewBox: `0 0 ${W} ${H}`, width: '100%', role: 'img', 'aria-label': key, style: 'display:block;overflow:visible' },
    grid, bars, labels, lastLabel,
    svg('line', { x1: L, x2: W - R, y1: T + ph, y2: T + ph, stroke: 'var(--text-faint, #94a3b8)', 'stroke-width': 1 }));
}

function tooltip() {
  const el = h('div', { role: 'tooltip', style: { position: 'fixed', zIndex: 60, pointerEvents: 'none', background: 'var(--surface, #fff)', color: 'var(--text)', border: '1px solid var(--divider, #e5e7eb)', borderRadius: '8px', padding: '6px 10px', fontSize: '12.5px', boxShadow: '0 4px 14px rgba(0,0,0,.12)', display: 'none' } });
  document.body.append(el);
  return {
    el,
    show(e, target, title, value) {
      put(el, h('div.muted', { style: { fontSize: '11.5px' } }, title), h('b', { dir: 'ltr' }, value));
      el.style.display = 'block';
      const r = target.getBoundingClientRect();
      el.style.left = `${Math.min(window.innerWidth - el.offsetWidth - 8, Math.max(8, r.left + r.width / 2 - el.offsetWidth / 2))}px`;
      el.style.top = `${Math.max(8, r.top - el.offsetHeight - 6)}px`;
    },
    hide() { el.style.display = 'none'; },
  };
}

export function render(el, ctx) {
  let months = 12;
  let view = 'charts';
  const body = adminPage(el, ctx, tr('Management dashboard', 'لوحة الإدارة'), { maxWidth: 1180 });
  body.style.padding = '18px 16px 80px';
  const tip = tooltip();
  const host = h('div');
  let data = null;

  const seg = (opts, cur, onPick) => h('div', { role: 'group', style: { display: 'inline-flex', border: '1px solid var(--divider, #e5e7eb)', borderRadius: '10px', overflow: 'hidden' } },
    opts.map(([v, label]) => h('button', { type: 'button', 'aria-pressed': String(v === cur), onclick: () => onPick(v),
      style: { padding: '6px 12px', border: 0, cursor: 'pointer', fontFamily: 'inherit', fontWeight: 600, background: v === cur ? 'var(--brand)' : 'transparent', color: v === cur ? '#fff' : 'var(--text)' } }, label)));

  function toolbar() {
    return h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center', marginBottom: '14px' } },
      seg([[6, tr('6 months', '6 أشهر')], [12, tr('12 months', '12 شهراً')], [24, tr('24 months', '24 شهراً')]], months, (v) => { months = v; load(); }),
      seg([['charts', tr('Charts', 'رسوم')], ['table', tr('Table', 'جدول')]], view, (v) => { view = v; paint(); }),
      h('span', { style: { flex: 1 } }),
      button(tr('Excel (CSV)', 'Excel (CSV)'), { kind: 'outlined', icon: 'file_download_outlined', onClick: csv }),
      button(tr('Print', 'طباعة'), { kind: 'outlined', icon: 'print_outlined', onClick: () => { view = 'table'; paint(); setTimeout(() => window.print(), 50); } }));
  }

  const tile = (label, value, sub) => h('div.card', { style: { padding: '14px 16px' } },
    h('div.muted', { style: { fontSize: '12.5px' } }, label),
    h('div', { dir: 'ltr', style: { fontSize: '26px', fontWeight: 800, lineHeight: 1.25, textAlign: 'start' } }, value),
    sub ? h('div.muted', { style: { fontSize: '12px' } }, sub) : null);

  function paint() {
    if (!data) return;
    const ms = data.months;
    const cur = ms[ms.length - 1];
    const prev = ms[ms.length - 2];
    const delta = (k) => (prev && prev[k] ? `${cur[k] >= prev[k] ? '▲' : '▼'} ${tr('vs', 'مقابل')} ${fmt(prev[k], MEASURES.find((m) => m[0] === k)[3])} ${tr('last month', 'الشهر الماضي')}` : null);
    const now = data.now;
    const tiles = h('div', { style: { display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(175px, 1fr))', gap: '12px', marginBottom: '16px' } },
      tile(tr('Patients in hospital now', 'المرضى في المستشفى الآن'), fmtInt(now.inHospital), now.waitingForRoom ? tr(`${now.waitingForRoom} waiting for a room`, `${now.waitingForRoom} بانتظار غرفة`) : null),
      tile(tr('Bed occupancy', 'إشغال الأسرّة'), now.occupancyPct == null ? '—' : `${now.occupancyPct}%`,
        tr(`${now.bedsUsed} of ${now.beds} beds · ${now.roomsUsed} of ${now.rooms} rooms`, `${now.bedsUsed} من ${now.beds} سرير · ${now.roomsUsed} من ${now.rooms} غرفة`)
        + (now.overBeds ? tr(` · ${now.overBeds} over the beds`, ` · ${now.overBeds} زيادة على الأسرّة`) : '')),
      tile(tr('Still owed (all invoices)', 'المبالغ غير المسددة'), money(now.outstanding)),
      tile(tr(`Invoiced in ${monthName(cur.month, true)}`, `المفوتر في ${monthName(cur.month, true)}`), money(cur.invoiced), delta('invoiced')),
      tile(tr(`Collected in ${monthName(cur.month, true)}`, `المحصّل في ${monthName(cur.month, true)}`), money(cur.collected), delta('collected')),
      tile(tr(`Admissions in ${monthName(cur.month, true)}`, `الدخول في ${monthName(cur.month, true)}`), fmtInt(cur.admissions), delta('admissions')));
    if (view === 'table') {
      put(host, toolbar(), tiles, h('div.card', { style: { padding: '8px', overflowX: 'auto' } }, h('table.data-table', { style: { width: '100%', fontSize: '13px' } },
        h('thead', h('tr', h('th', tr('Month', 'الشهر')), MEASURES.map(([, en, ar]) => h('th', tr(en, ar))))),
        h('tbody', ms.slice().reverse().map((m) => h('tr', h('td', h('b', monthName(m.month, true))), MEASURES.map(([k, , , kind]) => h('td', { dir: 'ltr' }, fmt(m[k], kind)))))))));
      return;
    }
    put(host, toolbar(), tiles, h('div', { style: { display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(330px, 1fr))', gap: '12px' } },
      MEASURES.map(([k, en, ar, kind]) => h('div.card', { style: { padding: '12px 14px 8px' } },
        h('div', { style: { display: 'flex', justifyContent: 'space-between', gap: '8px', alignItems: 'baseline' } },
          h('b', { style: { fontSize: '14px' } }, tr(en, ar)),
          kind === 'days' ? null : h('span.muted', { style: { fontSize: '12px' } }, `${tr('Total', 'المجموع')}: `, h('span', { dir: 'ltr' }, fmt(ms.reduce((a, m) => a + (Number(m[k]) || 0), 0), kind)))),
        barChart(ms, k, kind, tip)))),
    h('div.muted', { style: { fontSize: '12px', marginTop: '10px' } }, tr('Counts and sums only; no patient appears. Months in the server PC\'s local time. Invoiced = closed, not cancelled invoices; collected = payments + deposits − refunds.', 'أعداد ومجاميع فقط؛ لا يظهر أي مريض. الأشهر بتوقيت حاسوب الخادم. المفوتر = الفواتير المغلقة غير الملغاة؛ المحصّل = الدفعات + الأمانات − الإرجاع.')));
  }

  function csv() {
    if (!data) return;
    downloadCsv(`management-${data.months[0].month}-${data.months[data.months.length - 1].month}`,
      [tr('Month', 'الشهر'), ...MEASURES.map(([, en, ar]) => tr(en, ar))],
      data.months.map((m) => [m.month, ...MEASURES.map(([k]) => m[k])]));
  }

  async function load() {
    put(host, spinner());
    try { data = await api.get('/api/reports/management', { months: String(months) }); } catch (e) { toast(e.message, 'error'); put(host, h('div.empty', e.message)); return; }
    paint();
  }

  body.append(host);
  load();
  return () => tip.el.remove();
}
