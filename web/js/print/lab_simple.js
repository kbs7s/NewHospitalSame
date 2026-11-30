// A patient's lab results on A4 (pdf_service.dart buildLabReportDocument)
// and one imaging report (buildRadiologyReportDocument).
import { h } from '../ui.js';
import { s, isArabic, fmtDateTime } from '../i18n.js';
import { hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, PAPER } from './engine.js';
import { labRange } from '../lab_model.js';

export function printLabReport(p, results) {
  const rtl = isArabic();
  const hs = H.hs(PAPER.a4);
  const accent = H.CLINICAL;
  const ab = (o) => o.status === 'resulted' && o.flag && o.flag !== 'N';
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.labReport, sub: s.printSubLab, refs: [p.pid, fmtDateTime(new Date())], accent, s: hs }),
    H.card([[s.name, p.pName], [s.patientId, p.pid]], hs),
    H.table({
      headers: [s.description, s.result, s.unit, s.normalRange, s.status, s.date],
      widths: ['3fr', '1.6fr', '1.4fr', '2fr', '1.4fr', '2.2fr'],
      rows: results.map((o) => [
        h('span', { style: { fontWeight: ab(o) ? 700 : 400 } }, o.testName),
        h('span', { style: { fontWeight: 700, color: ab(o) ? H.WARN : H.INK } }, `${o.value ?? ''}${o.amended ? ' *' : ''}`),
        o.unit || '', labRange(o.refLow, o.refHigh, o.refText),
        h('span', { style: { fontWeight: ab(o) ? 700 : 400, color: ab(o) ? H.WARN : H.INK } }, s.labFlagLabel(o.flag)),
        fmtDateTime(o.resultedAt),
      ]),
      accent, s: hs,
    }),
    results.some((o) => o.amended) ? h('div', { style: { paddingTop: '4pt', fontSize: `${hs.small}pt`, color: H.SUB } }, `* ${s.amended}`) : null,
    H.signs([[s.sigLabTech, null], [s.sigPathologist, null]], hs),
    H.footLines([H.footer.line, p.pid], hs),
  ], { size: PAPER.a4, margin: 28 * 0.3528, title: `lab-${p.pid}`, watermark: H.watermark(hospitalName(), accent, hs), rtl });
}

export function printRadiologyReport(o) {
  const rtl = isArabic();
  const hs = H.hs(PAPER.a4);
  const accent = H.CLINICAL;
  const body = (text) => String(text || '').split('\n').map((line) => h('div', { dir: 'auto', style: { fontSize: `${hs.base + 0.6}pt`, lineHeight: 1.6, paddingBottom: '3pt' } }, line || ' '));
  const exam = rtl ? (o.examNameAr || o.examName) : o.examName;
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.imagingReport, sub: s.printSubRadiology, refs: [o.pid, fmtDateTime(o.reportedAt || o.doneAt || o.orderedAt)], accent, s: hs }),
    H.card([[s.name, o.patientName], [s.doctor, o.patientDoctor], [s.imaging, `${exam} · ${s.modality(o.modality)}`], [s.orderedByLabel, `${o.orderedBy} · ${fmtDateTime(o.orderedAt)}`], [s.clinicalNote, o.notes]], hs),
    H.title(s.findings, hs, accent), ...body(o.findings),
    o.impression && o.impression.trim() ? [H.title(s.impression, hs, accent), ...body(o.impression)] : null,
    h('div', { style: { margin: '8pt 0', display: 'flex' } }, h('span', { style: { padding: `${hs.base * 0.3}pt ${hs.base}pt`, border: `1pt solid ${o.abnormal ? H.WARN : accent}`, borderRadius: '4pt', fontWeight: 700, color: o.abnormal ? H.WARN : accent } }, o.abnormal ? s.abnormalLabel : s.normalLabel)),
    H.card([[s.reportedByLabel, `${o.reportedBy || ''} · ${fmtDateTime(o.reportedAt)}${o.version > 1 ? ` · ${s.versionN(o.version)}` : ''}`]], hs, { cols: 1 }),
    H.signs([[s.sigRadiologist, o.reportedBy]], hs, { stamp: true, stampLabel: s.stamp }),
    H.footLines([H.footer.line, o.pid], hs),
  ], { size: PAPER.a4, margin: 28 * 0.3528, title: `imaging-${o.id}`, watermark: H.watermark(hospitalName(), accent, hs), rtl });
}
