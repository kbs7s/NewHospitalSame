// A patient's lab history: every saved report of the patient, and a test's
// values over time on a chart with the normal range shaded (the BioMed LIS
// "Patient archive & trends"). Also used by the workstation for the
// previous result of each test (delta check).
import { api } from '../api.js';
import { isArabic } from '../i18n.js';
import { h, icon, button, dialog, spinner, emptyState } from '../ui.js';
import { dashTag } from '../dash.js';
import { rangeFor, labFlagFull, labRange, isCritical } from '../lab_model.js';

const t = (en, ar) => (isArabic() ? ar : en);
const num = (v) => { const x = Number(String(v ?? '').trim().replace(',', '.')); return String(v ?? '').trim() === '' || Number.isNaN(x) ? null : x; };

/** The patient's saved reports, oldest first (matched by file number, else by exact name). */
export async function patientReports({ pid, name }) {
  const q = (name || pid || '').trim();
  if (!q) return [];
  let rows = [];
  try { rows = await api.get('/api/lab/reports', { q }); } catch { rows = []; }
  if (pid && !rows.some((r) => r.pid === pid)) {
    try { rows = rows.concat(await api.get('/api/lab/reports', { q: pid })); } catch { /* keep */ }
  }
  const seen = new Set();
  return rows
    .filter((r) => (pid ? r.pid === pid : (r.patientName || '').trim() === q))
    .filter((r) => (seen.has(r.id) ? false : seen.add(r.id)))
    .sort((a, b) => String(a.day).localeCompare(String(b.day)) || a.id - b.id);
}

/** For each test id, the latest value before `excludeId`'s report: {value, day}. */
export function previousValues(reports, excludeId) {
  const out = {};
  for (const r of reports) {
    if (r.id === excludeId) continue;
    for (const [id, v] of Object.entries(r.results || {})) if (String(v).trim()) out[id] = { value: v, day: r.day };
  }
  return out;
}

/** Δ% between two numeric values, or null. */
export function deltaPercent(now, before) {
  const a = num(now), b = num(before);
  if (a == null || b == null || b === 0) return null;
  return ((a - b) / Math.abs(b)) * 100;
}

function chart(points, range) {
  const W = 680, H = 250, L = 46, R = 14, T = 14, B = 34;
  const vals = points.map((p) => p.n);
  let lo = Math.min(...vals, range.low ?? Infinity);
  let hi = Math.max(...vals, range.high ?? -Infinity);
  if (lo === hi) { lo -= 1; hi += 1; }
  const pad = (hi - lo) * 0.12;
  lo -= pad; hi += pad;
  const x = (i) => L + (points.length === 1 ? (W - L - R) / 2 : (i * (W - L - R)) / (points.length - 1));
  const y = (v) => T + (1 - (v - lo) / (hi - lo)) * (H - T - B);
  const ns = 'http://www.w3.org/2000/svg';
  const el = (tag, attrs, text) => { const e = document.createElementNS(ns, tag); for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v); if (text != null) e.textContent = text; return e; };
  const svg = el('svg', { viewBox: `0 0 ${W} ${H}`, width: '100%', role: 'img', 'aria-label': t('Results over time', 'النتائج عبر الزمن') });
  svg.style.maxWidth = `${W}px`;
  svg.style.display = 'block';
  // Normal band.
  if (range.low != null || range.high != null) {
    const top = y(range.high ?? hi), bottom = y(range.low ?? lo);
    svg.append(el('rect', { x: L, y: top, width: W - L - R, height: Math.max(0, bottom - top), fill: 'var(--success)', 'fill-opacity': '0.12' }));
  }
  // Grid and y labels.
  for (let k = 0; k <= 4; k++) {
    const v = lo + ((hi - lo) * k) / 4;
    svg.append(el('line', { x1: L, x2: W - R, y1: y(v), y2: y(v), stroke: 'var(--divider)', 'stroke-width': 1 }));
    svg.append(el('text', { x: L - 6, y: y(v) + 4, 'text-anchor': 'end', 'font-size': 11, fill: 'var(--text-muted)' }, String(Math.round(v * 100) / 100)));
  }
  // The line and the points.
  svg.append(el('polyline', { points: points.map((p, i) => `${x(i)},${y(p.n)}`).join(' '), fill: 'none', stroke: 'var(--brand)', 'stroke-width': 2 }));
  points.forEach((p, i) => {
    const color = isCritical(p.flag) ? 'var(--surgery)' : p.flag === 'H' || p.flag === 'L' ? 'var(--warning)' : 'var(--brand)';
    const c = el('circle', { cx: x(i), cy: y(p.n), r: isCritical(p.flag) ? 6 : 4.5, fill: color, stroke: 'var(--surface)', 'stroke-width': 1.5 });
    c.append(el('title', {}, `${p.day}: ${p.value}${p.flag && p.flag !== 'N' ? ` (${p.flag})` : ''}`));
    svg.append(c);
    const anchor = points.length > 1 && i === 0 ? 'start' : points.length > 1 && i === points.length - 1 ? 'end' : 'middle';
    if (points.length <= 12 || i % Math.ceil(points.length / 12) === 0 || i === points.length - 1) svg.append(el('text', { x: x(i), y: H - 12, 'text-anchor': anchor, 'font-size': 10.5, fill: 'var(--text-muted)' }, String(p.day || '').slice(2)));
  });
  return svg;
}

/** The trend dialog for one patient. */
export async function openTrend({ pid, name, gender, tests, focusTestId }) {
  let reports = null;
  let testId = focusTestId != null ? String(focusTestId) : null;
  const body = h('div', { style: { width: '760px', maxWidth: '100%', minHeight: '320px' } }, spinner());
  const draw = () => {
    if (!reports.length) { body.replaceChildren(emptyState('timeline_outlined', t('No saved reports for this patient', 'لا توجد تقارير محفوظة لهذا المريض'))); return; }
    // Numeric tests with at least one value, the most-measured first.
    const counts = new Map();
    for (const r of reports) for (const [id, v] of Object.entries(r.results || {})) if (num(v) != null) counts.set(id, (counts.get(id) || 0) + 1);
    const options = (tests || []).filter((x) => counts.has(String(x.id))).sort((a, b) => counts.get(String(b.id)) - counts.get(String(a.id)) || a.name.localeCompare(b.name));
    if (!options.length) { body.replaceChildren(emptyState('timeline_outlined', t('No numeric results to chart', 'لا توجد نتائج رقمية لرسمها'))); return; }
    if (!testId || !options.some((x) => String(x.id) === testId)) testId = String(options[0].id);
    const test = options.find((x) => String(x.id) === testId);
    const range = rangeFor(gender || 'Male', test);
    const points = reports.filter((r) => num(r.results?.[testId]) != null).map((r) => {
      const value = r.results[testId];
      return { day: r.day, value, n: num(value), flag: labFlagFull(test, value, rangeFor(r.gender || gender || 'Male', test)), sample: r.sampleId };
    });
    const sel = h('select.box.dense', { style: { maxWidth: '360px' } }, options.map((x) => h('option', { value: String(x.id) }, `${x.name}${x.unit ? ` (${x.unit})` : ''} · ${counts.get(String(x.id))}`)));
    sel.value = testId;
    sel.onchange = () => { testId = sel.value; draw(); };
    const last = points[points.length - 1];
    const first = points[0];
    const change = points.length > 1 ? deltaPercent(last.value, first.value) : null;
    body.replaceChildren(
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '10px', alignItems: 'center', marginBottom: '10px' } },
        h('div.select-wrap', { style: { flex: '1 1 300px' } }, sel, icon('expand_more', 20)),
        dashTag(`${t('Normal', 'الطبيعي')}: ${labRange(range.low, range.high, test.refText) || '—'} ${test.unit || ''}`, 'success'),
        change != null ? dashTag(`${t('Since first', 'منذ الأول')}: ${change > 0 ? '+' : ''}${Math.round(change)}%`, Math.abs(change) >= 50 ? 'warning' : 'brand') : null),
      chart(points, range),
      h('div', { style: { marginTop: '10px', maxHeight: '220px', overflow: 'auto' } },
        h('table.simple-table', { style: { width: '100%', borderCollapse: 'collapse', fontSize: '13px' } },
          h('thead', h('tr', [t('Date', 'التاريخ'), t('Sample', 'العينة'), t('Result', 'النتيجة'), t('Flag', 'العلامة'), 'Δ'].map((x) => h('th', { style: { textAlign: 'start', padding: '6px', borderBottom: '1px solid var(--divider)', color: 'var(--text-muted)' } }, x)))),
          h('tbody', points.slice().reverse().map((p, i, arr) => {
            const prev = arr[i + 1];
            const d = prev ? deltaPercent(p.value, prev.value) : null;
            const tone = isCritical(p.flag) ? 'surgery' : p.flag === 'H' || p.flag === 'L' ? 'warning' : 'success';
            return h('tr',
              h('td', { dir: 'ltr', style: { padding: '6px' } }, p.day),
              h('td', { dir: 'ltr', style: { padding: '6px', color: 'var(--text-muted)' } }, p.sample || ''),
              h('td', { dir: 'ltr', style: { padding: '6px', fontWeight: 800 } }, `${p.value} ${test.unit || ''}`),
              h('td', { style: { padding: '6px' } }, p.flag ? dashTag(p.flag === 'N' ? '✓' : p.flag, tone) : ''),
              h('td', { dir: 'ltr', style: { padding: '6px', color: d != null && Math.abs(d) >= 50 ? 'var(--warning)' : 'var(--text-muted)', fontWeight: d != null && Math.abs(d) >= 50 ? 800 : 400 } }, d == null ? '' : `${d > 0 ? '+' : ''}${Math.round(d)}%`));
          })))));
  };
  const opened = dialog({
    wide: true,
    title: `${t('Results over time', 'النتائج عبر الزمن')} — ${name || pid || ''}`,
    content: () => body,
    actions: (close) => [button(t('Close', 'إغلاق'), { kind: 'text', onClick: () => close() })],
  });
  reports = await patientReports({ pid, name });
  draw();
  return opened;
}
