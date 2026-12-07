// The WhatsApp message about a new patient (whatsapp_send_dialog.dart,
// whatsapp_service.dart): pick who to tell; WhatsApp opens with the text.
import { api } from './api.js';
import { s, isArabic } from './i18n.js';
import { h, icon, button, dialog, toast } from './ui.js';
import { hospitalName } from './state.js';

export function newPatientMessage(p) {
  const or = (v) => (v ? v : '-');
  return [`${hospitalName()} — ${s.waNewAdmission}`, `${or(p.pName)} - ${or(p.pAge)}`, `${s.doctor}: ${or(p.doctorName)}`, `${s.surgeryType}: ${or(p.surgType)}`,
    p.type ? `${s.patientType}: ${s.typeLabel(p.type)}` : null, `${s.patientId}: ${p.pid}`].filter(Boolean).join('\n');
}

const sameName = (a, b) => String(a || '').trim().toLowerCase() === String(b || '').trim().toLowerCase();

/** 1.32.0: the patient's own doctor, if Admin gave them a WhatsApp number. */
async function patientDoctor(p) {
  if (!p.doctorName) return null;
  try {
    const list = await api.get('/api/doctors');
    return list.find((d) => d.whatsapp && sameName(d.name, p.doctorName)) || null;
  } catch { return null; }
}

function send(p, number, message) {
  const clean = String(number).replace(/[^0-9]/g, '');
  window.open(`https://wa.me/${clean}?text=${encodeURIComponent(message)}`, '_blank', 'noopener');
  api.post('/api/whatsapp/log', { pid: p.pid, recipientNumber: clean, message }).catch(() => { /* the log is best effort */ });
}

export async function whatsappSendDialog(p) {
  const message = newPatientMessage(p);
  let recipients = [];
  const [doctor] = await Promise.all([
    patientDoctor(p),
    api.get('/api/whatsapp/recipients').then((r) => { recipients = r; }).catch(() => { recipients = []; }),
  ]);
  if (!recipients.length && !doctor) { toast(s.noWhatsappRecipients); return; }
  const ar = isArabic();
  const rowBtn = (close, label, number, accent) => h('button.lookup-row', {
    type: 'button',
    style: accent ? { border: '1.5px solid var(--success)', borderRadius: '12px', background: 'var(--success-tint)' } : null,
    onclick: () => { close(); send(p, number, message); },
  }, h('span.room-avatar', { style: { background: 'var(--success-tint)', color: 'var(--success)', borderRadius: '50%' } }, icon(accent ? 'medical_information_outlined' : 'person_rounded', 20)),
  h('div', { style: { flex: 1, textAlign: 'start' } }, h('div', { style: { fontWeight: accent ? 700 : null } }, label), h('div.muted', { dir: 'ltr', style: { fontSize: '12.5px', textAlign: 'start' } }, number)),
  icon('send_rounded', 20, 'var(--success)'));
  await dialog({
    title: h('span', { style: { display: 'inline-flex', alignItems: 'center', gap: '8px' } }, icon('chat_rounded', 28, 'var(--success)'), s.sendWhatsapp),
    content: (close) => h('div', { style: { width: '420px', maxWidth: '100%' } },
      h('div', { style: { padding: '12px', borderRadius: '12px', background: 'var(--success-tint)', whiteSpace: 'pre-line', lineHeight: 1.5 } }, message),
      doctor ? [
        h('div.muted', { style: { fontWeight: 700, fontSize: '12.5px', margin: '12px 0 4px' } }, ar ? 'طبيب المريض' : "The patient's doctor"),
        rowBtn(close, (ar ? 'د. ' : 'Dr ') + doctor.name, '+' + doctor.whatsapp, true),
      ] : (p.doctorName ? h('div.muted', { style: { fontSize: '12px', marginTop: '10px' } },
        ar ? `لا يوجد رقم واتساب للطبيب ${p.doctorName}. أضفه من أدوات المدير ← الأطباء.` : `Dr ${p.doctorName} has no WhatsApp number. Add it in Admin tools → Doctors.`) : null),
      recipients.length ? h('div.muted', { style: { fontWeight: 700, fontSize: '12.5px', margin: '12px 0 4px' } }, doctor ? (ar ? 'أو أشخاص آخرون' : 'Or others') : s.chooseRecipient) : null,
      recipients.map((r) => rowBtn(close, r.label, r.phoneNumber, false))),
    actions: (close) => [button(s.skip, { kind: 'text', onClick: () => close() })],
  });
}
