// The pharmacy's prints (pdf_service.dart: buildPharmacyRx, the 150 × 100
// invoice, both together) and the live Rx preview on the form.
import { h } from '../ui.js';
import { s } from '../i18n.js';
import { money, hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { page, printPages, printFlow, PAPER, previewOf } from './engine.js';
import { isArabic } from '../i18n.js';

/** PharmacySettings with the app's defaults. */
export function rxSettings(raw = {}) {
  const flag = (k) => raw[k] ?? true;
  return {
    paper: raw.paper || 'a5p', paperW: raw.paperW ?? 148, paperH: raw.paperH ?? 210, template: raw.template || 'classic',
    topSpaceMm: raw.topSpaceMm ?? 35, fontSize: raw.fontSize ?? 11, density: raw.density || 'normal', color: raw.color || '#0f766e',
    showRx: flag('showRx'), showWatermark: flag('showWatermark'), showClinic: flag('showClinic'), showPharmacistSign: flag('showPharmacistSign'),
    footer: raw.footer || '',
  };
}

/** pharmacyRxFormat: [w, h] mm and the page margin. */
export function rxFormat(st) {
  switch (st.paper) {
    case 'a5l': return { size: PAPER.a5l, margin: null };
    case 'a4': return { size: PAPER.a4, margin: null };
    case 'thermal80': return { size: [80, 200], margin: 4 };
    case 'custom': return { size: [Math.min(400, Math.max(50, st.paperW)), Math.min(400, Math.max(50, st.paperH))], margin: 8 };
    default: return { size: PAPER.a5, margin: null };
  }
}

const clampFont = (v) => Math.min(18, Math.max(7, v));

/** One Rx page (_pharmacyRxPage). */
export function rxPage(rx, raw) {
  const st = rxSettings(raw);
  const rtl = isArabic();
  const { size } = rxFormat(st);
  const accent = H.hex(st.color);
  const k = clampFont(st.fontSize) / 11;
  const hs = H.scaled(H.hs(size), k);
  hs.pad = { compact: 0.7, relaxed: 1.6 }[st.density] || 1.0;
  const narrow = size[0] < 100;
  const dash = (v) => (v == null || !String(v).trim() ? '—' : String(v).trim());
  const refs = [`#${rx.number}`, rx.day];
  const hospital = hospitalName();
  const logo = logoUrl();
  const doctorLine = rx.doctor && rx.doctor.trim()
    ? `${s.doctor}: ${rx.doctor.trim()}${st.showClinic && rx.clinic && rx.clinic.trim() ? `  (${rx.clinic.trim()})` : ''}` : null;
  const pt = (v) => `${v}pt`;

  let header;
  if (st.template === 'preprinted') {
    header = h('div', null,
      h('div', { style: { height: `${Math.min(150, Math.max(0, st.topSpaceMm))}mm` } }),
      h('div', { style: { display: 'flex', alignItems: 'center', marginBottom: pt(hs.base), paddingBottom: pt(hs.base * 0.5), borderBottom: `0.8pt dashed ${accent}` } },
        h('span', { style: { flex: 1, fontSize: pt(hs.base + 2), fontWeight: 700, color: accent } }, s.pharmacyRxTitle),
        H.refLine(refs, { fontSize: pt(hs.base), fontWeight: 700, color: H.INK2 })));
  } else if (st.template === 'modern') {
    header = h('div', { style: { display: 'flex', alignItems: 'center', gap: pt(hs.base), marginBottom: pt(hs.base), padding: `${pt(hs.base * 0.9)} ${pt(hs.base * 1.1)}`, background: accent, borderRadius: '7pt' } },
      logo ? h('img', { src: logo, alt: '', style: { width: pt(hs.title * 2.2), height: pt(hs.title * 2.2), objectFit: 'contain' } }) : null,
      h('div', { style: { flex: 1, display: 'flex', flexDirection: 'column' } },
        H.txt(hospital, { fontSize: pt(hs.title), fontWeight: 700, color: '#fff' }),
        H.txt(s.printSubPharmacy, { fontSize: pt(hs.small), color: '#fff' })),
      h('div', { style: { display: 'flex', flexDirection: 'column', alignItems: 'flex-end' } },
        H.txt(s.pharmacyRxTitle, { fontSize: pt(hs.badge), fontWeight: 700, color: '#fff' }),
        H.refLine(refs, { fontSize: pt(hs.small), fontWeight: 700, color: '#fff' })));
  } else {
    header = H.header({ hospital, logo, badge: s.pharmacyRxTitle, sub: s.printSubPharmacy, line: doctorLine, refs, accent, s: hs });
  }

  const modern = st.template === 'modern' || st.template === 'preprinted';
  const facts = [
    [s.patientName, rx.patient],
    [s.pharmacyAgeSex, [rx.age, rx.sex].filter((v) => v).join(' / ')],
    modern ? [s.doctor, dash(rx.doctor)] : null,
    modern && st.showClinic ? [s.pharmacyClinic, dash(rx.clinic)] : null,
    rx.allergy ? [s.pharmacyAllergy, rx.allergy] : null,
  ].filter(Boolean);
  const lines = (rx.lines || []).filter((l) => (l.name || '').trim());
  const table = H.table({
    headers: ['#', s.pharmacyDrug, ...(narrow ? [] : [s.pharmacyStrength]), s.pharmacyCount, s.pharmacyDosage, ...(narrow ? [] : [s.notes])],
    widths: narrow ? ['14pt', '3fr', '20pt', '3fr'] : ['18pt', '3fr', '1.3fr', '28pt', '3.2fr', '1.8fr'],
    centered: narrow ? [0, 2] : [0, 2, 3],
    bold: [1],
    rows: lines.map((l, i) => [String(i + 1), l.name, ...(narrow ? [] : [l.strength || '']), String(l.count), l.dosage || '', ...(narrow ? [] : [h('span', { dir: 'auto', style: { fontSize: pt(hs.small), color: H.INK2 } }, l.note || '')])]),
    accent, s: hs,
  });
  const signList = [
    rx.doctor && rx.doctor.trim() ? [s.sigTreatingDoctor, rx.doctor] : null,
    st.showPharmacistSign ? [s.sigPharmacist, dash(rx.pharmacist)] : null,
  ].filter(Boolean);
  let body = h('div', { style: { display: 'flex', flexDirection: 'column', height: '100%' } },
    header,
    H.card(facts, hs, { cols: narrow ? 1 : 2, warn: [s.pharmacyAllergy] }),
    st.showRx ? h('div', { style: { paddingBottom: pt(hs.base * 0.3), fontFamily: 'Amiri', fontWeight: 700, fontSize: pt(hs.title * 1.4), color: accent, lineHeight: 1.1 } }, 'Rx') : null,
    table,
    rx.notes ? H.note(s.printNotes, rx.notes, hs, { accent, rtl }) : null,
    h('div', { style: { flex: 1 } }),
    signList.length ? H.signs(signList, hs) : null,
    H.footLines([st.footer, H.footer.line], hs));
  if (st.template === 'double') {
    body = h('div', { style: { height: '100%', padding: '3pt', border: `1.4pt solid ${accent}`, borderRadius: '6pt' } },
      h('div', { style: { height: '100%', padding: '7pt', border: `0.5pt solid ${accent}`, borderRadius: '4pt' } }, body));
  }
  return page({
    size, margin: narrow ? 6 * 0.3528 : 16 * 0.3528, children: body,
    overlay: st.showWatermark ? H.watermark(`Rx  ${hospital}`, accent, hs) : null,
  });
}

/** The 150 × 100 pharmacy invoice (_pharmacyInvoicePage), flowing onto more slips. */
export function invoiceContent(rx) {
  const hs = H.hs(PAPER.slip);
  const accent = H.MONEY;
  return [
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.pharmacyInvoiceTitle, sub: s.printSubPharmacy, refs: [`RX-${rx.number}`, rx.day], accent, s: hs }),
    H.card([[s.patientName, rx.patient], [s.patientId, rx.pid], [s.pharmacyPayment, s.pharmacyStatus(rx.status)]], hs),
    H.table({
      headers: ['#', s.pharmacyDrug, s.pharmacyCount, s.price, s.total],
      widths: ['16pt', '4fr', '28pt', '1.8fr', '1.8fr'], centered: [0, 2], numeric: [3, 4],
      rows: (rx.lines || []).map((l, i) => [String(i + 1), `${l.name}${l.strength ? ` ${l.strength}` : ''}`, String(l.count), money(l.unitPrice), money(l.count * l.unitPrice)]),
      accent, s: hs,
    }),
    H.totals([
      rx.discount > 0 ? [s.discount, `- ${money(rx.discount)}`] : null,
      rx.tax > 0 ? [`${s.pharmacyTax} (${rx.taxPct}%)`, money(rx.tax)] : null,
    ].filter(Boolean), hs, { accent, strong: [s.total, money(rx.total)] }),
    H.slipSigns([[s.sigPharmacist, rx.pharmacist], [s.sigRecipient, null]], hs),
  ];
}

/** printPharmacy: 'rx', 'invoice' or 'both'. */
export function printPharmacy(rx, what, settings) {
  const cancelled = rx.cancelled ? H.watermark(s.cancelledWatermark, 'red', H.hs(PAPER.slip), true) : null;
  if (what === 'invoice') {
    return printFlow(invoiceContent(rx), { size: PAPER.slip, margin: 5, title: `rx-${rx.number}`, pageNumbers: false, watermark: cancelled });
  }
  const pageEl = rxPage(rx, settings);
  if (what === 'both' && rx.status !== 'rx') {
    const slip = page({ size: PAPER.slip, margin: 5, children: invoiceContent(rx), overlay: cancelled });
    return printPages([pageEl, slip], { size: rxFormat(rxSettings(settings)).size, title: `rx-${rx.number}` });
  }
  return printPages([pageEl], { size: rxFormat(rxSettings(settings)).size, title: `rx-${rx.number}` });
}

/** RxPagePreview: the Rx as it will print, scaled to the panel. */
export function rxPreview(rx, settings) {
  return h('div.rx-preview-frame', previewOf(rxPage(rx, settings)));
}
