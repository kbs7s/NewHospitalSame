// Letters (letter_templates.dart, letter_layout.dart, letters_screens.dart):
// the letter types and their fields, the ready Arabic texts, the sick leave
// table, how a letter is laid out on paper, the tile and the pickers.
import { api } from './api.js';
import { s, fmtDate } from './i18n.js';
import { h, put, icon, button, dialog, spinner } from './ui.js';
import { state } from './state.js';
import { statusBadge, patientMarks } from './screens/patient_detail.js';

export const LETTER_TYPES = ['free', 'confirmation', 'medical_report', 'sick_leave', 'birth'];
export const DEFAULT_SUBJECTS = { free: '', confirmation: 'صحة صدور', medical_report: 'تقرير طبي', sick_leave: 'إجازة مرضية', birth: 'تأييد ولادة' };
export const CLOSING = 'للتفضل بالاطلاع مع الاحترام .....';
const ANAESTHESIA = ['التخدير العام', 'التخدير النصفي', 'التخدير الموضعي', 'بدون تخدير'];
const OP_CLASSES = ['كبرى', 'فوق الكبرى', 'وسطى', 'صغرى'];
const DOC_KINDS = ['التقرير الطبي', 'الإجازة المرضية', 'بيان الولادة', 'قائمة الحساب'];
const BIRTH_TYPES = ['طبيعية', 'قيصرية'];
const F = (key, kind, opts = {}) => ({ key, kind, options: [], ...opts });
export const LETTER_FORMS = {
  free: [],
  confirmation: [F('patientSex', 'sex'), F('theirNumber', 'text'), F('theirDate', 'date'), F('docKind', 'choice', { options: DOC_KINDS }), F('reportNumber', 'text'), F('reportDate', 'date'), F('billNumber', 'text'), F('billDate', 'date')],
  medical_report: [F('patientSex', 'sex'), F('admissionDate', 'date'), F('dischargeDate', 'date'), F('operation', 'text', { suggest: 'operation' }), F('doctor', 'text', { suggest: 'doctor' }), F('doctorSex', 'sex'), F('anaesthesia', 'choice', { options: ANAESTHESIA }), F('operationClass', 'choice', { options: OP_CLASSES }), F('extra', 'text')],
  sick_leave: [F('patientSex', 'sex'), F('job', 'text', { suggest: 'job' }), F('address', 'text', { suggest: 'address' }), F('admissionDate', 'date'), F('dischargeDate', 'date'), F('doctor', 'text', { suggest: 'doctor' }), F('doctorSex', 'sex'), F('periodDays', 'text'), F('leaveFrom', 'date')],
  birth: [F('husband', 'text'), F('birthDate', 'date'), F('birthTime', 'time'), F('birthType', 'choice', { options: BIRTH_TYPES }), F('babySex', 'babySex'), F('weight', 'text'), F('babyName', 'text'), F('doctor', 'text', { suggest: 'doctor' }), F('doctorSex', 'sex', { initial: 'F' })],
};
export const isTable = (type) => type === 'sick_leave';
export const typeIcon = (t) => ({ confirmation: 'verified_user_outlined', medical_report: 'medical_information_outlined', sick_leave: 'hotel_outlined', birth: 'child_friendly_outlined' })[t] || 'description_outlined';

export function letterDate(iso) {
  const v = iso || '';
  if (!v) return '';
  const p = v.split('-');
  if (p.length !== 3) return v;
  const n = (x) => { const k = parseInt(x, 10); return Number.isNaN(k) ? 'NaN' : String(k); };
  return `${n(p[2])}/${n(p[1])}/${p[0]}`;
}
export const letterValue = (v) => `( ${!v ? '   ' : v} )`;
export function leaveDays(value) {
  const v = String(value ?? '').trim();
  if (!v) return '';
  const n = Number(v);
  if (!Number.isFinite(n) || n === 0) return v;
  const shown = Number.isInteger(n) ? String(n) : String(n);
  return `${shown} ${n >= 3 && n <= 10 ? 'أيام' : 'يوماً'}`;
}
const female = (f, key = 'patientSex') => f[key] === 'F';
const g = (f, m, fe) => (female(f) ? fe : m);
const dr = (f) => (female(f, 'doctorSex') ? 'الدكتورة' : 'الدكتور');

export function letterBody(type, patientName, fields) {
  const f = fields;
  const v = (k) => String(f[k] ?? '').trim();
  const name = String(patientName ?? '').trim();
  const p = letterValue;
  switch (type) {
    case 'confirmation': {
      const kind = v('docKind') || 'التقرير الطبي';
      let out = `كتابكم المرقم ${p(v('theirNumber'))} بتاريخ ${p(letterDate(v('theirDate')))} .\nنؤيد لكم صحة صدور ${kind} ${kind === 'قائمة الحساب' ? 'المرقمة' : 'المرقم'} ${p(v('reportNumber'))} في ${p(letterDate(v('reportDate')))}`;
      if (v('billNumber') && kind !== 'قائمة الحساب') out += ` وقائمة الحساب المرقمة ${p(v('billNumber'))} في ${p(letterDate(v('billDate')))}`;
      return `${out} ${g(f, 'الخاص بالمريض', 'الخاصة بالمريضة')} ${p(name)} الصادر من مستشفانا .`;
    }
    case 'medical_report':
      return `مستشفانا تهديكم أطيب تحية :\nنؤيد لكم أن ${g(f, 'المريض', 'المريضة')} ${p(name)} قد ${g(f, 'دخل', 'دخلت')} مستشفانا بتاريخ ${p(letterDate(v('admissionDate')))} ${g(f, 'أجريت له', 'أجريت لها')} عملية ${p(v('operation'))} من قبل ${dr(f)} ${p(v('doctor'))} تحت ${p(v('anaesthesia'))} و${g(f, 'خرج', 'خرجت')} بتاريخ ${p(letterDate(v('dischargeDate')))} وكان صنف العملية ${v('operationClass')}.${v('extra') ? `\n${v('extra')}` : ''}`;
    case 'birth': {
      const baby = ({ F: 'مولودة أنثى', twins: 'توأماً' })[f.babySex] || 'مولوداً ذكراً';
      return `مستشفانا تهديكم أطيب تحية :\nنؤيد لكم أن السيدة ${p(name)} زوجة السيد ${p(v('husband'))} قد وضعت ${baby}${v('babyName') ? ` ${p(v('babyName'))}` : ''} في مستشفانا بتاريخ ${p(letterDate(v('birthDate')))}${v('birthTime') ? ` الساعة ${p(v('birthTime'))}` : ''} بولادة ${v('birthType')} من قبل ${dr(f)} ${p(v('doctor'))}${v('weight') ? ` وكان وزن المولود ${p(v('weight'))} كغم` : ''} .`;
    }
    default: return '';
  }
}

export function sickLeaveTable(patientName, f, body) {
  const v = (k) => String(f[k] ?? '').trim();
  const doctor = v('doctor');
  const diagnosis = v('diagnosis') || body;
  const days = v('periodDays') || v('periodText');
  return {
    greeting: 'مستشفانا تهديكم أطيب تحية :',
    intro: `نؤيد لكم أن ${g(f, 'المريض', 'المريضة')} المدرجة بياناته أدناه قد ${g(f, 'راجع', 'راجعت')} مستشفانا وفق ما يلي :`,
    rows: [['اسم المريض', String(patientName ?? '').trim()], ['المهنة', v('job')], ['عنوان السكن', v('address')], ['تاريخ الدخول', letterDate(v('admissionDate'))], ['تاريخ الخروج', letterDate(v('dischargeDate'))], ['الطبيب المعالج', doctor ? `${dr(f)} ${doctor}` : ''], ['التشخيص', diagnosis]],
    leaveRow: `${g(f, 'ويحتاج', 'وتحتاج')} إلى إجازة مرضية لمدة ${letterValue(leaveDays(days))}${v('leaveFrom') ? ` اعتباراً من ${letterValue(letterDate(v('leaveFrom')))}` : ''}`,
  };
}

// ---- permissions (LetterPermissions)
const role = () => state.user?.role;
export const canUseLetters = () => role() === 'Admin' || role() === 'Writer';
export const canEditLetter = (l) => (l.status === 'draft' && (role() === 'Admin' || l.createdBy === state.user.username)) || (l.status === 'issued' && l.direction !== 'incoming' && canUseLetters());
export const canCancelLetter = (l) => l.status === 'issued' && (role() === 'Admin' || l.issuedBy === state.user.username);

export const letterTone = (l) => (l.status === 'cancelled' ? 'surgery' : l.status === 'draft' ? 'warning' : l.direction === 'incoming' && !l.replied ? 'floor' : 'success');
export function letterStatusText(l) {
  if (l.status === 'draft') return s.documentStatus('draft');
  if (l.status === 'cancelled') return s.documentStatus('cancelled');
  if (l.direction === 'incoming') return l.replied ? s.replied : s.notReplied;
  return s.documentStatus('issued');
}
export function letterTile(l, onClick) {
  const tone = letterTone(l);
  return h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px' }, onclick: onClick },
    h('span.room-avatar', { style: { background: `var(--${tone}-tint)`, color: `var(--${tone})`, borderRadius: '50%' } }, icon(l.direction === 'incoming' ? 'move_to_inbox_outlined' : 'outbox_outlined', 20)),
    h('div', { style: { flex: 1, minWidth: 0 } },
      h('b.ellipsis', { style: { display: 'block' } }, [l.number, l.subject || '-'].filter(Boolean).join('  ·  ')),
      h('div.muted', { style: { fontSize: '12.5px' } }, [l.correspondent, l.patientName, fmtDate(l.issuedAt || l.createdAt), l.attachmentCount > 0 ? `📎 ${l.attachmentCount}` : null].filter(Boolean).join('  ·  '))),
    statusBadge(letterStatusText(l), tone, { dense: true }));
}

/** The date printed on the letter. */
export function printedDate(l) {
  const d = l.letterDate ? new Date(`${l.letterDate}T00:00`) : null;
  if (d && !isNaN(d)) return d;
  const issued = l.issuedAt ? new Date(`${String(l.issuedAt).replace(' ', 'T')}Z`) : null;
  return issued && !isNaN(issued) ? issued : new Date();
}

let settingsCache = null;
export async function loadLetterSettings(refresh = false) {
  if (settingsCache && !refresh) return settingsCache;
  try { settingsCache = await api.get('/api/settings/letters'); } catch { settingsCache = settingsCache || {}; }
  return settingsCache;
}
export const clearLetterSettings = () => { settingsCache = null; };
export function letterSettings(j = {}) {
  return {
    signatureLines: j.signatureLines || [], slogan: j.slogan || '', footerImageMime: j.footerImageMime, footerImageBase64: j.footerImageBase64,
    topLine: j.topLine ?? 'جمهورية العراق', org: j.org || '', dept: j.dept ?? 'الشؤون الإدارية / الأرشيف', contact: j.contact || '', closing: j.closing ?? CLOSING,
    headerImageMime: j.headerImageMime, headerImageBase64: j.headerImageBase64, logoImageMime: j.logoImageMime, logoImageBase64: j.logoImageBase64,
    fontSize: Math.round(j.fontSize ?? 16), plainTop: Math.round(j.plainTop ?? 45), printWriter: j.printWriter ?? true,
    stampImageMime: j.stampImageMime, stampImageBase64: j.stampImageBase64, qrDefault: j.qrDefault ?? false, lineSpacing: j.lineSpacing || 'normal', fontName: j.fontName === 'noto' ? 'noto' : 'amiri',
  };
}
export const lineHeight = (spacing) => ({ narrow: 1.45, wide: 1.9 })[spacing] || 1.65;
export const fontFamily = (name) => (name === 'noto' ? 'Noto Sans Arabic' : 'Amiri');

/** The print choices of this session (preprinted paper, QR, font size, spacing). */
export const printChoices = { preprinted: false, qr: null, fontSize: null, lineSpacing: null };

/** pickPatientForLetter: every patient, in or out, by name or number. */
export function pickPatientForLetter() {
  const list = h('div.lookup-list', { style: { maxHeight: '380px', overflow: 'auto' } });
  const q = h('input.box', { type: 'text', placeholder: s.searchPatientsHint || s.search });
  let t;
  const search = async () => {
    put(list, spinner());
    try {
      const r = await api.get('/api/patients/lookup', { q: q.value.trim() });
      put(list, r.map((p) => h('button.lookup-row', { type: 'button', onclick: () => list.closeWith(p) },
        h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', p.pName || p.pid),
          h('div.muted', { style: { fontSize: '12.5px' } }, [`${s.patientId}: ${p.pid}`, p.pAge ? s.ageYears(p.pAge) : null, p.doctorName ? s.drName(p.doctorName) : null, p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : null].filter(Boolean).join('  ·  ')),
          p.hasDocuments ? h('div', patientMarks({ ...p, unpaid: false, openCharges: 0 })) : null))));
    } catch (e) { put(list, h('div', s.couldNotLoad(e.message))); }
  };
  q.addEventListener('input', () => { clearTimeout(t); t = setTimeout(search, 250); });
  search();
  return dialog({
    title: s.choosePatient,
    content: (close) => { list.closeWith = close; return h('div', { style: { width: '480px', maxWidth: '100%', minHeight: '460px' } }, q, list); },
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) })],
  });
}
