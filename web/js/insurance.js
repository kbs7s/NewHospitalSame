// Health insurance (models/insurance.dart, insurance_screens.dart): numbers
// in Arabic digits, the directorate / patient split, the WhatsApp text, the
// case tile, the totals bar and the receipt (printed and previewed).
import { h } from './ui.js';
import { s } from './i18n.js';
import { state, logoUrl } from './state.js';
import { statusBadge } from './screens/patient_detail.js';
import * as H from './print/house.js';
import { page, printPages } from './print/engine.js';

export const UPLOADED = 'تم الرفع';
export const APPROVED = 'تم الموافقة';
export const CANCELLED = 'ملغاة';
export const STATUSES = [UPLOADED, APPROVED, CANCELLED];
export const PAPER_PRESETS = [['150x100', 150, 100], ['a5p', 148, 210], ['a5l', 210, 148], ['a4', 210, 297]];
export const paperOf = (w, hh) => PAPER_PRESETS.find(([, pw, ph]) => Math.abs(pw - w) < 0.5 && Math.abs(ph - hh) < 0.5)?.[0] || 'custom';
export const DEFAULT_WA = 'مرحباً {المريض}\nتم تسجيلك في الضمان الصحي - {المستشفى}\n\nقيد ضمان رقم: {القيد}\nالرقم الصحي: {الرقم_الصحي}\nاسم الطبيب: {الطبيب}\nالعملية: {العملية}\nالمبلغ الكلي: {الكلي}\nالمديرية: {المديرية}\nالمريض يدفع: {المريض_يدفع}\nالمختبر + التخطيط: {المختبر}\n\nالتاريخ: {التاريخ}';
export const WA_PLACEHOLDERS = ['{المريض}', '{القيد}', '{الرقم_الصحي}', '{الطبيب}', '{العملية}', '{الكلي}', '{المديرية}', '{المريض_يدفع}', '{المختبر}', '{التاريخ}', '{المستشفى}'];

export function insDigits(v) {
  let out = '';
  for (const ch of String(v ?? '')) {
    const r = ch.codePointAt(0);
    if (r >= 0x660 && r <= 0x669) out += String.fromCharCode(0x30 + r - 0x660);
    else if (r >= 0x6f0 && r <= 0x6f9) out += String.fromCharCode(0x30 + r - 0x6f0);
    else if (r === 0x66b) out += '.';
    else out += ch;
  }
  return out;
}
export function insNum(v) {
  if (typeof v === 'number') return Number.isFinite(v) ? v : 0;
  const m = insDigits(v).replace(/,/g, '').trim().match(/^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?/);
  const x = m ? Number(m[0]) : NaN;
  return Number.isFinite(x) ? x : 0;
}
const jsRound = (x) => Math.floor(x + 0.5);
export function insShares(total, pct) {
  const dir = jsRound(((total * pct) / 100) * 100) / 100;
  return { dir, patient: jsRound(total - dir) };
}
export function insMoney(v) {
  if (v == null || !Number.isFinite(Number(v))) return '';
  const r = jsRound(Number(v) * 100) / 100;
  const whole = Math.trunc(Math.abs(r));
  const str = String(whole).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const cents = Math.round((Math.abs(r) - whole) * 100);
  const frac = cents === 0 ? '' : `.${String(cents).padStart(2, '0')}`.replace(/0$/, '');
  return `${r < 0 ? '-' : ''}${str}${frac}`;
}
export function insDate(day) {
  if (!day || String(day).length < 10) return '';
  const p = String(day).slice(0, 10).split('-');
  return p.length === 3 ? `${p[2]}/${p[1]}/${p[0]}` : day;
}
export const today = () => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
export const addDays = (day, n) => { const d = new Date(`${day}T00:00`); d.setDate(d.getDate() + n); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };

export function insSettings(j = {}) {
  return {
    hospital: String(j.hospital ?? ''), receiptTitle: String(j.receiptTitle || 'وصل تسجيل - الضمان الصحي'),
    dirPct: Number(j.dirPct ?? 85), paperW: Number(j.paperW ?? 150), paperH: Number(j.paperH ?? 100),
    fontSize: Number(j.fontSize ?? 12), copies: Math.round(j.copies ?? 1), waTemplate: String(j.waTemplate ?? DEFAULT_WA),
  };
}
export const hospitalFor = (st) => (st.hospital.trim() ? st.hospital : (state.branding.nameAr || state.branding.nameEn || ''));

export function waPhone(raw) {
  let d = insDigits(raw).replace(/\D/g, '');
  if (d.startsWith('00')) d = d.slice(2);
  if (d.startsWith('964')) d = d.slice(3);
  if (d.startsWith('0')) d = d.slice(1);
  return /^7\d{9}$/.test(d) ? `964${d}` : null;
}
export function waText(template, c, hospital) {
  const map = {
    المريض: c.name, القيد: c.number ? String(c.number) : '', الرقم_الصحي: c.healthNo, الطبيب: c.doctor, العملية: c.operation,
    الكلي: insMoney(c.total), المديرية: insMoney(c.dirShare), المريض_يدفع: insMoney(c.patientShare), المختبر: insMoney(c.labFee), التاريخ: insDate(c.date), المستشفى: hospital,
  };
  return template.replace(/\{([^}]+)\}/g, (m, k) => (k in map ? map[k] ?? '' : m));
}

export const statusTone = (st) => (st === APPROVED ? 'success' : st === CANCELLED ? 'surgery' : 'warning');
export const statusTag = (st) => statusBadge(st, statusTone(st), { dense: true });

export function caseTile(k, onClick) {
  return h('button.ins-tile', { type: 'button', onclick: onClick },
    h('span.ins-num', String(k.number), k.needsReview ? h('span', { style: { color: 'var(--surgery)' } }, ' ●') : null),
    h('div', { style: { flex: 1, minWidth: 0, textAlign: 'start' } },
      h('div.ellipsis', { style: { fontWeight: 700 } }, k.name),
      h('div.muted.ellipsis', { style: { fontSize: '12.5px' } }, [insDate(k.date), k.doctor, k.operation].filter(Boolean).join(' · '))),
    h('div', { style: { textAlign: 'end' } }, h('b', insMoney(k.total)), h('div.muted', { style: { fontSize: '12px' } }, insMoney(k.patientShare))),
    statusTag(k.status));
}

export function totalsBar(t = {}) {
  const tile = (label, value) => h('div.money-figure', h('div.muted', { style: { fontSize: '12px' } }, label), h('b', { style: { fontSize: '15px' } }, value));
  return h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px' } },
    tile(s.insCount, String(t.count || 0)), tile(s.insTotal, insMoney(t.total || 0)), tile(s.insDirectorate, insMoney(t.dirShare || 0)),
    tile(s.insPatientsPay, insMoney(t.patientShare || 0)), tile(s.insLab, insMoney(t.labFee || 0)), tile(s.insCancelledCount, String(t.cancelled || 0)));
}

/** buildInsReceiptDocument: one page of the receipt (the preview and the print). */
export function receiptPage(c, st, user, printedAt = new Date()) {
  const k = Math.min(1.4, Math.max(0.55, (st.paperW - 10) / 140));
  const f = st.fontSize * k;
  const narrow = st.paperW < 110;
  const two = (v) => String(v).padStart(2, '0');
  const printed = `${two(printedAt.getDate())}/${two(printedAt.getMonth() + 1)}/${printedAt.getFullYear()} ${two(printedAt.getHours())}:${two(printedAt.getMinutes())}`;
  const accent = H.CLINICAL;
  const hs = { base: f * 0.9, small: f * 0.75, title: f * 1.25, badge: f * 0.85, rule: 1.4, pad: 1 };
  const pct = c.dirPct == null ? '' : ` (${insMoney(c.dirPct)}%)`;
  const money = (key, v, strong) => h('div', { style: { flex: 1, margin: '0 2pt', padding: `${f * 0.35}pt 0`, textAlign: 'center', background: strong ? 'transparent' : H.SURFACE, border: `${strong ? 1.1 : 0.7}pt solid ${strong ? accent : H.LINE}`, borderRadius: '4pt' } },
    h('div', { style: { fontSize: `${f * 0.72}pt`, color: H.SUB } }, key), h('div', { style: { fontSize: `${f * 1.1}pt`, fontWeight: 700, color: strong ? accent : H.INK } }, v));
  const content = h('div', { style: { flex: 1, minHeight: 0, overflow: 'hidden' } }, h('div.ins-fit',
    H.header({ hospital: hospitalFor(st), logo: logoUrl(), badge: st.receiptTitle, refs: [c.number ? String(c.number) : null, insDate(c.date)], accent, s: hs }),
    H.card([['قيد ضمان رقم', c.number ? String(c.number) : ''], ['التاريخ', insDate(c.date)], ['الرقم الصحي', c.healthNo], ['رقم الهاتف', c.phone], ['اسم المريض', c.name], ['اسم المؤمن له', c.insured], ['اسم الطبيب', c.doctor], ['الحالة', c.status], ['العملية', c.operation], c.notes ? ['ملاحظات', c.notes] : null].filter(Boolean), hs, { cols: narrow ? 1 : 2 }),
    h('div', { style: { display: 'flex' } }, money('المبلغ الكلي', insMoney(c.total)), money(`المديرية${pct}`, insMoney(c.dirShare)), money('المريض يدفع', insMoney(c.patientShare), true)),
    h('div', { style: { display: 'flex', alignItems: 'flex-end', gap: '6pt', marginTop: `${f * 0.4}pt` } },
      h('span', { style: { fontSize: `${f * 0.85}pt`, color: H.SUB } }, 'المختبر + التخطيط'),
      h('span', { style: { flex: 1, borderBottom: `0.8pt dashed ${H.LINE}`, height: `${f * 0.7}pt` } }),
      h('b', { style: { fontSize: `${f}pt` } }, insMoney(c.labFee)))));
  return page({
    size: [st.paperW, st.paperH], margin: 5, rtl: true,
    children: h('div', { style: { display: 'flex', flexDirection: 'column', height: '100%' } }, content,
      h('div', { style: { paddingTop: '2pt', borderTop: `0.7pt solid ${H.LINE_SOFT}`, display: 'flex', justifyContent: 'space-between', fontSize: `${f * 0.68}pt`, color: H.MUTED } },
        H.refLine(['طُبع:', printed], { fontSize: `${f * 0.68}pt`, color: H.MUTED }), h('span', `المستخدم: ${user}`))),
  });
}

/** Shrinks the receipt's content to its paper, as the PDF's FittedBox does. */
export function fitReceipt(pageEl) {
  requestAnimationFrame(() => {
    const fit = pageEl.querySelector('.ins-fit');
    if (!fit) return;
    const box = fit.parentElement;
    const scale = Math.min(1, box.clientHeight / (fit.scrollHeight || 1));
    if (scale < 1) { fit.style.transformOrigin = 'top center'; fit.style.transform = `scale(${scale})`; }
  });
}

export function printReceipt(c, st, user) {
  const pages = Array.from({ length: Math.min(5, Math.max(1, st.copies)) }, () => receiptPage(c, st, user));
  printPages(pages, { size: [st.paperW, st.paperH], title: `daman-${c.number}` });
}

