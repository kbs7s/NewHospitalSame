// The Accounts papers (pdf_service.dart buildAccSheetDocument,
// buildAccListDocument): always in Arabic, as the old program printed them.
import { h } from '../ui.js';
import { arabicStrings, fmtDateTime } from '../i18n.js';
import { state, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, PAPER } from './engine.js';
import { OPS_PRINT_ORDER, accMoney, arabicAmountWords } from '../accounts.js';

const hospitalAr = () => state.branding.nameAr || state.branding.nameEn || '';

export function printAccSheet(sh, st) {
  const ar = arabicStrings();
  const hs = H.hs(PAPER.a4);
  const accent = H.CLINICAL;
  const title = ({ ops: 'قائمة المستشفى — فاتورة حساب نهائي', cath: 'القسطرة', endo: 'الناظور' })[sh.kind] || 'القائمة — مواد الكسور / الضمان الصحي';
  const rows = sh.kind === 'ops'
    ? OPS_PRINT_ORDER.filter((k) => k !== 'II' || sh.amount('II') !== 0).map((k) => [st.opsLabel(k), sh.amount(k)])
    : sh.kind === 'cath' || sh.kind === 'endo' ? sh.csAmounts.map((v, i) => [st.csLabels(sh.kind)[i], v]) : [];
  const total = sh.total;
  const facts = sh.kind === 'ops'
    ? [['اسم المريض', sh.patient], ['مهنة المريض', sh.text('job')], ['نوع العملية', sh.text('opName')], ['رقم الطبلة', sh.text('tableNo')], ['الطبيب الجراح', sh.text('surgeon')], ['الطبيب المخدر', sh.text('anesth')], ['تاريخ الدخول', sh.text('din')], ['تاريخ الخروج', sh.text('dout')], ['عدد الأيام', String(sh.data.days ?? '')]]
    : sh.kind === 'supp' ? [['اسم المريض', sh.patient], ['الموبايل', sh.text('mob')], ['الطبيب المرسل', sh.text('doc')]]
      : [['اسم المريض', sh.patient], ['التشخيص', sh.text('diag')], ['تاريخ الدخول', sh.text('entryDate')], ['الطبيب المعالج', sh.text('doc')], ['الطبيب المخدر', sh.text('anesth')]];
  const big = { ...hs, base: hs.base };
  printFlow([
    H.header({ hospital: hospitalAr(), logo: logoUrl(), badge: title, sub: ar.printSubAccounts, refs: [`#${sh.number}`, sh.date], accent, s: hs }),
    H.card(facts, hs),
    sh.kind === 'supp'
      ? H.table({ headers: ['#', 'المادة', 'المبلغ'], widths: ['30pt', '6fr', '2.2fr'], centered: [0], numeric: [2], rows: sh.items.map((it, i) => [String(i + 1), it.name, accMoney(it.price)]), foot: ['', 'المبلغ الكلي', accMoney(total)], accent, s: big, size: hs.base + 1 })
      : H.table({ headers: ['#', 'التفاصيل', 'المبالغ (عراقي)'], widths: ['30pt', '4fr', '2fr'], centered: [0], numeric: [2], rows: rows.map(([l, v], i) => [String(i + 1), l, accMoney(v)]), foot: ['', sh.kind === 'ops' ? 'المبلغ الكلي' : 'المجموع', accMoney(total)], accent, s: big, size: hs.base + 1 }),
    H.note('المبلغ كتابةً', arabicAmountWords(total), hs, { accent, rtl: true }),
    sh.kind !== 'ops' && sh.text('note') ? H.note('الملاحظات', sh.text('note'), hs, { accent, rtl: true }) : null,
    sh.kind !== 'supp' ? H.signs([[ar.sigAccountant, null], [ar.sigPatientOrFamily, sh.patient]], hs) : null,
  ], { size: PAPER.a4, margin: 11, title: `${sh.kind}-${sh.number}`, rtl: true, watermark: H.watermark(hospitalAr(), accent, hs) });
}

export function printAccList({ title, filters, headers, numeric, rows, totals, extra = [] }) {
  const ar = arabicStrings();
  const hs = H.hs(PAPER.a4l);
  const small = headers.length > 10;
  const table = (head, nums, body, foot) => H.table({ headers: head, rows: body, foot, numeric: nums.map((n, i) => (n ? i : -1)).filter((i) => i >= 0), accent: H.CLINICAL, s: hs, size: small ? hs.small : null });
  printFlow([
    H.header({ hospital: hospitalAr(), logo: logoUrl(), badge: title, sub: ar.printSubAccounts, refs: [fmtDateTime(new Date())], accent: H.CLINICAL, s: hs }),
    filters ? H.card([['البحث', filters]], hs, { cols: 1 }) : null,
    table(headers, numeric, rows, totals),
    extra.map(([t, r]) => [H.title(t, hs, H.CLINICAL), table(['الاسم', 'عدد العمليات', 'المبلغ المستحق'], [false, true, true], r.slice(0, -1), r[r.length - 1])]),
  ], { size: PAPER.a4l, margin: 8, title: 'accounts', rtl: true });
}

