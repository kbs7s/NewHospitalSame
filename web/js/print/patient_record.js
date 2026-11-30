// The patient's prints (pdf_service.dart buildDocument, buildWristband-
// Document): the registration record (new patient, insurance or cath
// admission with its consents) on A4, and the 4 × 1.5 in wristband.
import { h } from '../ui.js';
import { s, fmtDateTime } from '../i18n.js';
import { hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, printPages, page } from './engine.js';
import { qrSvg } from '../qr.js';

const or = (v) => (v == null || String(v).trim() === '' ? '-' : String(v));
const num = (v) => (v == null ? '-' : Number(v).toLocaleString('en'));

export function printRecord(p) {
  const hs = H.hs([210, 297]);
  const accent = H.CLINICAL;
  const cathPatient = p.type === 'Catheterization';
  const ins = p.type === 'Insurance' ? p.insCase : null;
  const cath = cathPatient ? p.cath : null;
  const title = cathPatient ? s.cathAdmissionSheet : p.type === 'Insurance' ? s.insRegistration : s.patientRecord;
  const doctor = cathPatient ? cath?.cardiologist : p.doctorName;
  const alerts = String(p.alerts || '').split(',').map((x) => x.trim()).filter(Boolean);
  const allergy = !!cath?.contrastAllergy;
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: title, sub: s.printSubReception, line: doctor ? `${s.doctor}: ${doctor}` : null, refs: [p.pid, fmtDateTime(p.timeIn)], accent, s: hs }),
    p.type === 'Insurance' ? H.card([
      [s.insPickCase, ins ? String(ins.number) : null], [s.healthNumberLabel, ins?.healthNo || p.healthNumber],
      ins?.total != null ? [s.insTotal, num(ins.total)] : null,
      ins?.dirShare != null ? [`${s.insDirShareLabel}${ins.dirPct == null ? '' : ` (${ins.dirPct}%)`}`, num(ins.dirShare)] : null,
      ins?.patientShare != null ? [s.insPatientShareLabel, num(ins.patientShare)] : null,
    ].filter(Boolean), hs) : null,
    H.card([
      [s.name, p.pName], [s.age, p.pAge], [s.sex, p.pSex ? s.sexLabel(p.pSex) : null], [s.phone, p.phone], [s.motherName, p.momName], [s.address, p.location],
      [s.registeredAt, fmtDateTime(p.timeIn)], [s.dischargedOn, fmtDateTime(p.timeOut)],
      !cathPatient ? [s.anesthesiaDoctor, p.drAnest] : null, !cathPatient ? [s.surgeryType, p.surgType] : null,
      [s.room, p.roomNumber], [s.floor, p.floor], [s.surgeryStart, fmtDateTime(p.timeInSurgery)], [s.surgeryEnd, fmtDateTime(p.timeOutSurgery)], [s.floorEntryTime, fmtDateTime(p.floorEntryTime)],
      alerts.length ? [s.clinicalAlerts, alerts.map((a) => s.alertLabel(a)).join('، ')] : null,
    ].filter(Boolean), hs, { warn: [s.clinicalAlerts] }),
    cathPatient ? [H.title(s.cathDetails, hs, accent), H.card([
      [s.cathProcedure, s.cathProcedureLabel(cath?.procedure)], [s.cathReferrer, cath?.referrer], [s.cathWeight, cath?.weight], [s.cathCreatinine, cath?.creatinine],
      [s.cathContrastAllergy, allergy ? s.yes : s.no], [s.cathNotes, cath?.notes],
    ], hs, { warn: allergy ? [s.cathContrastAllergy] : [] })] : null,
    String(p.notes || '').trim() ? H.note(s.notes, p.notes.trim(), hs, { accent, rtl: s.isArabic }) : null,
    // Consent forms are always Arabic legal text.
    String(p.consentSurgeryText || '').trim() ? H.note(cathPatient ? s.cathConsentTitle : s.surgeryConsentTitle, p.consentSurgeryText.trim(), hs, { accent, rtl: true }) : null,
    String(p.consentFamilyText || '').trim() ? H.note(s.familyConsentTitle, p.consentFamilyText.trim(), hs, { accent, rtl: true }) : null,
    H.signs([[s.sigPatient, p.pName], [s.sigChartClerk, null], [s.sigFamily, null], [s.sigFamily, null]], hs),
  ], { size: [210, 297], margin: '9mm 12.7mm', title: `patient_${p.pid}`, watermark: H.watermark(hospitalName(), accent, hs) });
}

/** The wristband label; the QR code holds only the patient ID. */
export function printWristband(p) {
  const accent = H.CLINICAL;
  const size = [101.6, 38.1];
  const name = p.pName || s.unnamedPatient;
  const qr = h('div', { style: { padding: '2pt', border: `0.7pt solid ${H.LINE}`, borderRadius: '3pt', flex: 'none' } });
  qr.innerHTML = qrSvg(p.pid, '60pt');
  const el = page({
    size, margin: 1.8,
    children: h('div', { style: { height: '100%', border: `1.4pt solid ${accent}`, borderRadius: '5pt', padding: '5pt 7pt', display: 'flex', alignItems: 'center', gap: '8pt' } },
      h('div', { style: { flex: 1, minWidth: 0, overflow: 'hidden' } },
        h('div', { style: { display: 'flex', alignItems: 'center', gap: '8pt', paddingBottom: '2pt', marginBottom: '2pt', borderBottom: `1pt solid ${accent}` } },
          H.txt(hospitalName(), { fontSize: '7.5pt', fontWeight: 700, color: accent, whiteSpace: 'nowrap' }),
          h('span', { style: { background: accent, color: '#fff', borderRadius: '3pt', padding: '1pt 5pt', fontSize: '6.5pt', fontWeight: 700, whiteSpace: 'nowrap' } }, s.patientIdBadge)),
        h('div', { dir: 'auto', style: { fontSize: '14pt', fontWeight: 700, whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' } }, name),
        H.refLine([`${s.age}: ${or(p.pAge)}`, `${s.sex}: ${p.pSex ? s.sexLabel(p.pSex) : '-'}`], { fontSize: '9pt', fontWeight: 700, color: H.INK2 }),
        h('div', { style: { fontSize: '9pt', color: H.INK2, whiteSpace: 'nowrap' } }, `${s.doctor}: ${or(p.doctorName)}`),
        h('div', { dir: 'ltr', style: { fontSize: '11.5pt', fontWeight: 700, color: accent } }, `ID: ${p.pid}`)),
      qr),
  });
  printPages([el], { size, title: `wristband_${p.pid}` });
}
