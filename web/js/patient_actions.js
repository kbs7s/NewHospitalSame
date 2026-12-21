// Finish surgery, discharge, assign a room.
import { api } from './api.js';
import { s } from './i18n.js';
import { h, icon, button, dialog, field, toast } from './ui.js';
import { money } from './state.js';
import { perms } from './perms.js';

const nameOf = (p) => p.pName || s.thisPatient;
const fail = (e) => toast(s.actionFailed(e.message || String(e)), 'error');

function askDialog({ ic, tone, title, body, ok }) {
  return dialog({
    title: null,
    content: () => h('div.alert-dialog', icon(ic, 32, `var(--${tone})`), h('h2.dialog-title', title), h('p.dialog-text', body)),
    actions: (close) => [
      button(s.cancel, { kind: 'text', onClick: () => close(false) }),
      h(`button.btn.btn-solid-${tone}`, { type: 'button', onclick: () => close(true) }, ok),
    ],
  });
}

export async function finishSurgery(p) {
  if (!(await askDialog({ ic: 'check_circle_outline_rounded', tone: 'surgery', title: s.finishSurgeryQ, body: s.finishSurgeryBody(nameOf(p)), ok: s.finishSurgery }))) return false;
  try { await api.post(`/api/patients/${p.pid}/finish-surgery`); return true; } catch (e) { fail(e); return false; }
}

export async function discharge(p) {
  if (!(await askDialog({ ic: 'home_rounded', tone: 'success', title: s.dischargeQ, body: s.dischargeBody(nameOf(p)), ok: s.discharge }))) return false;
  try {
    await api.post(`/api/patients/${p.pid}/discharge`);
    return true;
  } catch (e) {
    if (e.code === 'discharge_blocked') return dischargeBlocked(p);
    fail(e);
    return false;
  }
}

async function dischargeBlocked(p) {
  const admin = perms.isAdmin();
  let owed = '';
  try { const a = await api.get(`/api/money/patients/${p.pid}/account`); owed = money(a.net || 0); } catch { /* ignore */ }
  const reason = field(s.reason);
  const go = await dialog({
    content: () => h('div.alert-dialog', icon('account_balance_wallet_outlined', 32, 'var(--surgery)'), h('h2.dialog-title', s.dischargeBlockedTitle),
      h('p.dialog-text', s.dischargeBlockedBody(owed)),
      admin ? [h('p.dialog-text', { style: { marginTop: '12px' } }, s.dischargeAdminCanAllow), reason] : null),
    actions: (close) => [
      button(admin ? s.cancel : s.ok, { kind: 'text', onClick: () => close(false) }),
      admin ? button(s.dischargeAnyway, { onClick: () => { if (!reason.input.value.trim()) { reason.classList.add('error'); toast(s.reasonRequired, 'warning'); } else close(true); } }) : null,
    ],
  });
  if (!go) return false;
  try { await api.post(`/api/patients/${p.pid}/discharge`, { approvalReason: reason.input.value.trim() }); return true; } catch (e) { fail(e); return false; }
}

export async function assignRoom(p) {
  const room = field(s.roomNumber, { value: p.roomNumber || '' });
  const floor = field(s.floor, { value: p.floor || '' });
  const chips = h('div', h('div.spinner-wrap', { style: { padding: '12px' } }, h('div.spinner')));
  let saveBtn;
  const sync = () => {
    saveBtn.disabled = !room.input.value.trim() && !floor.input.value.trim();
    chips.querySelectorAll('.chip').forEach((c) => c.classList.toggle('on', c.dataset.room === room.input.value && c.dataset.floor === floor.input.value));
  };
  room.input.addEventListener('input', sync);
  floor.input.addEventListener('input', sync);
  let roomList = null;
  api.get('/api/rooms').then((rooms) => {
    roomList = rooms;
    const free = rooms.filter((r) => r.available > 0 || (r.roomNumber === p.roomNumber && r.floor === p.floor));
    chips.replaceChildren(free.length ? h('div',
      h('div.filter-title', s.roomsWithFreeBeds),
      h('div.chips', { style: { marginBottom: '16px' } }, free.map((r) => h('button.chip', {
        type: 'button', dataset: { room: r.roomNumber, floor: r.floor },
        onclick: () => { room.input.value = r.roomNumber; floor.input.value = r.floor; sync(); },
      }, s.roomChip(r.roomNumber, r.floor, r.available))))) : '');
    sync();
  }).catch(() => chips.replaceChildren());
  const result = await dialog({
    title: s.assignRoomTitle,
    content: () => h('div', h('b', { style: { display: 'block', marginBottom: '12px' } }, p.pName || s.unnamedPatient), chips, h('div.field-row', room, floor)),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), (saveBtn = button(s.save, { onClick: () => close([room.input.value.trim(), floor.input.value.trim()]) }))],
    onOpen: sync,
  });
  if (!result) return false;
  // 1.36.0: a warning (not a block) for a full or unknown room; staff
  // can still go ahead, e.g. an extra bed in an emergency.
  const [rn, fl] = result;
  const moving = rn !== (p.roomNumber || '') || fl !== (p.floor || '');
  if (moving && rn && Array.isArray(roomList) && roomList.length) {
    const match = roomList.find((r) => r.roomNumber === rn && (!fl || r.floor === fl));
    const warn = !match ? s.roomUnknownBody(rn) : match.available <= 0 ? s.roomFullBody(rn, match.occupied, match.bedCount) : null;
    if (warn && !(await askDialog({ ic: 'warning_amber_rounded', tone: 'surgery', title: match ? s.roomFullQ : s.roomUnknownQ, body: warn, ok: s.assignAnyway }))) return false;
  }
  try { await api.post(`/api/patients/${p.pid}/assign-floor`, { roomNumber: result[0], floor: result[1] }); return true; } catch (e) { fail(e); return false; }
}
