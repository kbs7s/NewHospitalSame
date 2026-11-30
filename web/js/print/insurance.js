// The insurance list on A4 on its side (buildInsListDocument), with the
// report's totals and tables before the cases when there is one.
import { h } from '../ui.js';
import { arabicStrings, fmtDateTime } from '../i18n.js';
import { state, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, PAPER } from './engine.js';
import { insMoney, insDate, CANCELLED } from '../insurance.js';

export function printInsList(title, cases, { report, excludeCancelled = true } = {}) {
  const ar = arabicStrings();
  const hs = H.hs(PAPER.a4l);
  const accent = H.CLINICAL;
  const live = excludeCancelled ? cases.filter((c) => c.status !== CANCELLED) : cases;
  const sum = (f) => live.reduce((a, c) => a + (f(c) || 0), 0);
  const heads = ['القيد', 'التاريخ', 'المريض', 'المؤمن له', 'الرقم الصحي', 'الهاتف', 'الطبيب', 'العملية', 'الكلي', 'المديرية', 'المريض يدفع', 'المختبر', 'الحالة'];
  const figures = report ? h('div', { style: { display: 'flex', marginBottom: `${hs.base}pt`, background: H.SURFACE, border: `0.7pt solid ${H.LINE}`, borderRadius: '5pt' } },
    [['عدد القيود', String(report.totals.count || 0)], ['الإجمالي', insMoney(report.totals.total || 0)], ['حصة المديرية', insMoney(report.totals.dirShare || 0)], ['المريض يدفع', insMoney(report.totals.patientShare || 0)], ['المختبر', insMoney(report.totals.labFee || 0)], ['الملغاة', String(report.totals.cancelled || 0)]]
      .map(([l, v], i) => h('div', { style: { flex: 1, padding: `${hs.base * 0.5}pt ${hs.base}pt`, borderRight: i ? `0.6pt solid ${H.LINE}` : null } },
        h('div', { style: { fontSize: `${hs.small}pt`, color: H.SUB } }, l), h('div', { style: { fontSize: `${hs.title * 0.85}pt`, fontWeight: 700 } }, v)))) : null;
  const groups = report ? [['byDoctor', 'الطبيب'], ['byOperation', 'العملية'], ['byStatus', 'الحالة']].filter(([k]) => (report.groups[k] || []).length).map(([k, name]) => [
    H.title(`حسب ${name}`, hs, accent),
    H.table({ headers: [name, 'العدد', 'الإجمالي', 'المديرية', 'المريض يدفع', 'المختبر'], widths: ['3fr', '1fr', '1fr', '1fr', '1fr', '1fr'], numeric: [1, 2, 3, 4, 5], accent, s: hs,
      rows: report.groups[k].map((g) => [g.key || '—', String(g.count), insMoney(g.total), insMoney(g.dirShare), insMoney(g.patientShare), insMoney(g.labFee)]) }),
  ]) : null;
  printFlow([
    H.header({ hospital: state.branding.nameAr || state.branding.nameEn || '', logo: logoUrl(), badge: title, sub: ar.printSubInsurance, refs: [fmtDateTime(new Date())], accent, s: hs }),
    figures, groups, report ? H.title('القيود', hs, accent) : null,
    H.table({
      headers: heads, widths: ['auto', 'auto', '2.2fr', 'auto', 'auto', 'auto', '1.4fr', '1.6fr', 'auto', 'auto', 'auto', 'auto', '1.1fr'], numeric: [8, 9, 10, 11], accent, s: hs, size: hs.small + 0.4,
      rows: cases.map((c) => [String(c.number), insDate(c.date), c.name, c.insured, c.healthNo, c.phone, c.doctor, c.operation, insMoney(c.total), insMoney(c.dirShare), insMoney(c.patientShare), insMoney(c.labFee), c.status]),
      foot: ['المجموع', String(live.length), '', '', '', '', '', '', insMoney(sum((c) => c.total)), insMoney(sum((c) => c.dirShare)), insMoney(sum((c) => c.patientShare)), insMoney(sum((c) => c.labFee)), ''],
    }),
  ], { size: PAPER.a4l, margin: 8, title: 'daman-list', rtl: true });
}
