// Ward prints (pdf_service.dart): the filtered patient list and the missed
// doses report, on A4 on its side.
import { s, fmtDateTime } from '../i18n.js';
import { hospitalName, logoUrl } from '../state.js';
import * as H from './house.js';
import { printFlow, PAPER } from './engine.js';

const or = (v) => (v == null || String(v).trim() === '' ? '-' : String(v));

export function printPatientList(patients) {
  const hs = H.hs(PAPER.a4l);
  const statusOf = (p) => (p.discharged ? s.statusDischarged : p.inSurgery ? s.statusInSurgery : p.roomNumber || p.floor ? s.statusOnFloor : s.statusAwaitingRoom);
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.patientList, sub: s.printSubWards, refs: [s.resultsCount(patients.length), fmtDateTime(new Date())], accent: H.CLINICAL, s: hs }),
    H.table({
      headers: [s.patientId, s.name, s.age, s.sex, s.doctor, s.surgeryType, s.roomSlashFloor, s.patientType, s.status],
      widths: ['1.6fr', '3fr', '0.7fr', '0.9fr', '1.8fr', '2.2fr', '1.2fr', '1.5fr', '1.4fr'], numeric: [2], bold: [1], accent: H.CLINICAL, s: hs,
      rows: patients.map((p) => [p.pid, or(p.pName), or(p.pAge), p.pSex ? s.sexLabel(p.pSex) : '-', or(p.doctorName), or(p.surgType), `${or(p.roomNumber)} / ${or(p.floor)}`, p.type ? s.typeLabel(p.type) : '-', statusOf(p)]),
    }),
  ], { size: PAPER.a4l, margin: 8.5, title: 'patients' });
}

export function printMissedDoses(rows, { period, room } = {}) {
  const hs = H.hs(PAPER.a4l);
  printFlow([
    H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.missedDoses, sub: s.printSubWards, refs: [period], accent: H.CLINICAL, s: hs }),
    H.card([room ? [s.room, room] : null, [s.missedDoses, s.missedDosesCount(rows.length)]].filter(Boolean), hs),
    !rows.length ? H.txt(s.noMissedDoses, {}) : H.table({
      headers: [s.recordedAt, s.name, s.roomSlashFloor, s.medication, s.status, s.outcomeNoteLabel, s.recordedBy],
      widths: ['1.6fr', '2.4fr', '1.1fr', '2.4fr', '1.2fr', '3fr', '1.2fr'], bold: [1], accent: H.CLINICAL, s: hs,
      rows: rows.map((r) => [fmtDateTime(r.doneAt || r.dueAt), `${or(r.patientName)}\n${r.pid}`, `${or(r.roomNumber)} / ${or(r.floor)}`, or(r.medication), s.outcomeLabel(String(r.outcome)), or(r.note), or(r.doneBy)]),
    }),
    H.signs([[s.sigWardNurse, null], [s.sigDutyDoctor, null]], hs),
  ], { size: PAPER.a4l, margin: 8.5, title: 'missed-doses' });
}
