// The lab's A4 report (pdf_service.dart buildLabA4Report): the header (or
// the space of the preprinted letterhead), the patient card, a table per
// panel with flags and the range bar, remarks, the signatures and the foot.
// Always in English, as the app prints it.
import { h } from '../ui.js';
import { hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, PAPER } from './engine.js';
import { orderRangeFor } from '../lab_model.js';

const FLAG = { H: H.WARN, L: '#1D4ED8', A: H.MONEY, LL: '#B91C1C', HH: '#B91C1C' };

export function labA4Content({ patientName, pid, age, profile, doctor, sampleId, date, orders, settings, remarks = '' }) {
  const st = settings;
  const k = Math.min(1.3, Math.max(0.8, st.fontScale));
  const pad = { compact: 1.5, relaxed: 5.0 }[st.rowDensity] || 3.0;
  const s = H.scaled(H.hs(PAPER.a4), k);
  const accent = H.CLINICAL;
  const fmt = (v) => (Number.isInteger(v) ? String(v) : String(v));
  const rangeText = (r, text) => (r.low != null && r.high != null ? `${fmt(r.low)} – ${fmt(r.high)}` : r.high != null ? `< ${fmt(r.high)}` : r.low != null ? `> ${fmt(r.low)}` : (text === 'Blood Type' ? '' : (text || '')));
  const shown = orders.filter((o) => o.status === 'resulted' || (st.includeEmpty && o.status === 'ordered'));
  const groups = new Map();
  for (const o of shown) {
    const g = o.group && o.group.trim() ? o.group.trim() : 'General';
    if (!groups.has(g)) groups.set(g, []);
    groups.get(g).push(o);
  }
  const two = (n) => String(n).padStart(2, '0');
  const dateText = `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}  ${two(date.getHours())}:${two(date.getMinutes())}`;
  const labName = st.labName || hospitalName();
  const header = st.letterhead
    ? h('div', { style: { height: `${st.letterheadMm}mm` } })
    : H.header({ hospital: labName, logo: logoUrl(), badge: 'Laboratory report', sub: [st.subtitle, st.address, st.phone].filter(Boolean).join('  ·  '), line: st.labNameAr || null, refs: [sampleId, dateText], accent, s });

  const bar = (r, value) => {
    const v = Number(String(value || '').replace(',', '.'));
    if (r.low == null || r.high == null || value == null || String(value).trim() === '' || Number.isNaN(v) || r.high <= r.low) return h('span');
    const span = r.high - r.low;
    const pos = Math.min(1, Math.max(0, (v - (r.low - span)) / (3 * span)));
    const w = 60;
    return h('div', { style: { position: 'relative', width: `${w}pt`, height: '8pt' } },
      h('div', { style: { position: 'absolute', top: '3pt', left: 0, display: 'flex' } },
        h('span', { style: { width: `${w / 3}pt`, height: '2.4pt', background: H.LINE_SOFT } }),
        h('span', { style: { width: `${w / 3}pt`, height: '2.4pt', background: '#99D6CF' } }),
        h('span', { style: { width: `${w / 3}pt`, height: '2.4pt', background: H.LINE_SOFT } })),
      h('span', { style: { position: 'absolute', top: '0.5pt', left: `${pos * (w - 7)}pt`, width: '7pt', height: '7pt', borderRadius: '50%', background: H.INK } }));
  };

  const heads = ['Test', 'Result', ...(st.showFlags ? ['Flag'] : []), 'Unit', `Reference (${profile})`, ...(st.showGraph ? ['Range'] : [])];
  const widths = ['3.2fr', '1.4fr', ...(st.showFlags ? ['30pt'] : []), '1.2fr', '1.6fr', ...(st.showGraph ? ['70pt'] : [])];
  const cellStyle = (size, weight, color) => ({ fontSize: `${size}pt`, fontWeight: weight, color, padding: `${pad}pt 4pt`, lineHeight: 1.35, verticalAlign: 'top', overflowWrap: 'anywhere' });
  const panel = (name, list) => {
    const frTotal = widths.filter((w) => /fr$/.test(w)).reduce((n, w) => n + parseFloat(w), 0);
    return [
      H.title(name, s, accent),
      h('table', { style: { width: '100%', borderCollapse: 'collapse', tableLayout: 'fixed', border: `0.6pt solid ${H.LINE}`, borderTop: 'none' } },
        h('colgroup', widths.map((w) => h('col', { style: { width: /fr$/.test(w) ? `${(parseFloat(w) / frTotal) * 100}%` : w } }))),
        h('thead', h('tr', { style: { background: accent } }, heads.map((x) => h('td', { style: cellStyle(s.small, 700, '#fff') }, x)))),
        h('tbody', list.map((o) => {
          const r = o.status === 'resulted' && o.profile === profile ? { low: o.refLow, high: o.refHigh } : orderRangeFor(profile, o);
          const flag = o.status === 'resulted' ? (o.flag || '') : '';
          const bad = flag && flag !== 'N';
          return h('tr', { style: { borderTop: `0.4pt solid ${H.LINE}`, breakInside: 'avoid' } },
            h('td', { style: cellStyle(s.base, 400, H.INK) }, o.testName),
            h('td', { style: cellStyle(s.base, 700, bad ? FLAG[flag] : H.INK) }, o.value || ''),
            st.showFlags ? h('td', { style: { ...cellStyle(s.base, 700, FLAG[flag] || H.INK), textAlign: 'center' } }, bad ? flag : '') : null,
            h('td', { style: cellStyle(s.small, 400, H.SUB) }, o.unit || ''),
            h('td', { style: cellStyle(s.small, 400, H.SUB) }, rangeText(r, o.refText)),
            st.showGraph ? h('td', { style: { padding: `${pad + 1}pt 4pt`, verticalAlign: 'top' } }, bar(r, o.value)) : null);
        }))),
    ];
  };

  return {
    margin: [st.marginTop, st.marginSide, st.marginBottom, st.marginSide],
    watermark: st.letterhead ? null : H.watermark(labName, accent, s),
    content: [
      header,
      H.card([['Patient', patientName], ['File no.', pid], ['Sample ID', sampleId], ['Age', age], ['Profile', profile], ['Referred by', doctor], ['Report date', dateText]], s, { cols: 3 }),
      ...[...groups.entries()].flatMap(([name, list]) => panel(name, list)),
      shown.length ? null : h('div', { style: { padding: '12pt', fontSize: `${s.small}pt`, color: H.SUB } }, 'No results yet.'),
      remarks.trim() ? H.note('Remarks', remarks.trim(), s, { accent, rtl: false }) : null,
      H.signs([[st.tech || 'Laboratory technologist', st.techTitle], [st.director || 'Clinical pathologist', st.directorTitle]], s),
      H.footLines([st.footerNote, H.footer.line, sampleId], s),
    ],
  };
}

export function printLabA4(args) {
  const c = labA4Content(args);
  printFlow(c.content, { size: PAPER.a4, margin: c.margin.join('mm ') + 'mm', title: `lab-${args.sampleId || 'report'}`, watermark: c.watermark, rtl: false });
}
