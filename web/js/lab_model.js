// The lab's rules (app/lib/models/lab.dart): departments, ranges by
// profile, flags, the worked-out tests, the report settings' defaults.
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

/** labCalculated: MCV, MCH, MCHC, globulin and LDL from the typed values. */
export function labCalculated(values) {
  const v = (code) => { const x = Number(String(values[code] ?? '').trim().replace(',', '.')); return String(values[code] ?? '').trim() === '' || Number.isNaN(x) ? null : x; };
  const one = (x) => x.toFixed(1);
  const out = {};
  const rbc = v('rbc'), hgb = v('hgb'), hct = v('hct');
  if (hct != null && rbc != null && rbc > 0) out.mcv = one(hct / rbc * 10);
  if (hgb != null && rbc != null && rbc > 0) out.mch = one(hgb / rbc * 10);
  if (hgb != null && hct != null && hct > 0) out.mchc = one(hgb / hct * 100);
  const tp = v('tprot'), alb = v('alb');
  if (tp != null && alb != null) out.glob = one(tp - alb);
  const chol = v('chol'), tg = v('trig'), hdl = v('hdl');
  if (chol != null && tg != null && hdl != null) { const ldl = chol - hdl - tg / 5; out.ldl = String(Math.round(ldl < 0 ? 0 : ldl)); }
  return out;
}

/** LabReportSettings with the app's defaults. */
export function labSettings(raw = {}) {
  const sv = (k) => raw[k] || '';
  return {
    raw,
    labName: sv('labName'), labNameAr: sv('labNameAr'), subtitle: sv('subtitle'), address: sv('address'), phone: sv('phone'),
    director: sv('director'), directorTitle: sv('directorTitle'), tech: sv('tech'), techTitle: sv('techTitle'),
    footerNote: 'footerNote' in raw ? sv('footerNote') : 'L = Below range · H = Above range',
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
      status: has ? 'resulted' : 'ordered', value: val, flag: has ? labFlagOf(val, rangeFor(r.gender, t), t.refText) : null,
      code: t.code, group: t.group, profile: r.gender,
      ranges: { Male: [t.refLow, t.refHigh], ...(t.refLowF != null || t.refHighF != null ? { Female: [t.refLowF, t.refHighF] } : {}), ...(t.refLowC != null || t.refHighC != null ? { Child: [t.refLowC, t.refHighC] } : {}) },
    };
  });
}
