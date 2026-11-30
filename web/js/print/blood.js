// The blood bank's prints (pdf_service.dart): the A5 stock matrix, the A5
// transfusion voucher and the A4 stock report.
import { h } from '../ui.js';
import { s, isArabic, fmtDateTime } from '../i18n.js';
import { hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, printPages, page, PAPER } from './engine.js';

export const GROUPS = ['O+', 'O-', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-'];
export const COMPONENTS = ['RBC', 'WB', 'FFP', 'PLT', 'CRYO'];

const box = (text, hs, { bold, color, fill } = {}) => h('div', { style: { background: fill || 'transparent', padding: '2pt', textAlign: 'center', fontSize: `${hs.base}pt`, fontWeight: bold ? 700 : 400, color: color || H.INK } }, text);

/** buildBloodStockA5: components × groups, n / minimum. */
export function printBloodStock(stock) {
  const hs = H.hs(PAPER.a5);
  const accent = H.BLOOD;
  const el = page({
    size: PAPER.a5, margin: 6,
    children: h('div', { style: { display: 'flex', flexDirection: 'column', height: '100%' } },
      H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.bloodStockReport, sub: s.printSubBlood, refs: [fmtDateTime(new Date())], accent, s: hs }),
      H.table({
        headers: [s.componentLabel, ...GROUPS, s.total], widths: ['2.2fr', ...GROUPS.map(() => '1fr'), '1fr'],
        centered: GROUPS.map((_, i) => i + 1).concat([GROUPS.length + 1]), bold: [0], accent, s: hs,
        rows: Object.entries(stock).map(([comp, row]) => {
          let total = 0;
          const cells = GROUPS.map((g) => {
            const c = row?.[g] || {};
            const n = Math.round(c.n || 0);
            const min = Math.round(c.min || 0);
            total += n;
            const low = min > 0 && n < min;
            return box(min > 0 ? `${n} / ${min}` : String(n), hs, { bold: low || n === 0, color: n === 0 ? H.WARN : low ? H.MONEY : null, fill: n === 0 ? '#FFEBEE' : low ? '#FFF8E1' : null });
          });
          return [s.component(comp), ...cells, box(String(total), hs, { bold: true })];
        }),
      }),
      H.note(null, s.bloodStockLegend, hs, { accent, rtl: isArabic() }),
      h('div', { style: { flex: 1 } }),
      H.signs([[s.bloodPreparedBy, null], [s.bloodCheckedBy, null]], hs)),
  });
  printPages([el], { size: PAPER.a5, title: 'blood-stock' });
}

/** buildBloodVoucherA5: the bag, the patient, the issue, bedside checks. */
export function printBloodVoucher(u, { patientGroup, doctor, emergency = false } = {}) {
  const hs = H.hs(PAPER.a5);
  const accent = H.BLOOD;
  const el = page({
    size: PAPER.a5, margin: 6,
    overlay: H.watermark(hospitalName(), accent, hs),
    children: h('div', { style: { display: 'flex', flexDirection: 'column', height: '100%', position: 'relative', zIndex: 1 } },
      H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.bloodVoucher, sub: s.printSubBlood, refs: [u.unitNo, fmtDateTime(u.issuedAt)], accent, s: hs }),
      emergency ? h('div', { style: { marginBottom: `${hs.base}pt`, padding: '5pt', background: '#FFEBEE', border: `0.8pt solid ${accent}`, borderRadius: '4pt', textAlign: 'center' } },
        H.txt(s.bloodEmergencyNote, { fontSize: `${hs.base + 1}pt`, fontWeight: 700, color: accent })) : null,
      H.title(s.bloodVoucherBag, hs, accent),
      H.card([[s.bagNumber, u.unitNo], [s.componentLabel, s.component(u.component)], [s.bloodGroupLabel, u.group], [s.expiryDate, u.expiry], u.volume != null ? [s.volumeMl, String(u.volume)] : null].filter(Boolean), hs),
      H.title(s.bloodVoucherPatient, hs, accent),
      H.card([[s.patientName, u.issuedName], [s.fileNumber, u.issuedPid], [s.bloodGroupLabel, patientGroup], [s.wardLabel, u.issuedWard], doctor ? [s.doctor, doctor] : null].filter(Boolean), hs),
      H.title(s.bloodVoucherIssue, hs, accent),
      H.card([[s.issuedLabel, fmtDateTime(u.issuedAt)], [s.receivedByNurse, u.issuedToNurse]], hs),
      H.note(null, s.bloodBedsideChecks, hs, { accent, rtl: isArabic() }),
      h('div', { style: { flex: 1 } }),
      H.signs([[s.bloodSignIssuer, null], [s.bloodSignReceiver, null], [s.bloodSignDoctor, doctor]], hs)),
  });
  printPages([el], { size: PAPER.a5, title: `blood-${u.unitNo}` });
}

/** buildBloodStockDocument (A4): the counts against the minimum, then every bag. */
export function printBloodStockReport(bags, settings) {
  const hs = H.hs(PAPER.a4);
  const accent = H.BLOOD;
  const minFor = (c, g) => Math.round(settings?.minStock?.[c]?.[g] || 0);
  const usable = bags.filter((u) => u.usable && u.status === 'available');
  const n = (c, g) => usable.filter((u) => u.component === c && u.group === g).length;
  const sorted = [...bags].sort((a, b) => String(a.expiry).localeCompare(String(b.expiry)));
  const heldFor = (u) => u.crossmatch?.patientName;
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.stockReportTitle, sub: s.printSubBlood, refs: [fmtDateTime(new Date())], accent, s: hs }),
    H.note(null, s.stockHint, hs, { accent, rtl: isArabic() }),
    H.table({
      headers: [s.componentLabel, ...GROUPS], widths: ['2.4fr', ...GROUPS.map(() => '1fr')], centered: GROUPS.map((_, i) => i + 1), bold: [0], accent, s: hs,
      rows: COMPONENTS.map((c) => [s.component(c), ...GROUPS.map((g) => {
        const low = n(c, g) < minFor(c, g);
        return box(minFor(c, g) > 0 ? `${n(c, g)} / ${minFor(c, g)}` : String(n(c, g)), hs, { bold: low, color: low ? H.WARN : null });
      })]),
    }),
    H.title(`${s.bagsInStock}: ${bags.length}`, hs),
    H.table({
      headers: [s.unitNo, s.componentLabel, s.bloodGroup, s.expiryDate, s.status, s.placeLabel], widths: ['2.4fr', '1.8fr', '1fr', '1.6fr', '2.2fr', '1.6fr'], centered: [2], accent, s: hs,
      rows: sorted.map((u) => [u.unitNo, s.component(u.component), h('b', u.group), u.expiry, h('span', { style: { color: u.usable ? H.INK : H.WARN } }, heldFor(u) ? `${s.bagState(u.state)} · ${heldFor(u)}` : s.bagState(u.state)), u.location || '']),
    }),
    H.signs([[s.bloodPreparedBy, null], [s.bloodCheckedBy, null]], hs),
  ], { size: PAPER.a4, margin: 12, title: 'blood-stock' });
}
