// Accounts (models/accounts.dart): the sheet kinds, their item keys and
// default labels, the sums, the amount in Arabic words, and money as the
// old program printed it.
export const ACC_KINDS = ['ops', 'cath', 'endo', 'supp'];
export const OPS_KEYS = ['AA', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'II', 'J', 'K', 'L'];
export const OPS_PRINT_ORDER = ['AA', 'B', 'C', 'D', 'F', 'E', 'H', 'G', 'J', 'I', 'II', 'K', 'L'];
export const OPS_STAFF_ORDER = ['AA', 'B', 'C', 'D', 'F', 'G', 'E', 'H', 'I', 'J', 'K', 'II', 'L'];
export const OPS_DEFAULT_LABELS = {
  AA: 'الطبيب الجراح', B: 'مساعد الجراح', C: 'الطبيب المخدر', D: 'مساعد المخدر', E: 'مسؤول صالة العمليات', F: 'الطبيب المقيم',
  G: 'طبيب الأطفال', H: 'الردهة', I: 'كسور', II: 'شركة', J: 'الصيدلية', K: 'المستشفى', L: 'مستلزمات طبية',
};
export const CS_DEFAULT_LABELS = ['أجور الجراح', 'أجور المساعد', 'أجور المخدر', 'أجور الطبيب المقيم', 'أجور ممرض الردهة', 'أجور ممرض المستشفى', 'المواد', 'المستشفى', 'أخريات'];

export function accNum(v) {
  if (typeof v === 'number') return Number.isFinite(v) ? v : 0;
  const x = Number(String(v ?? '').replace(/,/g, '').trim());
  return String(v ?? '').trim() === '' || !Number.isFinite(x) ? 0 : x;
}

export function opsCalc(amounts = {}, perc) {
  const t1 = OPS_KEYS.reduce((a, k) => a + accNum(amounts[k]), 0);
  const c = accNum(amounts.C);
  const cc = (c * accNum(perc)) / 100;
  return { T1: t1, T2: t1 - c, CC: cc, T3: t1 - c + cc, T4: c - cc };
}

/** AccSettings with its defaults. */
export function accSettings(j = {}) {
  const st = {
    opsLabels: { ...OPS_DEFAULT_LABELS, ...(j.opsLabels || {}) },
    cathLabels: (j.cathLabels || CS_DEFAULT_LABELS).map(String),
    endoLabels: (j.endoLabels || CS_DEFAULT_LABELS).map(String),
    materials: (j.materials || []).map(String),
    perc: j.perc ?? 1,
  };
  st.csLabels = (kind) => (kind === 'cath' ? st.cathLabels : st.endoLabels);
  st.opsLabel = (k) => st.opsLabels[k] ?? OPS_DEFAULT_LABELS[k] ?? k;
  return st;
}

/** AccSheet: the data with its sums. */
export function accSheet(data) {
  const kind = data.kind;
  const sh = {
    kind, number: Number(data.number), data,
    text: (k) => (data[k] == null ? '' : String(data[k])),
    get patient() { return sh.text('patient'); },
    get date() { return sh.text('date'); },
    get pid() { return data.pid ?? null; },
    amount: (k) => (kind === 'ops' ? accNum((data.amounts || {})[k]) : accNum((Array.isArray(data.amounts) ? data.amounts : [])[parseInt(k, 10)])),
    get csAmounts() { return Array.from({ length: 9 }, (_, i) => sh.amount(String(i))); },
    get items() { return (data.items || []).map((it) => ({ name: String(it?.name ?? ''), price: accNum(it?.price) })); },
    get calc() { return opsCalc(data.amounts && !Array.isArray(data.amounts) ? data.amounts : {}, data.perc); },
    get total() {
      if (kind === 'ops') return sh.calc.T1;
      if (kind === 'supp') return sh.items.reduce((a, it) => a + it.price, 0);
      return sh.csAmounts.reduce((a, v) => a + v, 0);
    },
    value: (k) => (['T1', 'T2', 'T3', 'T4', 'CC'].includes(k) ? sh.calc[k] : k === 'total' ? sh.total : sh.amount(k)),
  };
  return sh;
}

/** Money as the old program printed it: 1,250,750 (decimals kept). */
export function accMoney(v) {
  const r = Math.round(v * 100) / 100;
  const whole = Math.trunc(Math.abs(r));
  const str = String(whole).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const fracN = Math.round((Math.abs(r) - whole) * 100);
  const frac = fracN === 0 ? '' : `.${String(fracN).padStart(2, '0')}`.replace(/0$/, '');
  return `${r < 0 ? '-' : ''}${str}${frac}`;
}

function swords(digits, u1, u2, u3) {
  const n = parseInt(digits, 10) || 0;
  if (n === 1) return u1;
  if (n === 2) return u2;
  if (n === 0) return '';
  const st = String(n).padStart(3, '0');
  const s1 = +st[2]; const s2 = +st[1]; const s3 = +st[0]; const v = parseInt(st.slice(1), 10);
  const a0 = ['', 'واحد', 'إثنان', 'ثلاثة', 'أربعة', 'خمسة', 'ستة', 'سبعة', 'ثمانية', 'تسعة'];
  const a1 = ['', 'عشر', 'عشرون', 'ثلاثون', 'أربعون', 'خمسون', 'ستون', 'سبعون', 'ثمانون', 'تسعون'];
  const a2 = ['', 'مائة', 'مائتان', 'ثلاثمائة', 'أربعمائة', 'خمسمائة', 'ستمائة', 'سبعمائة', 'ثمانمائة', 'تسعمائة'];
  let w2 = s2 === 0 || s1 === 0 ? '' : ' و ';
  const w1 = s3 === 0 || v === 0 ? '' : ' و ';
  if (s2 === 1) { a0[1] = 'أحد '; a0[2] = 'إثنا '; w2 = ' '; }
  if (v === 10) a1[1] = 'عشرة';
  let f;
  if (v === 0) { a2[2] = 'مائتا '; f = u1; } else if (v >= 3 && v <= 10) f = u3; else f = u1;
  return `${a2[s3]}${w1}${a0[s1]}${w2}${a1[s2]} ${f}`;
}

/** arabicAmountWords: "... دينار عراقي فقط". */
export function arabicAmountWords(amount, f1 = 'دينار', f2 = 'ديناران', f3 = 'دينار') {
  let d = Math.round(amount);
  if (d === 0) return '';
  const neg = d < 0;
  d = Math.abs(d);
  const n = String(d).padStart(12, '0');
  let p1 = swords(n.slice(9, 12), f1, f2, f3);
  const p2 = swords(n.slice(6, 9), 'ألف', 'ألفان', 'آلاف');
  const p3 = swords(n.slice(3, 6), 'مليون', 'مليونان', 'ملايين');
  const p4 = swords(n.slice(0, 3), 'مليار', 'ملياران', 'مليارات');
  const w3 = p4 === '' || `${p1}${p2}${p3}` === '' ? '' : ' و ';
  const w2 = p3 === '' || `${p1}${p2}` === '' ? '' : ' و ';
  const w1 = p2 === '' || p1 === '' ? '' : ' و ';
  if (p1 === '') p1 = ` ${f1}`;
  return `${neg ? 'سالب ' : ''}${p4}${w3}${p3}${w2}${p2}${w1}${p1} عراقي فقط`;
}
