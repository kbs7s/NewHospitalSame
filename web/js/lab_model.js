// The lab's rules (app/lib/models/lab.dart): departments, ranges by
// profile, flags, the worked-out tests, the report settings' defaults.
import { LAB_STANDARD } from './lab_std.js';

export const LAB_DEPARTMENTS = ['Hematology', 'Hormones', 'Chemistry'];

export const department = (t) => (LAB_DEPARTMENTS.includes(t.dept) ? t.dept : 'Chemistry');

const fmt = (v) => (Number.isInteger(v) ? String(v) : String(v));

/** labRange: "low–high", "< high", "> low" or the text. */
export function labRange(low, high, text) {
  if (low != null && high != null) return `${fmt(low)}–${fmt(high)}`;
  if (high != null) return `< ${fmt(high)}`;
  if (low != null) return `> ${fmt(low)}`;
  return text || '';
}

export function rangeFor(profile, t) {
  if (profile === 'Female' && (t.refLowF != null || t.refHighF != null)) return { low: t.refLowF, high: t.refHighF };
  if (profile === 'Child' && (t.refLowC != null || t.refHighC != null)) return { low: t.refLowC, high: t.refHighC };
  return { low: t.refLow, high: t.refHigh };
}

/** An order's range for a profile (its 'ranges' map). */
export function orderRangeFor(profile, o) {
  const r = o.ranges || {};
  const m = r.Male ? { low: r.Male[0], high: r.Male[1] } : { low: o.refLow, high: o.refHigh };
  const f = r.Female ? { low: r.Female[0], high: r.Female[1] } : null;
  const c = r.Child ? { low: r.Child[0], high: r.Child[1] } : null;
  if (profile === 'Female' && f && (f.low != null || f.high != null)) return f;
  if (profile === 'Child' && c && (c.low != null || c.high != null)) return c;
  return m;
}

/** labFlagOf: '', N, L, H or A. */
export function labFlagOf(value, range, refText) {
  const v = String(value || '').trim();
  if (!v) return '';
  const n = Number(v.replace(',', '.'));
  const isNum = v !== '' && !Number.isNaN(n);
  if (isNum && (range.low != null || range.high != null)) {
    if (range.low != null && n < range.low) return 'L';
    if (range.high != null && n > range.high) return 'H';
    return 'N';
  }
  if (isNum && refText && refText.trim() && refText !== 'Blood Type') return '';
  if (refText && refText.trim() && refText !== 'Blood Type') return v.toLowerCase() === refText.trim().toLowerCase() ? 'N' : 'A';
  return 'N';
}

export function labProfileOf(sex, age) {
  const ar = '٠١٢٣٤٥٦٧٨٩';
  const a = String(age || '').trim().toLowerCase().split('').map((c) => (ar.includes(c) ? String(ar.indexOf(c)) : c)).join('');
  const m = a.match(/\d+(\.\d+)?/);
  const n = m ? Number(m[0]) : null;
  const notYears = /month|day|week|شهر|اشهر|أشهر|يوم|ايام|أيام|اسبوع|أسبوع/.test(a);
  if (n != null && n > 0 && (notYears || n < 12)) return 'Child';
  return String(sex || '').toUpperCase().startsWith('F') ? 'Female' : 'Male';
}

/**
 * labCalculated: the worked-out tests from the typed values (by test code).
 * ctx (optional): { sex: 'Male' | 'Female' | 'Child', ageYears, units: {code: unit} }.
 *   MCV, MCH, MCHC                      from RBC, HGB, HCT
 *   ANC = WBC × neutrophils % / 100     (code anc, from wbc + neut)
 *   Globulin = TP − Alb, A/G = Alb / Glob
 *   LDL (Friedewald) = Chol − HDL − TG/5, only while TG < 400 mg/dL (the
 *   formula is not valid above that); VLDL = TG / 5
 *   BUN = Urea / 2.14                   only with urea in mg/dL
 *   eGFR (CKD-EPI 2021)                 adults (18+) with creatinine in mg/dL
 * A worked-out test only fills in when the catalog has a test with that code.
 */
export function labCalculated(values, ctx = {}) {
  const v = (code) => { const x = Number(String(values[code] ?? '').trim().replace(',', '.')); return String(values[code] ?? '').trim() === '' || Number.isNaN(x) ? null : x; };
  const fix = (x, d) => x.toFixed(d);
  const one = (x) => fix(x, 1);
  const unitOf = (code) => String((ctx.units || {})[code] || '').toLowerCase();
  const mgdl = (code) => { const u = unitOf(code); return !u || u.includes('mg/dl'); };
  const out = {};
  const rbc = v('rbc'), hgb = v('hgb'), hct = v('hct');
  if (hct != null && rbc != null && rbc > 0) out.mcv = one(hct / rbc * 10);
  if (hgb != null && rbc != null && rbc > 0) out.mch = one(hgb / rbc * 10);
  if (hgb != null && hct != null && hct > 0) out.mchc = one(hgb / hct * 100);
  const wbc = v('wbc'), neut = v('neut');
  if (wbc != null && neut != null) out.anc = fix(wbc * neut / 100, 2);
  const tp = v('tprot'), alb = v('alb');
  if (tp != null && alb != null) {
    const glob = tp - alb;
    out.glob = one(glob);
    if (glob > 0) out.agr = fix(alb / glob, 2);
  }
  const chol = v('chol'), tg = v('trig'), hdl = v('hdl');
  if (tg != null && tg > 0) out.vldl = one(tg / 5);
  if (chol != null && tg != null && hdl != null && tg < 400) { const ldl = chol - hdl - tg / 5; out.ldl = String(Math.round(ldl < 0 ? 0 : ldl)); }
  const urea = v('urea');
  if (urea != null && urea > 0 && mgdl('urea')) out.bun = one(urea / 2.14);
  const creat = v('creat');
  const age = Number(ctx.ageYears);
  if (creat != null && creat > 0 && mgdl('creat') && age >= 18 && (ctx.sex === 'Male' || ctx.sex === 'Female')) {
    const female = ctx.sex === 'Female';
    const kappa = female ? 0.7 : 0.9;
    const alpha = female ? -0.241 : -0.302;
    let egfr = 142 * Math.min(creat / kappa, 1) ** alpha * Math.max(creat / kappa, 1) ** -1.2 * 0.9938 ** age;
    if (female) egfr *= 1.012;
    out.egfr = String(Math.round(egfr));
  }
  return out;
}

// ---- Critical (panic) values -------------------------------------------
const normCode = (c) => String(c || '').toLowerCase().replace(/[^a-z0-9]/g, '');
// Other spellings of the same test in hand-made catalogs.
const ALIASES = { tg: 'trig', tp: 'tprot', glu: 'fbs', glucose: 'fbs', rbs: 'fbs', gluc: 'fbs', cr: 'creat', creatinine: 'creat', bu: 'urea', sgpt: 'alt', sgot: 'ast', plts: 'plt', hb: 'hgb', pcv: 'hct', potassium: 'k', sodium: 'na', calcium: 'ca', tropi: 'trop', troponin: 'trop', crpq: 'crp' };
const STD_BY_CODE = new Map(LAB_STANDARD.map((t) => [normCode(t.code), t]));

/** The standard entry for a catalog test (by its code), or null. */
export function labStandardOf(t) {
  const c = normCode(t?.code);
  if (!c) return null;
  return STD_BY_CODE.get(c) || STD_BY_CODE.get(normCode(ALIASES[c])) || null;
}

/** The test's critical limits {low, high} (either may be null), or null. */
export function labCriticalOf(t) {
  const st = labStandardOf(t);
  if (!st || (st.critLow == null && st.critHigh == null)) return null;
  // Limits are in the standard unit: only use them when the units agree.
  // (mEq/L equals mmol/L for the single-charge ions Na+ and K+.)
  const mono = ['na', 'k'].includes(normCode(st.code));
  const u = (x) => { const v = String(x || '').toLowerCase().replace(/\s/g, ''); return mono && v === 'meq/l' ? 'mmol/l' : v; };
  if (t.unit && st.unit && u(t.unit) !== u(st.unit)) return null;
  return { low: st.critLow, high: st.critHigh };
}

/** labFlagOf plus the critical flags: LL (at or below the low limit), HH (at or above the high). */
export function labFlagFull(t, value, range) {
  const f = labFlagOf(value, range, t.refText);
  const crit = labCriticalOf(t);
  if (!crit) return f;
  const n = Number(String(value || '').trim().replace(',', '.'));
  if (String(value || '').trim() === '' || Number.isNaN(n)) return f;
  if (crit.low != null && n <= crit.low) return 'LL';
  if (crit.high != null && n >= crit.high) return 'HH';
  return f;
}

export const isCritical = (f) => f === 'LL' || f === 'HH';

/** LabReportSettings with the app's defaults. */
export function labSettings(raw = {}) {
  const sv = (k) => raw[k] || '';
  return {
    raw,
    labName: sv('labName'), labNameAr: sv('labNameAr'), subtitle: sv('subtitle'), address: sv('address'), phone: sv('phone'),
    director: sv('director'), directorTitle: sv('directorTitle'), tech: sv('tech'), techTitle: sv('techTitle'),
    footerNote: 'footerNote' in raw ? sv('footerNote') : 'L = Below range · H = Above range · LL / HH = Critical value',
    letterhead: raw.headerMode === 'letterhead', letterheadMm: raw.letterheadMm ?? 35,
    marginTop: raw.marginTop ?? 10, marginBottom: raw.marginBottom ?? 10, marginSide: raw.marginSide ?? 12,
    fontScale: raw.fontScale ?? 1, rowDensity: raw.rowDensity || 'normal',
    showGraph: raw.showGraph ?? true, showFlags: raw.showFlags ?? true, includeEmpty: raw.includeEmpty ?? false,
    remarks: raw.remarks || ['Normal smear', 'Microcytic hypochromic picture', 'Verified by the lab'],
  };
}

export const byDept = (tests) => LAB_DEPARTMENTS.flatMap((d) => tests.filter((t) => department(t) === d));

/** labReportRows: the report's tests as orders for the A4 print. */
export function labReportRows(r, catalog) {
  const groupOf = (t) => (t.group || '').trim();
  return byDept(catalog).filter((t) => (t.active && r.panels.includes(groupOf(t))) || r.results[t.id] != null).map((t) => {
    const val = r.results[t.id];
    const has = val != null && String(val).trim() !== '';
    return {
      id: t.id, pid: r.pid || '', patientName: r.patientName, testName: t.name, unit: t.unit, refLow: t.refLow, refHigh: t.refHigh, refText: t.refText,
      status: has ? 'resulted' : 'ordered', value: val, flag: has ? labFlagFull(t, val, rangeFor(r.gender, t)) : null,
      code: t.code, group: t.group, profile: r.gender,
      ranges: { Male: [t.refLow, t.refHigh], ...(t.refLowF != null || t.refHighF != null ? { Female: [t.refLowF, t.refHighF] } : {}), ...(t.refLowC != null || t.refHighC != null ? { Child: [t.refLowC, t.refHighC] } : {}) },
    };
  });
}
