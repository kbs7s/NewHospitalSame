// A patient's record (app/lib/screens/patient_detail_screen.dart): who and
// the current state, the role's actions, the day's work (tasks, lab,
// imaging, blood, documents, money, insurance), personal and medical
// details, the timeline with the movement history, the consents.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, icon, iconButton, button, spinner, confirmDialog, toast } from '../ui.js';
import { money, can, state } from '../state.js';
import { patientStatus } from '../patient_status.js';
import { perms } from '../perms.js';
import { finishSurgery, assignRoom, discharge } from '../patient_actions.js';

export function sectionCard({ title, icon: ic, children, trailing, accent }) {
  const color = accent || 'var(--brand)';
  return h('div.card.section-card',
    h('div.section-head', h('span.section-bar', { style: { background: color } }), ic ? icon(ic, 19, color) : null, h('b', title), trailing || null),
    h('div.dash-card-rule'),
    children);
}

export function infoRow(label, value, { numeric, color } = {}) {
  if (value == null || String(value).trim() === '') return null;
  return h('div.info-row', h('span', label), h(`b${numeric ? '.num' : ''}`, { style: color ? { color } : null }, String(value)));
}

export function statusBadge(label, tone, { ic, dot, solid, dense } = {}) {
  return h(`span.badge.tone-${solid ? tone + '-solid' : tone}${dense ? '.dense' : ''}`, dot ? h('span.dot', { style: { background: 'currentColor' } }) : ic ? icon(ic, dense ? 12 : 14) : null, label);
}

export function patientMarks(p) {
  return [
    p.unpaid || p.openCharges > 0 ? statusBadge(p.balanceDue > 0 ? `${s.owesChip} · ${money(p.balanceDue)}` : s.owesChip, 'unpaid', { ic: 'receipt_long_rounded', solid: true, dense: true }) : null,
    p.hasDocuments ? statusBadge(s.hasDocumentsMark, 'brand', { ic: 'description_outlined', dense: true }) : null,
  ];
}

const moveIcon = (a) => ({ Registered: 'person_add_alt_1_rounded', 'Room assigned': 'bed_rounded', 'Surgery finished': 'check_circle_rounded', Discharged: 'home_rounded', Removed: 'remove_circle_rounded' })[a] || 'circle_outlined';

export async function render(el, ctx) {
  const pid = ctx.params.pid;
  let p = null;
  let moves = null;
  let working = false;

  const head = h('div.sheet-head',
    iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close(true) }),
    h('h1', s.patientRecord),
    h('div.head-actions'));
  const body = h('div.record-page', spinner());
  el.append(head, body);

  async function load() {
    try {
      p = await api.get(`/api/patients/${encodeURIComponent(pid)}`);
      draw();
    } catch (e) {
      body.replaceChildren(h('div.empty', { style: { color: 'var(--surgery)' } }, e.message));
    }
    try { moves = await api.get(`/api/patients/${encodeURIComponent(pid)}/movements`); } catch { moves = []; }
    if (p) draw();
  }

  const run = async (fn) => {
    working = true;
    const changed = await fn();
    working = false;
    if (changed) await load();
  };

  function draw() {
    const st = patientStatus(p);
    const hasRoom = !!(p.roomNumber || p.floor);

    // The bar's buttons: WhatsApp, print, edit, remove.
    const actionsBar = head.querySelector('.head-actions');
    actionsBar.replaceChildren(
      iconButton('chat_outlined', { title: s.sendWhatsapp, onClick: () => import('../whatsapp.js').then((m) => m.whatsappSendDialog(p)) }),
      iconButton('print_outlined', { title: s.printOrPdf, onClick: (e) => printMenu(e.currentTarget) }),
      perms.canEditPatient() ? iconButton('edit_outlined', { title: s.edit, onClick: () => ctx.openScreen('patient-form', { existing: p, onClose: load }) }) : null,
      perms.isAdmin() ? iconButton('delete_outline_rounded', { title: s.remove, onClick: remove }) : null);

    const header = h('div.card.record-head',
      h('span.avatar.record-avatar', { style: { background: `var(--${st.tone}-tint)`, color: `var(--${st.tone})` } }, initials(p.pName)),
      h('div', { style: { flex: 1, minWidth: 0 } },
        h('div.record-name', p.pName || s.unnamedPatient),
        h('div.record-sub', [`${s.patientId}: ${p.pid}`, p.pAge ? s.ageYears(p.pAge) : null, p.pSex ? s.sexLabel(p.pSex) : null, p.doctorName ? s.drName(p.doctorName) : null].filter(Boolean).join('  ·  ')),
        h('div.badges',
          statusBadge(st.label, st.tone, { dot: true }),
          hasRoom ? statusBadge(s.roomFloorShort(p.roomNumber || '-', p.floor), 'floor', { ic: 'meeting_room_outlined' }) : null,
          p.type ? statusBadge(s.typeLabel(p.type), 'brand', { ic: 'badge_outlined' }) : null,
          p.insCase ? statusBadge(s.insCaseLine(p.insCase.number), 'brand', { ic: 'health_and_safety_outlined' }) : null,
          p.cath?.contrastAllergy ? statusBadge(s.cathContrastAllergy, 'surgery', { ic: 'warning_amber_rounded' }) : null,
          p.bloodGroup ? statusBadge(`${s.bloodGroup}: ${p.bloodGroup}`, 'surgery', { ic: 'bloodtype_outlined' }) : null,
          (p.alerts || '').split(',').map((a) => a.trim()).filter(Boolean).map((a) => statusBadge(s.alertLabel(a), 'surgery', { ic: 'warning_amber_rounded' })),
          patientMarks(p))));

    const actionButtons = [
      !p.discharged && p.inSurgery && perms.isDoctor() ? button(s.finishSurgery, { kind: 'danger', icon: 'check_circle_outline_rounded', onClick: () => run(() => finishSurgery(p)) }) : null,
      !p.discharged && perms.canAssignRooms() ? h('button.btn.btn-line-floor', { type: 'button', onclick: () => run(() => assignRoom(p)) }, icon(hasRoom ? 'edit_location_alt_outlined' : 'bed_outlined', 19), h('span', hasRoom ? s.editRoom : s.assignRoom)) : null,
      !p.discharged && perms.canChargeRequest() ? button(s.chargeRequest, { kind: 'outlined', icon: 'request_quote_outlined', onClick: () => import('../charges.js').then((m) => m.chargeRequestDialog(p)).then((ok) => { if (ok) load(); }) }) : null,
      !p.discharged && perms.isNurse() ? h('button.btn.btn-line-success', { type: 'button', onclick: () => run(() => discharge(p)) }, icon('home_outlined', 19), h('span', s.dischargePatient)) : null,
    ].filter(Boolean);

    const personal = sectionCard({
      title: s.personalDetails, icon: 'person_outline_rounded',
      children: [infoRow(s.phone, p.phone), infoRow(s.motherName, p.momName), infoRow(s.address, p.location), infoRow(s.occupation, p.pWork), infoRow(s.registeredBy, p.enteredByUser)],
    });
    const medical = sectionCard({
      title: s.medicalDetails, icon: 'medical_services_outlined',
      children: [
        infoRow(s.doctor, p.doctorName), infoRow(s.anesthesiaDoctor, p.drAnest), infoRow(s.surgeryType, p.surgType), infoRow(s.patientCondition, p.conditionDescription),
        p.notes ? [h('div.muted', { style: { marginTop: '8px', fontSize: '13.5px' } }, s.notes), h('div', { style: { marginTop: '4px', whiteSpace: 'pre-wrap' } }, p.notes)] : null,
      ],
    });
    const timeline = sectionCard({
      title: s.timeline, icon: 'schedule_rounded',
      children: [
        infoRow(s.registeredAt, fmtDateTime(p.timeIn)), infoRow(s.surgeryStart, fmtDateTime(p.timeInSurgery)), infoRow(s.surgeryEnd, fmtDateTime(p.timeOutSurgery)),
        infoRow(s.floorEntryTime, fmtDateTime(p.floorEntryTime)), infoRow(s.dischargedOn, fmtDateTime(p.timeOut)),
        h('div.history-title', s.history),
        moves == null ? h('div.spinner-wrap', { style: { padding: '12px' } }, h('div.spinner')) : !moves.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noHistory)
          : h('div.tl', moves.map((m, i) => h(`div.tl-row${i === moves.length - 1 ? '.last' : ''}`,
            h('div.tl-rail', h('span.tl-dot', icon(moveIcon(m.action), 16)), h('span.tl-line')),
            h('div.tl-text', h('b', s.movementLabel(m.action || '')), m.details ? h('div.muted', { style: { fontSize: '12.5px' } }, m.details) : null,
              h('div.faint', { style: { fontSize: '11.5px' } }, [fmtDateTime(m.timestamp), m.username ? s.byUser(m.username) : null].filter(Boolean).join('  ·  ')))))),
      ],
    });
    const consents = [
      p.consentSurgeryText ? consentTile(s.surgeryConsentTitle, p.consentSurgeryText) : null,
      p.consentFamilyText ? consentTile(s.familyConsentTitle, p.consentFamilyText) : null,
    ].filter(Boolean);

    const cath = p.cath;
    const work = [
      cath ? sectionCard({
        title: s.cathDetails, icon: 'monitor_heart_outlined',
        children: [[s.cathProcedure, s.cathProcedureLabel(cath.procedure)], [s.cathCardiologist, cath.cardiologist], [s.cathReferrer, cath.referrer], [s.cathWeight, cath.weight],
          [s.cathCreatinine, cath.creatinine], [s.cathContrastAllergy, cath.contrastAllergy ? s.yes : s.no], [s.cathNotes, cath.notes]]
          .filter(([, v]) => v).map(([l, v]) => h('div.info-row.wide', h('span', l), h('b', v))),
      }) : null,
      perms.canSeeTasks() && can('tasks') ? section('tasks') : null,
      perms.canSeeLab() && can('lab') ? section('lab') : null,
      perms.canSeeImaging() && can('imaging') ? section('imaging') : null,
      perms.canSeeBlood() && can('blood_bank') ? section('blood') : null,
      perms.canSeeDocuments() && can('documents') ? section('documents') : null,
      ['Admin', 'Billing', 'Reception'].includes(roleNow()) ? section('stay-account') : null,
      ['Admin', 'Billing'].includes(roleNow()) ? section('invoices') : null,
      perms.canSeeInsurance() && (roleNow() !== 'Insurance' || can('insurance')) ? section('insurance') : null,
    ].filter(Boolean);

    const info = [personal, medical, timeline, ...consents];
    const wideLayout = window.innerWidth >= 1200;
    body.replaceChildren(h('div.record-inner',
      header,
      actionButtons.length ? h('div.record-actions', actionButtons) : null,
      wideLayout
        ? h('div.record-cols', h('div.record-work', work), h('div.record-info', info))
        : h('div.record-one', work, info)));
  }

  // The day's work sections come from their own modules as they are built.
  function section(kind) {
    const slot = h('div.section-slot');
    import('./patient_sections.js').then((m) => m.renderSection(kind, slot, p, { reload: load, openScreen: ctx.openScreen })).catch(() => {});
    return slot;
  }

  function printMenu(anchor) {
    const items = [['print', s.printFullForm], ['pdf', s.saveSharePdf], ['wristband', s.printWristband]];
    const menu = h('div.menu', items.map(([k, label]) => h('button.menu-item', { type: 'button', onclick: async () => {
      menu.remove();
      try {
        const m = await import('../print/patient_record.js');
        if (k === 'wristband') m.printWristband(p); else m.printRecord(p, { save: k === 'pdf' });
      } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    } }, label)));
    const r = anchor.getBoundingClientRect();
    Object.assign(menu.style, { top: r.bottom + 4 + 'px', left: Math.max(8, Math.min(r.left, window.innerWidth - 240)) + 'px' });
    document.body.append(menu);
    setTimeout(() => document.addEventListener('click', function off(e) { if (!menu.contains(e.target)) { menu.remove(); document.removeEventListener('click', off); } }), 0);
  }

  async function remove() {
    if (!(await confirmDialog(s.removePatientQ, s.removePatientBody, { ok: s.remove, danger: true }))) return;
    try { await api.del(`/api/patients/${p.pid}`); ctx.close(true); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }

  await load();
  const timer = setInterval(() => { if (!document.hidden && !working) load(); }, 10000);
  return () => clearInterval(timer);
}

const roleNow = () => state.user?.role;

function initials(name) {
  const parts = String(name || '').trim().split(/\s+/).filter(Boolean);
  if (!parts.length) return '?';
  const first = (x) => Array.from(x)[0];
  return (parts.length === 1 ? first(parts[0]) : first(parts[0]) + first(parts[parts.length - 1])).toUpperCase();
}

function consentTile(title, text) {
  const d = h('details.card.consent');
  d.append(h('summary', icon('description_outlined', 22, 'var(--brand)'), h('b', title), icon('expand_more_rounded', 22)), h('div.consent-text', { dir: 'rtl' }, text));
  return d;
}
