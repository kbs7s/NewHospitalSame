// The lab's A4 report (pdf_service.dart buildLabA4Report): the header (or
// the space of the preprinted letterhead), the patient card, a table per
// panel with flags and the range bar, remarks, the signatures and the foot.
// In English (as the app printed it) or, with lang 'ar', in Arabic: Arabic
// labels and test names (the LIS file's), laid out right to left.
import { h } from '../ui.js';
import { hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, PAPER } from './engine.js';
import { orderRangeFor, labStandardOf } from '../lab_model.js';

const FLAG = { H: H.WARN, L: '#1D4ED8', A: H.MONEY, LL: '#B91C1C', HH: '#B91C1C' };

const L10N = {
  en: { badge: 'Laboratory report', test: 'Test', result: 'Result', flag: 'Flag', unit: 'Unit', ref: (p) => `Reference (${p})`, range: 'Range', general: 'General',
    patient: 'Patient', file: 'File no.', sample: 'Sample ID', age: 'Age', profile: 'Profile', doctor: 'Referred by', date: 'Report date', none: 'No results yet.',
    remarks: 'Remarks', tech: 'Laboratory technologist', director: 'Clinical pathologist', profiles: { Male: 'Male', Female: 'Female', Child: 'Child' } },
  ar: { badge: 'تقرير مختبر', test: 'الفحص', result: 'النتيجة', flag: 'رمز', unit: 'الوحدة', ref: (p) => `المدى الطبيعي (${p})`, range: 'المدى', general: 'عام',
    patient: 'المريض', file: 'رقم الملف', sample: 'رقم العينة', age: 'العمر', profile: 'الفئة', doctor: 'الطبيب المحيل', date: 'تاريخ التقرير', none: 'لا توجد نتائج بعد.',
    remarks: 'ملاحظات', tech: 'فني المختبر', director: 'الطبيب الاختصاصي', profiles: { Male: 'رجال', Female: 'نساء', Child: 'أطفال' } },
};
const AGE_AR = (a) => String(a || '').replace(/\bY\b|Years?/, 'سنة').replace(/\bM\b|Months?/, 'شهر').replace(/\bD\b|Days?/, 'يوم');

export function labA4Content({ patientName, pid, age, profile, doctor, sampleId, date, orders, settings, remarks = '', lang = 'en' }) {
  const ar = lang === 'ar';
  const T = ar ? L10N.ar : L10N.en;
  const ltr = (v) => h('span', { dir: 'ltr', style: { unicodeBidi: 'isolate' } }, v);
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
    const g = o.group && o.group.trim() ? o.group.trim() : T.general;
    if (!groups.has(g)) groups.set(g, []);
    groups.get(g).push(o);
  }
  const two = (n) => String(n).padStart(2, '0');
  const dateText = `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}  ${two(date.getHours())}:${two(date.getMinutes())}`;
  const labName = st.labName || hospitalName();
  const header = st.letterhead
    ? h('div', { style: { height: `${st.letterheadMm}mm` } })
    : H.header({ hospital: labName, logo: logoUrl(), badge: T.badge, sub: [st.subtitle, st.address, st.phone].filter(Boolean).join('  ·  '), line: st.labNameAr || null, refs: [sampleId, dateText], accent, s });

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

  const heads = [T.test, T.result, ...(st.showFlags ? [T.flag] : []), T.unit, T.ref(T.profiles[profile] || profile), ...(st.showGraph ? [T.range] : [])];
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
            h('td', { style: cellStyle(s.base, 400, H.INK) }, ar && labStandardOf(o)?.nameAr ? [labStandardOf(o).nameAr, h('div', { dir: 'ltr', style: { fontSize: `${s.small - 1}pt`, color: H.SUB, textAlign: 'right' } }, o.testName)] : o.testName),
            h('td', { style: cellStyle(s.base, 700, bad ? FLAG[flag] : H.INK) }, ltr(o.value || '')),
            st.showFlags ? h('td', { style: { ...cellStyle(s.base, 700, FLAG[flag] || H.INK), textAlign: 'center' } }, bad ? flag : '') : null,
            h('td', { style: cellStyle(s.small, 400, H.SUB) }, ltr(o.unit || '')),
            h('td', { style: cellStyle(s.small, 400, H.SUB) }, ltr(rangeText(r, o.refText))),
            st.showGraph ? h('td', { style: { padding: `${pad + 1}pt 4pt`, verticalAlign: 'top' } }, bar(r, o.value)) : null);
        }))),
    ];
  };

  return {
    margin: [st.marginTop, st.marginSide, st.marginBottom, st.marginSide],
    watermark: st.letterhead ? null : H.watermark(labName, accent, s),
    content: [
      header,
      H.card([[T.patient, patientName], [T.file, pid], [T.sample, sampleId], [T.age, ar ? AGE_AR(age) : age], [T.profile, T.profiles[profile] || profile], [T.doctor, doctor], [T.date, dateText]], s, { cols: 3 }),
      ...[...groups.entries()].flatMap(([name, list]) => panel(name, list)),
      shown.length ? null : h('div', { style: { padding: '12pt', fontSize: `${s.small}pt`, color: H.SUB } }, T.none),
      remarks.trim() ? H.note(T.remarks, remarks.trim(), s, { accent, rtl: ar }) : null,
      H.signs([[st.tech || T.tech, st.techTitle], [st.director || T.director, st.directorTitle]], s),
      H.footLines([st.footerNote, H.footer.line, sampleId], s),
    ],
  };
}

export function printLabA4(args) {
  const c = labA4Content(args);
  printFlow(c.content, { size: PAPER.a4, margin: c.margin.join('mm ') + 'mm', title: `lab-${args.sampleId || 'report'}`, watermark: c.watermark, rtl: args.lang === 'ar' });
}
