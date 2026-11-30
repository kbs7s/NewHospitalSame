// The prints' house style (app/lib/services/pdf_service.dart: _hs, _hHeader,
// _hCard, _hTable, _hTotals, _hNote, _hSigns, _hSlipSigns, _hTitle and the
// watermark), as HTML in points so the printed page matches the app's PDFs.
import { h } from '../ui.js';

export const INK = '#0F172A';
export const INK2 = '#334155';
export const SUB = '#475569';
export const MUTED = '#64748B';
export const SURFACE = '#F8FAFC';
export const LINE = '#CBD5E1';
export const LINE_SOFT = '#E2E8F0';
export const WARN = '#B91C1C';
/** The department colours: clinical teal, money amber, the blood bank red. */
export const CLINICAL = '#0F766E';
export const MONEY = '#B45309';
export const BLOOD = '#BE123C';

/** The hospital's address line at the foot of every paper (Admin → Hospital profile). */
export const footer = { line: '' };

const pt = (v) => `${+(+v).toFixed(2)}pt`;
const font = (size, weight, color = INK) => ({ fontSize: pt(size), fontWeight: weight || 400, color, lineHeight: 1.35 });

/** _hs: text sizes for a paper [w, h] in mm. */
export function hs([w, hgt], pad = 1) {
  const short = Math.min(w, hgt);
  if (hgt <= 110) return { base: 7.0, small: 6.2, title: 10, badge: 7.2, rule: 1.3, pad };
  if (short < 160) return { base: 8.6, small: 7.4, title: 13, badge: 8.8, rule: 2, pad };
  return { base: 9.6, small: 8, title: 16, badge: 9.8, rule: 2.4, pad };
}
export const scaled = (s, k) => ({ ...s, base: s.base * k, small: s.small * k, title: s.title * k, badge: s.badge * k });

/** Text that runs in its own direction (an Arabic name in an English paper). */
export const txt = (text, style) => h('span', { dir: 'auto', style: { ...style, unicodeBidi: 'plaintext' } }, text);

export function refLine(parts, style) {
  const shown = parts.filter((p) => p != null && String(p).trim()).map((p) => String(p).trim());
  return h('div', { style: { display: 'flex', alignItems: 'center', ...style } },
    shown.map((p, i) => [i > 0 ? h('span', { style: { width: '0.7pt', height: '0.95em', background: style.color || INK2, margin: '0 5pt' } }) : null, h('span', { dir: 'auto' }, p)]));
}

export function header({ hospital, logo, badge, sub, line, refs = [], accent, s }) {
  return h('div', {
    style: {
      display: 'flex', alignItems: 'center', gap: pt(s.base),
      paddingBottom: pt(s.base < 8 ? s.base * 0.45 : s.base * 0.7), marginBottom: pt(s.base < 8 ? s.base * 0.7 : s.base),
      borderBottom: `${pt(s.rule)} solid ${accent}`,
    },
  },
  logo ? h('img', { src: logo, alt: '', style: { width: pt(s.title * 2.6), height: pt(s.title * 2.6), objectFit: 'contain' } }) : null,
  h('div', { style: { flex: 1, minWidth: 0, display: 'flex', flexDirection: 'column' } },
    txt(hospital, font(s.title, 700, accent)),
    sub && sub.trim() ? txt(sub.trim(), font(s.small, 400, SUB)) : null,
    line && line.trim() ? h('div', { style: { paddingTop: '1.5pt' } }, txt(line.trim(), font(s.base, 700))) : null),
  h('div', { style: { display: 'flex', flexDirection: 'column', alignItems: 'flex-end' } },
    h('span', { style: { ...font(s.badge, 700, '#fff'), background: accent, borderRadius: pt(s.badge * 0.6), padding: `${pt(s.badge * 0.3)} ${pt(s.badge * 0.9)}`, whiteSpace: 'nowrap' } }, badge),
    refs.some((r) => r != null && String(r).trim()) ? h('div', { style: { paddingTop: '3pt' } }, refLine(refs, font(s.small, 700, INK2))) : null));
}

/** fields: [[label, value]]; warn: labels in red. */
export function card(fields, s, { cols = 2, warn = [], margin } = {}) {
  const shown = fields.filter(([, v]) => v != null && String(v).trim());
  if (!shown.length) return null;
  const rows = [];
  for (let i = 0; i < shown.length; i += cols) rows.push(shown.slice(i, i + cols));
  return h('div', {
    style: {
      marginBottom: margin ?? pt(s.base < 8 ? s.base * 0.6 : s.base),
      padding: `${pt(s.base < 8 ? s.base * 0.35 : s.base * 0.6)} ${pt(s.base)}`,
      background: SURFACE, border: `0.7pt solid ${LINE}`, borderRadius: '5pt', breakInside: 'avoid',
    },
  }, rows.map((r) => h('div', { style: { display: 'grid', gridTemplateColumns: `repeat(${cols}, minmax(0, 1fr))`, columnGap: pt(s.base), padding: `${s.base < 8 ? '0.4pt' : pt(s.base * 0.18)} 0` } },
    r.map(([label, value]) => h('div', { style: { display: 'flex', alignItems: 'flex-start', gap: '3pt', minWidth: 0 } },
      txt(`${label}:`, { ...font(s.small, 400, SUB), whiteSpace: 'nowrap' }),
      txt(String(value).trim(), { ...font(s.base, 700, warn.includes(label) ? WARN : INK), minWidth: 0, overflowWrap: 'anywhere' }))))));
}

/**
 * The table: the head row in the accent (repeated on every page),
 * hairline rows. widths: CSS grid tracks ('18pt', '3fr', …).
 */
export function table({ headers, rows, foot, widths, numeric = [], centered = [], bold = [], accent, s, size }) {
  const tpl = widths || headers.map(() => '1fr');
  const frTotal = tpl.filter((w) => /fr$/.test(w)).reduce((n, w) => n + parseFloat(w), 0) || 1;
  const align = (i) => (centered.includes(i) ? 'center' : numeric.includes(i) ? 'end' : 'start');
  const cell = (v, i, { head, strong } = {}) => h('td', {
    style: {
      ...font(head ? s.small + 0.4 : (size || s.base), head || strong || bold.includes(i) ? 700 : 400, head ? '#fff' : INK),
      padding: `${pt(s.base * 0.32 * (s.pad || 1))} ${pt(s.base * 0.45)}`, textAlign: align(i), verticalAlign: 'top',
      fontVariantNumeric: 'tabular-nums', overflowWrap: 'anywhere', whiteSpace: 'pre-line', borderTop: head ? 'none' : `0.5pt solid ${LINE}`,
    },
  }, v instanceof Node ? v : h('span', { dir: 'auto' }, v == null ? '' : String(v)));
  return h('table', { style: { width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed', border: `0.6pt solid ${LINE}`, borderTop: 'none' } },
    h('colgroup', tpl.map((w) => h('col', { style: { width: /fr$/.test(w) ? `${(parseFloat(w) / frTotal) * 100}%` : w } }))),
    h('thead', { style: { display: 'table-header-group' } }, h('tr', { style: { background: accent } }, headers.map((x, i) => cell(x, i, { head: true })))),
    h('tbody', rows.map((r) => h('tr', { style: { breakInside: 'avoid' } }, r.map((v, i) => cell(v, i)))),
      foot ? h('tr', { style: { background: SURFACE } }, foot.map((v, i) => cell(v, i, { strong: true }))) : null));
}

export function title(text, s, color = INK) {
  return h('div', { style: { padding: `${pt(s.base * 0.8)} 0 ${pt(s.base * 0.35)}` } }, txt(text, font(s.base + 1.2, 700, color)));
}

export function note(label, text, s, { accent, rtl }) {
  const edge = `2.6pt solid ${accent}`;
  return h('div', { style: { margin: `${pt(s.base * 0.6)} 0 ${pt(s.base * 0.4)}`, padding: `${pt(s.base * 0.5)} ${pt(s.base)}`, background: SURFACE, [rtl ? 'borderRight' : 'borderLeft']: edge } },
    label ? h('div', null, txt(label, font(s.small, 700, SUB))) : null,
    h('div', { dir: 'auto', style: { ...font(s.base), whiteSpace: 'pre-wrap' } }, text));
}

/** lines: [[label, value]]; strong: [label, value] last, larger, in the accent. */
export function totals(lines, s, { accent, strong, width } = {}) {
  const row = ([l, v], big) => h('div', { style: { display: 'flex', padding: `${s.base < 8 ? '0.2pt' : pt(s.base * 0.12)} 0` } },
    h('span', { style: { flex: 1 } }, txt(l, font(big ? s.base + 1.5 : s.base, big ? 700 : 400, big ? accent : SUB))),
    txt(v, { ...font(big ? s.base + 1.5 : s.base, 700, big ? accent : INK), fontVariantNumeric: 'tabular-nums' }));
  return h('div', { style: { display: 'flex', justifyContent: 'flex-end' } },
    h('div', { style: { width: width || pt(s.base * 26), marginTop: pt(s.base * 0.6), padding: `${pt(s.base < 8 ? s.base * 0.3 : s.base * 0.5)} ${pt(s.base)}`, background: SURFACE, border: `0.7pt solid ${LINE}`, borderRadius: '5pt', breakInside: 'avoid' } },
      lines.map((l) => row(l, false)),
      strong ? (lines.length ? h('div', { style: { marginTop: pt(s.base * 0.3), paddingTop: pt(s.base * 0.3), borderTop: `1.1pt solid ${INK}` } }, row(strong, true)) : row(strong, true)) : null));
}

/** signs: [[role, name]]; stamp: a dashed box at the end. */
export function signs(list, s, { stamp = false, stampLabel = '' } = {}) {
  return h('div', { style: { display: 'flex', alignItems: 'flex-end', gap: pt(s.base * 1.4), marginTop: pt(s.base), paddingTop: pt(s.base * 0.8), borderTop: `0.7pt dashed ${LINE}`, breakInside: 'avoid' } },
    list.map(([role, name]) => h('div', { style: { flex: 1, display: 'flex', flexDirection: 'column' } },
      txt(role, font(s.base, 700)),
      h('div', { style: { height: '2pt' } }),
      txt(name && String(name).trim() ? String(name).trim() : ' ', font(s.small, 400, INK2)),
      h('div', { style: { height: pt(s.base * 1.5) } }),
      h('div', { style: { borderBottom: '0.8pt dotted #94A3B8' } }))),
    stamp ? h('div', { style: { width: pt(s.base * 10), height: pt(s.base * 6.5), display: 'flex', alignItems: 'center', justifyContent: 'center', border: `0.7pt dashed ${LINE}`, borderRadius: '5pt', ...font(s.small, 400, MUTED), textAlign: 'center' } }, stampLabel) : null);
}

/** The slips' signatures in one compact line. */
export function slipSigns(list, s) {
  return h('div', { style: { display: 'flex', gap: pt(s.base * 2), marginTop: pt(s.base * 0.5), paddingTop: pt(s.base * 0.4), borderTop: `0.7pt dashed ${LINE}`, breakInside: 'avoid' } },
    list.map(([role, name]) => h('div', { style: { flex: 1, display: 'flex', alignItems: 'flex-end', gap: '3pt' } },
      txt(`${role}:`, font(s.small, 700)),
      name && String(name).trim() ? txt(String(name).trim(), font(s.small, 400, INK2)) : null,
      h('span', { style: { flex: 1, borderBottom: '0.8pt dotted #94A3B8' } }))));
}

/** The foot: the hospital's address line and a note, centred, over a hairline. */
export function footLines(lines, s) {
  const shown = lines.filter((l) => l && String(l).trim());
  if (!shown.length) return null;
  return h('div', { style: { marginTop: pt(s.base * 0.6), paddingTop: pt(s.base * 0.35), borderTop: `0.7pt solid ${LINE_SOFT}`, textAlign: 'center' } },
    shown.map((l) => h('div', null, txt(String(l).trim(), font(s.small - 0.4, 400, MUTED)))));
}

/** The quiet diagonal watermark, or a strong DRAFT / CANCELLED word. */
export function watermark(text, color, s, strong = false) {
  return h('div', { style: { position: 'absolute', inset: 0, display: 'flex', alignItems: 'center', justifyContent: 'center', pointerEvents: 'none', overflow: 'hidden', zIndex: strong ? 2 : 0 } },
    h('div', { dir: 'auto', style: { ...font(strong ? s.title * 5.5 : s.title * 2.3, 700, color), opacity: strong ? 0.13 : 0.05, transform: 'rotate(-22deg)', whiteSpace: 'nowrap' } }, text));
}

/** '#0f766e' from the settings. */
export const hex = (c) => (c && /^#?[0-9a-f]{6}$/i.test(String(c)) ? (String(c).startsWith('#') ? c : '#' + c) : '#0f766e');
