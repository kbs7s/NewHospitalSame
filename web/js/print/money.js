// The money desk's prints (pdf_service.dart): the cash slip for deposits
// and refunds, the A5 clearance, the A4 shift report.
import { h } from '../ui.js';
import { s, isArabic, fmtDateTime } from '../i18n.js';
import { money, hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, printPages, page, PAPER } from './engine.js';
import { usdText } from './billing.js';

const hhmm = (v) => fmtDateTime(v).slice(-5);

/** buildCashSlipDocument: one slip, title + number, rows, the amount, who. */
export function printCashSlip({ title, number, at, rows, amountLabel, amountText, byLabel, by }) {
  const hs = H.hs(PAPER.slip);
  const accent = H.MONEY;
  const el = page({
    size: PAPER.slip, margin: 5,
    children: h('div', { style: { display: 'flex', flexDirection: 'column', height: '100%' } },
      H.header({ hospital: hospitalName(), logo: logoUrl(), badge: title, sub: s.printSubBilling, refs: [number, fmtDateTime(at)], accent, s: hs }),
      H.card(rows.filter(([, v]) => v != null && v !== ''), hs),
      H.totals([], hs, { accent, strong: [amountLabel, amountText], width: '100%' }),
      h('div', { style: { flex: 1 } }),
      H.slipSigns([[byLabel, by], [s.signature, null]], hs)),
  });
  printPages([el], { size: PAPER.slip, title: number });
}

export function printDepositReceipt(d, patientName) {
  const usd = d.currency === 'USD';
  printCashSlip({
    title: s.depositReceipt, number: d.number, at: d.receivedAt,
    rows: [[s.receivedFrom, patientName || d.pid], [s.patientId, d.pid], [s.paymentMethodLabel, s.paymentMethod(d.method)], usd ? [s.usdRateLine(String(d.rate)), money(d.amount)] : null, [s.notes, d.note]].filter(Boolean),
    amountLabel: s.amountReceived, amountText: usd ? usdText(d.amountCur) : money(d.amount), byLabel: s.receivedByLabel, by: d.receivedBy,
  });
}

export function printRefundReceipt(r, patientName) {
  const usd = r.currency === 'USD';
  printCashSlip({
    title: s.refundReceipt, number: r.number, at: r.refundedAt,
    rows: [[s.refundedTo, patientName || r.pid], [s.patientId, r.pid], [s.paymentMethodLabel, s.paymentMethod(r.method)], usd ? [s.usdRateLine(String(r.rate)), money(r.amount)] : null, [s.reason, r.reason]].filter(Boolean),
    amountLabel: s.amountRefunded, amountText: usd ? usdText(r.amountCur) : money(r.amount), byLabel: s.refundedByLabel, by: r.refundedBy,
  });
}

/** buildClearanceDocument (A5): the patient owes the hospital nothing. */
export function printClearanceSlip(c) {
  const hs = H.hs(PAPER.a5);
  const accent = H.MONEY;
  const color = c.cleared ? H.CLINICAL : H.WARN;
  const el = page({
    size: PAPER.a5, margin: 8,
    overlay: H.watermark(hospitalName(), accent, hs),
    children: h('div', { style: { display: 'flex', flexDirection: 'column', height: '100%', position: 'relative', zIndex: 1 } },
      H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.clearanceSlip, sub: s.printSubBilling, refs: [c.pid, fmtDateTime(c.checkedAt)], accent, s: hs }),
      H.card([[s.name, c.patientName], [s.patientId, c.pid], [s.doctor, c.doctorName]], hs),
      h('div', { style: { margin: `${hs.base * 0.6}pt 0`, padding: `${hs.base * 1.2}pt`, border: `1.2pt solid ${color}`, borderRadius: '6pt' } },
        H.txt(c.cleared ? s.clearanceStatement : s.notCleared, { fontSize: `${hs.base + 3}pt`, fontWeight: 700, color })),
      H.totals([
        [s.stillOwesAfterDeposit, money(c.net > 0 ? c.net : 0)],
        c.net < 0 ? [s.leftOnDeposit, money(-c.net)] : null,
        c.insuranceOwed > 0 ? [s.insuranceOwes, money(c.insuranceOwed)] : null,
      ].filter(Boolean), hs, { accent, width: '100%' }),
      c.insuranceOwed > 0 ? h('div', { style: { paddingTop: '3pt' } }, H.txt(s.insuranceDoesNotBlock, { fontSize: `${hs.small}pt`, color: H.SUB })) : null,
      h('div', { style: { flex: 1 } }),
      H.signs([[s.checkedByLabel, c.checkedBy], [s.signature, null]], hs),
      H.footLines([H.footer.line], hs)),
  });
  printPages([el], { size: PAPER.a5, title: `clearance-${c.pid}` });
}

/** buildShiftReportDocument (A4): every entry, then expected, counted, difference. */
export function printShiftReport(sh) {
  const hs = H.hs(PAPER.a4);
  const accent = H.MONEY;
  const cur = (e) => (e.currency === 'USD' ? usdText(e.amountCur) : money(e.amountCur));
  const opt = (v, f) => (v == null ? '-' : f(v));
  const open = !sh.closedAt;
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.shiftReport, sub: s.printSubBilling, refs: [s.shiftNo(sh.id), open ? s.shiftOpen : s.shiftClosed], accent, s: hs }),
    H.card([[s.cashier, sh.username], [s.openedAt, fmtDateTime(sh.openedAt)], [s.closedAt, sh.closedAt ? fmtDateTime(sh.closedAt) : null]], hs, { cols: 3 }),
    !(sh.entries || []).length ? H.txt(s.noEntries, {}) : H.table({
      headers: [s.date, s.actions, s.invoice, s.paymentMethodLabel, s.currencyLabel, s.amount, s.iqdValue], numeric: [5, 6], accent, s: hs,
      rows: sh.entries.map((e) => [hhmm(e.at), s.entryKind(e.kind), e.ref || '', s.paymentMethod(e.method), s.currencyName(e.currency || 'IQD'), cur(e), money(e.amount)]),
    }),
    H.title(s.difference, hs, accent),
    H.table({
      headers: [s.currencyLabel, s.expected, s.counted, s.difference], numeric: [1, 2, 3], accent, s: hs,
      rows: [
        [s.currencyName('IQD'), money(sh.expectedIqd), opt(sh.countedIqd, money), opt(sh.differenceIqd, money)],
        [s.currencyName('USD'), usdText(sh.expectedUsdCents), opt(sh.countedUsdCents, usdText), opt(sh.differenceUsdCents, usdText)],
      ],
    }),
    sh.note ? H.note(s.notes, sh.note, hs, { accent, rtl: isArabic() }) : null,
    H.signs([[s.cashier, sh.username], [s.sigSupervisor, null]], hs),
  ].filter(Boolean), { size: PAPER.a4, margin: 12, title: `shift-${sh.id}` });
}

/** buildTableDocument (A4 on its side): a title and one table. */
export function printTable(title, headers, rows) {
  const hs = H.hs(PAPER.a4l);
  const figure = /^[-+]?[\d,.]+(\s*(د\.ع|IQD|\$|%))?$/;
  const cell = (r, i) => (i < r.length && r[i] != null ? String(r[i]) : '');
  const numeric = headers.map((_, i) => i).filter((i) => rows.length && rows.every((r) => !cell(r, i).trim() || figure.test(cell(r, i).trim())) && rows.some((r) => cell(r, i).trim()));
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: title, refs: [s.resultsCount(rows.length), fmtDateTime(new Date())], accent: H.CLINICAL, s: hs }),
    H.table({ headers, rows: rows.map((r) => headers.map((_, i) => cell(r, i))), numeric, accent: H.CLINICAL, s: hs }),
  ], { size: PAPER.a4l, margin: 8, title });
}

/** buildInsurerStatementDocument (A4): one insurer's invoices in a period. */
export function printInsurerStatement(st, period) {
  const hs = H.hs(PAPER.a4);
  const accent = H.MONEY;
  const n = (v) => Math.round(Number(v) || 0);
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.insurerStatement, sub: s.printSubBilling, line: String(st.name), refs: [period], accent, s: hs }),
    H.table({
      headers: [s.invoice, s.date, s.name, s.policyNumber, s.insuranceShare, s.paidAmount, s.owed], numeric: [4, 5, 6], accent, s: hs,
      rows: (st.invoices || []).map((i) => [String(i.number), fmtDateTime(i.createdAt).slice(0, 10), String(i.patientName || i.pid), i.policyNumber || '', money(n(i.share)), money(n(i.paid)), money(n(i.balance))]),
    }),
    H.totals([[s.insuranceShare, money(n(st.share))], [s.paidAmount, money(n(st.paid))]], hs, { accent, strong: [s.owed, money(n(st.balance))] }),
  ], { size: PAPER.a4, margin: 12, title: `insurer-${st.id || ''}` });
}
