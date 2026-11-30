// Billing's prints on the 150 × 100 mm slip (pdf_service.dart:
// buildInvoiceDocument, buildReceiptDocument).
import { h } from '../ui.js';
import { s, isArabic, fmtDateTime, fmtDate } from '../i18n.js';
import { money, hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, printPages, page, PAPER } from './engine.js';

export const usdText = (cents) => `$${((cents || 0) / 100).toFixed(2)}`;

export function printInvoice(inv) {
  const rtl = isArabic();
  const hs = H.hs(PAPER.slip);
  const accent = H.MONEY;
  const cancelled = inv.status === 'cancelled';
  const insured = inv.insuranceCompanyId != null;
  const patientShare = inv.total - (inv.insuranceShare || 0);
  const patientBalance = patientShare - ((inv.paid || 0) - (inv.insurancePaid || 0));
  const payments = inv.payments || [];
  const edge = `2.6pt solid ${accent}`;
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.invoice, sub: s.printSubBilling, refs: [inv.number, fmtDateTime(inv.createdAt)], accent, s: hs }),
    H.card([
      [s.name, inv.patientName],
      inv.isOutside ? [s.patientType, s.outsidePatient] : [s.patientId, inv.pid],
      [s.doctor, inv.patientDoctor],
      [s.phone, inv.isOutside ? inv.patientPhone : null],
      [s.status, s.invoiceStatus(inv.status)],
      insured ? [s.insuranceCompany, inv.insuranceCompanyName] : null,
      insured ? [s.policyNumber, inv.policyNumber] : null,
      insured ? [s.insuranceShare, money(inv.insuranceShare)] : null,
      insured ? [s.patientShare, money(patientShare)] : null,
      insured ? [s.patientBalance, money(patientBalance)] : null,
      cancelled ? [s.reason, inv.cancelReason] : null,
      [s.notes, inv.notes],
    ].filter(Boolean), hs, { cols: 3 }),
    H.table({
      headers: ['#', s.description, s.amount], widths: ['18pt', '6fr', '2.4fr'], centered: [0], numeric: [2],
      rows: (inv.items || []).map((i, n) => [String(n + 1), i.qty > 1 ? `${i.description} × ${i.qty}` : i.description, money(i.qty * i.unitPrice)]),
      accent, s: hs,
    }),
    h('div', { style: { display: 'flex', gap: `${hs.base}pt`, alignItems: 'flex-start', breakInside: 'avoid' } },
      h('div', { style: { flex: 1, minWidth: 0 } },
        payments.length ? h('div', { style: { marginTop: `${hs.base * 0.6}pt`, padding: `${hs.base * 0.4}pt ${hs.base}pt`, background: H.SURFACE, [rtl ? 'borderRight' : 'borderLeft']: edge, display: 'flex', gap: '5pt' } },
          H.txt(`${s.payments}:`, { fontSize: `${hs.small}pt`, fontWeight: 700, color: H.SUB }),
          h('div', payments.map((p) => h('div', { style: { display: 'flex', gap: '4pt', fontSize: `${hs.small}pt` } },
            h('span', { style: { color: H.SUB } }, fmtDate(p.receivedAt)), h('span', s.paymentMethod(p.method)), h('b', money(p.amount)))))) : null,
        H.slipSigns([[s.sigIssuedBy, inv.createdBy], [s.sigRecipient, null]], hs)),
      h('div', { style: { flex: 1 } }, H.totals([
        [s.subtotal, money(inv.subtotal)],
        inv.discount > 0 ? [s.discount, `- ${money(inv.discount)}`] : null,
        [s.total, money(inv.total)],
        [s.paidAmount, money(inv.paid)],
      ].filter(Boolean), hs, { accent, strong: [s.balanceDue, money(inv.total - inv.paid)], width: '100%' }))),
  ], { size: PAPER.slip, margin: 5, title: inv.number, pageNumbers: false, watermark: cancelled ? H.watermark(s.cancelledWatermark, 'red', hs, true) : null, rtl });
}

export function printReceipt(inv, p) {
  const hs = H.hs(PAPER.slip);
  const accent = H.MONEY;
  const usd = p.currency === 'USD';
  const pageEl = page({
    size: PAPER.slip, margin: 5,
    children: h('div', { style: { display: 'flex', flexDirection: 'column', height: '100%' } },
      H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.paymentReceipt, sub: s.printSubBilling, refs: [String(p.id ?? '-'), fmtDateTime(p.receivedAt)], accent, s: hs }),
      H.card([
        [s.receivedFrom, inv.patientName || inv.pid],
        inv.isOutside ? null : [s.patientId, inv.pid],
        [s.doctor, inv.patientDoctor],
        [s.forInvoice, inv.number],
        inv.insuranceCompanyId != null && p.payer === 'insurance' ? [s.insuranceCompany, inv.insuranceCompanyName || ''] : null,
        [s.paymentMethodLabel, s.paymentMethod(p.method)],
        p.note ? [s.notes, p.note] : null,
      ].filter(Boolean), hs),
      H.totals([[s.remainingAfter, money(inv.total - inv.paid)]], hs, { accent, strong: [s.amountReceived, usd ? `${usdText(p.amountCur)} (${money(p.amount)})` : money(p.amount)], width: '100%' }),
      h('div', { style: { flex: 1 } }),
      H.slipSigns([[s.receivedByLabel, p.receivedBy], [s.signature, null]], hs)),
  });
  printPages([pageEl], { size: PAPER.slip, title: `receipt-${p.id ?? inv.number}` });
}

/** buildStatementDocument (A4): every invoice, the totals, the payments. */
export function printStatement(st) {
  const hs = H.hs(PAPER.a4);
  const accent = H.MONEY;
  const payments = (st.invoices || []).flatMap((i) => (i.payments || []).map((p) => [i, p]));
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.accountStatement, sub: s.printSubBilling, refs: [st.pid, fmtDateTime(st.generatedAt)], accent, s: hs }),
    H.card([[s.name, st.patientName], [s.patientId, st.pid], [s.doctor, st.doctorName]], hs),
    H.table({
      headers: [s.invoice, s.date, s.total, s.paidAmount, s.balanceDue], numeric: [2, 3, 4], bold: [], accent, s: hs,
      rows: (st.invoices || []).map((i) => [i.number, fmtDate(i.createdAt), money(i.total), money(i.paid), money(i.total - i.paid)]),
    }),
    H.totals([
      [s.totalBilled, money(st.total)], [s.totalPaid, money(st.paid)],
      st.insuranceBalance > 0 ? [s.insuranceBalance, money(st.insuranceBalance)] : null,
      st.insuranceBalance > 0 ? [s.patientBalance, money(st.patientBalance)] : null,
    ].filter(Boolean), hs, { accent, strong: [s.totalOwed, money(st.balance)] }),
    payments.length ? [H.title(s.payments, hs, accent), H.table({
      headers: [s.date, s.invoice, s.paymentMethodLabel, s.amount], numeric: [3], accent, s: hs,
      rows: payments.map(([i, p]) => [fmtDate(p.receivedAt), i.number, s.paymentMethod(p.method), money(p.amount)]),
    })] : null,
  ], { size: PAPER.a4, margin: 12, title: `statement-${st.pid}` });
}
