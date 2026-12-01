// Shared pieces of the lab (the BioMed LIS program): labels, badges,
// tables, the sample's results as rows, flags and critical values.
import { isArabic, fmtDateTime } from '../../i18n.js';
import { h, icon } from '../../ui.js';
import { department, rangeFor, labRange, labFlagFull, labCriticalOf, isCritical, labStandardOf, byDept } from '../../lab_model.js';

export const tr = (en, ar) => (isArabic() ? ar : en);

export const STATUSES = ['Ordered', 'Collected', 'Received', 'Accepted', 'Rejected', 'Processing', 'Completed', 'Stored'];
export const statusLabel = (st) => ({
  Ordered: tr('Ordered', 'مطلوب'), Collected: tr('Collected', 'سُحبت'), Received: tr('Received', 'استُلمت'), Accepted: tr('Accepted', 'مقبولة'),
  Rejected: tr('Rejected', 'مرفوضة'), Processing: tr('Processing', 'قيد التحليل'), Completed: tr('Completed', 'مكتملة'), Stored: tr('Stored', 'محفوظة'),
})[st] || st;
const STATUS_TONE = { Ordered: 'slate', Collected: 'amber', Received: 'sky', Accepted: 'blue', Rejected: 'red', Processing: 'violet', Completed: 'green', Stored: 'slate' };
export const statusBadge = (st) => h(`span.lis-badge.${STATUS_TONE[st] || 'slate'}`, statusLabel(st));

export const stageLabel = (st) => ({
  draft: tr('Draft', 'مسودة'), review: tr('Pending technical review', 'بانتظار المراجعة الفنية'), verified: tr('Technically verified', 'مُتحقق فنياً'),
  released: tr('Released', 'معتمد ومُصدر'),
})[st] || st;
const STAGE_TONE = { draft: 'slate', review: 'violet', verified: 'sky', released: 'green' };
export const stageBadge = (st) => h(`span.lis-badge.${STAGE_TONE[st] || 'slate'}`, stageLabel(st));

export const priorityLabel = (p) => ({ Routine: tr('Routine', 'اعتيادي'), Urgent: tr('Urgent', 'عاجل'), STAT: 'STAT' })[p] || p;
export const priorityBadge = (p) => h(`span.lis-badge.${p === 'STAT' ? 'red' : p === 'Urgent' ? 'amber' : 'slate'}`, priorityLabel(p));

export const flagPill = (f) => h(`span.lab-pill.f-${!f ? 'none' : isCritical(f) ? 'crit' : f}`, f || '–');

export const deptLabel = (d) => ({ Hematology: tr('Hematology', 'أمراض الدم'), Hormones: tr('Hormones', 'الهرمونات'), Chemistry: tr('Chemistry', 'الكيمياء') })[d] || d;

/** "2026-11-07 09:28" from the server's UTC "2026-11-07 06:28:00". */
export const when = (v) => (v ? fmtDateTime(v) : '—');

export const SPECIMENS = ['Serum', 'EDTA Whole Blood', 'Lithium Heparin Plasma', 'Citrate Plasma', 'Urine', 'Stool', 'CSF', 'Swab', 'Sputum'];
export const specimenLabel = (x) => ({
  Serum: tr('Serum (plain / gel tube)', 'مصل (أنبوب جل)'), 'EDTA Whole Blood': tr('EDTA whole blood', 'دم كامل EDTA'), 'Lithium Heparin Plasma': tr('Lithium heparin plasma', 'بلازما هيبارين'),
  'Citrate Plasma': tr('Citrate plasma (coagulation)', 'بلازما سترات (تخثر)'), Urine: tr('Urine', 'إدرار'), Stool: tr('Stool', 'خروج'), CSF: 'CSF', Swab: tr('Swab', 'مسحة'), Sputum: tr('Sputum', 'قشع'),
})[x] || x;

export const REJECT_REASONS = [
  ['Hemolyzed sample', 'عينة متحللة'], ['Clotted sample', 'عينة متخثرة'], ['Insufficient quantity (QNS)', 'كمية غير كافية'],
  ['Wrong tube / container', 'أنبوب غير مطابق'], ['Patient identification mismatch', 'خطأ في تعريف المريض'],
  ['Leaking / contaminated container', 'عينة مسربة أو ملوثة'], ['Improper transport', 'نقل غير سليم'],
];

/** A white card with a title row. */
export function card(title, opts, ...children) {
  const { sub, actions, cls = '' } = opts || {};
  return h(`div.lis-card${cls ? `.${cls}` : ''}`,
    title || actions ? h('div.lis-card-head', h('div', title ? h('h3', title) : null, sub ? h('p', sub) : null), actions ? h('div.lis-card-actions', actions) : null) : null,
    children);
}

/** A table: columns, rows (arrays of cells, or {cells, cls, onclick}). */
export function table(columns, rows, { empty, cls = '' } = {}) {
  return h(`div.lis-table-wrap${cls ? `.${cls}` : ''}`, h('table.lis-table',
    h('thead', h('tr', columns.map((c) => h('th', c)))),
    h('tbody', !rows.length ? h('tr', h('td.lis-empty', { colSpan: columns.length }, empty || tr('Nothing here yet', 'لا يوجد شيء بعد')))
      : rows.map((r) => (Array.isArray(r) ? h('tr', r.map((c) => h('td', c))) : h(`tr${r.cls ? `.${r.cls}` : ''}`, { onclick: r.onclick || null, title: r.title || null }, r.cells.map((c) => h('td', c))))))));
}

export const field = (label, control, { req, wide } = {}) => h(`label.lis-field${wide ? '.wide' : ''}`, h('span', label, req ? ' *' : ''), control);
export const input = (value = '', attrs = {}) => h('input.box', { type: 'text', value: value ?? '', ...attrs });
export function select(options, value, attrs = {}) {
  const s = h('select.box', attrs, options.map(([v, l]) => h('option', { value: v }, l)));
  s.value = value ?? '';
  return s;
}

/** The tests of a sample, catalog order. */
export function sampleTests(smp, tests) {
  const ids = new Set([...(smp.tests || []).map(String), ...Object.keys(smp.results || {})]);
  return byDept(tests || []).filter((t) => ids.has(String(t.id)));
}

export const resultFlag = (t, value, gender) => (String(value ?? '').trim() ? labFlagFull(t, value, rangeFor(gender || 'Male', t)) : null);
export const rangeText = (t, gender) => { const rg = rangeFor(gender || 'Male', t); return labRange(rg.low, rg.high, t.refText === 'Blood Type' ? null : t.refText) || '—'; };
export const critLimits = (t) => { const c = labCriticalOf(t); return c ? [c.low != null ? `≤${c.low}` : null, c.high != null ? `≥${c.high}` : null].filter(Boolean).join(' / ') : ''; };
export const nameAr = (t) => labStandardOf(t)?.nameAr || '';

/** The critical values among results, for the server's log. */
export function criticalsOf(smp, tests, values) {
  const out = [];
  for (const t of sampleTests({ ...smp, results: values }, tests)) {
    const v = values[t.id];
    const f = resultFlag(t, v, smp.gender);
    if (isCritical(f)) out.push({ testId: t.id, testName: t.name, value: `${v} ${t.unit || ''}`.trim(), flag: f, limits: `${critLimits(t)} ${t.unit || ''}`.trim() });
  }
  return out;
}

/** The sample as the A4 report's rows (labA4Content). */
export function a4Rows(smp, tests) {
  return sampleTests(smp, tests).map((t) => {
    const val = smp.results?.[t.id];
    const has = val != null && String(val).trim() !== '';
    return {
      id: t.id, pid: smp.pid || '', patientName: smp.patientName, testName: t.name, unit: t.unit, refLow: t.refLow, refHigh: t.refHigh, refText: t.refText,
      status: has ? 'resulted' : 'ordered', value: val, flag: has ? resultFlag(t, val, smp.gender) : null, code: t.code, group: t.group, profile: smp.gender,
      ranges: { Male: [t.refLow, t.refHigh], ...(t.refLowF != null || t.refHighF != null ? { Female: [t.refLowF, t.refHighF] } : {}), ...(t.refLowC != null || t.refHighC != null ? { Child: [t.refLowC, t.refHighC] } : {}) },
    };
  });
}

export const ageText = (smp) => (smp.age ? `${smp.age} ${({ Years: tr('Y', 'سنة'), Months: tr('M', 'شهر'), Days: tr('D', 'يوم') })[smp.ageUnit] || ''}` : '');

/** The age as the program shows it: 38Y 5M 22D. */
export function detailedAge(dob) {
  const d = dob ? new Date(`${dob}T00:00`) : null;
  if (!d || Number.isNaN(d.getTime())) return '';
  const now = new Date();
  let y = now.getFullYear() - d.getFullYear();
  let m = now.getMonth() - d.getMonth();
  let dd = now.getDate() - d.getDate();
  if (dd < 0) { m--; dd += new Date(now.getFullYear(), now.getMonth(), 0).getDate(); }
  if (m < 0) { y--; m += 12; }
  if (y < 0) return '';
  return isArabic() ? `${y} سنة ${m} شهر ${dd} يوم` : `${y}Y ${m}M ${dd}D`;
}

export const department_ = department;
export const emptyIcon = (ic, text) => h('div.lis-empty-box', icon(ic, 30), h('div', text));
