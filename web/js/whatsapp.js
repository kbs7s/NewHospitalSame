// The WhatsApp message about a new patient (whatsapp_send_dialog.dart,
// whatsapp_service.dart): pick who to tell; WhatsApp opens with the text.
import { api } from './api.js';
import { s } from './i18n.js';
import { h, icon, button, dialog, toast } from './ui.js';
import { hospitalName } from './state.js';

export function newPatientMessage(p) {
  const or = (v) => (v ? v : '-');
  return [`${hospitalName()} — ${s.waNewAdmission}`, `${or(p.pName)} - ${or(p.pAge)}`, `${s.doctor}: ${or(p.doctorName)}`, `${s.surgeryType}: ${or(p.surgType)}`,
    p.type ? `${s.patientType}: ${s.typeLabel(p.type)}` : null, `${s.patientId}: ${p.pid}`].filter(Boolean).join('\n');
}

export async function whatsappSendDialog(p) {
  const message = newPatientMessage(p);
  let recipients = [];
  try { recipients = await api.get('/api/whatsapp/recipients'); } catch { recipients = []; }
  if (!recipients.length) { toast(s.noWhatsappRecipients); return; }
  await dialog({
    title: h('span', { style: { display: 'inline-flex', alignItems: 'center', gap: '8px' } }, icon('chat_rounded', 28, 'var(--success)'), s.sendWhatsapp),
    content: (close) => h('div', { style: { width: '420px', maxWidth: '100%' } },
      h('div', { style: { padding: '12px', borderRadius: '12px', background: 'var(--success-tint)', whiteSpace: 'pre-line', lineHeight: 1.5 } }, message),
      h('div.muted', { style: { fontWeight: 700, fontSize: '12.5px', margin: '12px 0 4px' } }, s.chooseRecipient),
      recipients.map((r) => h('button.lookup-row', {
        type: 'button',
        onclick: async () => {
          close();
          const clean = String(r.phoneNumber).replace(/[^0-9]/g, '');
          window.open(`https://wa.me/${clean}?text=${encodeURIComponent(message)}`, '_blank', 'noopener');
          try { await api.post('/api/whatsapp/log', { pid: p.pid, recipientNumber: clean, message }); } catch { /* the log is best effort */ }
        },
      }, h('span.room-avatar', { style: { background: 'var(--success-tint)', color: 'var(--success)', borderRadius: '50%' } }, icon('person_rounded', 20)),
      h('div', { style: { flex: 1, textAlign: 'start' } }, h('div', r.label), h('div.muted', { dir: 'ltr', style: { fontSize: '12.5px', textAlign: 'start' } }, r.phoneNumber)),
      icon('send_rounded', 20, 'var(--success)')))),
    actions: (close) => [button(s.skip, { kind: 'text', onClick: () => close() })],
  });
}
