// Rooms and beds (app/lib/screens/admin_rooms_screen.dart).
import { api } from '../api.js';
import { s } from '../i18n.js';
import { h, icon, iconButton, button, dialog, field, toast, fab, emptyState, spinner } from '../ui.js';
import { money, state } from '../state.js';
import { statusBadge } from './patient_detail.js';

export async function render(el, ctx) {
  let rooms = null;
  const body = h('div');
  const standalone = !!ctx.close;
  el.append(
    standalone ? h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.manageRooms)) : null,
    body,
    fab(s.addRoom, 'add_rounded', () => editor()));

  const load = async () => {
    try {
      rooms = await api.get('/api/rooms', { includeInactive: 'true' });
    } catch (e) {
      toast(s.couldNotLoad(e.message), 'error');
      rooms = rooms || [];
    }
    draw();
  };

  async function editor(existing) {
    const room = field(s.roomNumber, { value: existing?.roomNumber || '' });
    const floor = field(s.floor, { value: existing?.floor || '' });
    const beds = field(s.bedCount, { value: String(existing?.bedCount ?? 1), type: 'number' });
    const rate = field(`${s.dailyRate} (${state.branding.currency || 'IQD'})`, { value: existing?.dailyRate == null ? '' : String(existing.dailyRate) });
    const ok = await dialog({
      title: existing ? s.editRoomTitle : s.addRoom,
      content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px', paddingTop: '8px' } },
        h('div.pair', room, floor), beds, rate, h('div.muted', { style: { fontSize: '12px', marginTop: '-6px' } }, s.dailyRateHint)),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
    });
    if (!ok) return;
    if (!room.input.value.trim() || !floor.input.value.trim()) return toast(s.roomAndFloorRequired, 'warning');
    const parsed = parseInt(beds.input.value.trim(), 10) || 1;
    const bedCount = Math.min(99, Math.max(1, parsed));
    const rateText = rate.input.value.trim().replace(/,/g, '');
    const dailyRate = rateText === '' ? null : Number(rateText);
    if (rateText !== '' && (!Number.isInteger(dailyRate) || dailyRate < 0)) return toast(s.invalidAmount, 'warning');
    try {
      if (!existing) {
        await api.post('/api/rooms', { roomNumber: room.input.value.trim(), floor: floor.input.value.trim(), bedCount, ...(dailyRate != null ? { dailyRate } : {}) });
      } else {
        const b = { roomNumber: room.input.value.trim(), floor: floor.input.value.trim(), bedCount };
        // A changed rate is sent; an emptied one stops charging for the room.
        if (dailyRate !== existing.dailyRate) b.dailyRate = dailyRate;
        await api.put(`/api/rooms/${existing.id}`, b);
      }
      load();
    } catch (e) {
      toast(s.couldNotSave(e.message), 'error');
    }
  }

  async function toggle(r) {
    try {
      await api.put(`/api/rooms/${r.id}`, { active: !r.active });
      load();
    } catch (e) {
      toast(s.actionFailed(e.message), 'error');
    }
  }

  function card(r) {
    const full = r.active && r.available <= 0;
    const tone = !r.active ? 'var(--text-faint)' : full ? 'var(--surgery)' : 'var(--floor)';
    const ratio = r.bedCount ? Math.min(1, Math.max(0, r.occupied / r.bedCount)) : 0;
    return h('div.card.room-card',
      h('div.room-row',
        h('span.room-avatar', { style: { background: `color-mix(in srgb, ${tone} 14%, var(--surface))`, color: tone } }, icon('meeting_room_outlined')),
        h('div', { style: { flex: 1, minWidth: 0 } },
          h('b', { style: { fontWeight: 800, color: r.active ? 'var(--text)' : 'var(--text-faint)', textDecoration: r.active ? null : 'line-through' } }, s.roomTitle(r.roomNumber)),
          h('div.muted', { style: { fontSize: '12.5px' } }, [s.bedsOccupied(r.occupied, r.bedCount), r.dailyRate != null ? s.perNight(money(r.dailyRate)) : null].filter(Boolean).join('  ·  '))),
        full ? statusBadge(s.full, 'surgery', { dense: true }) : null,
        !r.active ? statusBadge(s.hidden, 'neutral', { dense: true }) : null,
        iconButton('edit_outlined', { title: s.edit, size: 20, onClick: () => editor(r) }),
        iconButton(r.active ? 'visibility_off_outlined' : 'visibility_outlined', { title: r.active ? s.hideFromList : s.showInList, size: 20, onClick: () => toggle(r) })),
      h('div.room-bar', h('span', { style: { width: `${ratio * 100}%`, background: tone } })));
  }

  function draw() {
    if (rooms == null) return body.replaceChildren(spinner());
    if (!rooms.length) return body.replaceChildren(emptyState('meeting_room_outlined', s.noRooms, s.noRoomsHint));
    const byFloor = new Map();
    for (const r of rooms) {
      if (!byFloor.has(r.floor)) byFloor.set(r.floor, []);
      byFloor.get(r.floor).push(r);
    }
    const active = rooms.filter((r) => r.active);
    const total = active.reduce((n, r) => n + r.bedCount, 0);
    const used = active.reduce((n, r) => n + r.occupied, 0);
    body.replaceChildren(h('div.narrow-page',
      h('div.card.card-pad', { style: { display: 'flex', alignItems: 'center', gap: '12px' } }, icon('bed_rounded', 24, 'var(--floor)'), h('b', { style: { fontWeight: 800 } }, s.bedsInUse(used, total))),
      [...byFloor.entries()].map(([floor, list]) => [h('div.group-title', { style: { margin: '16px 6px 6px' } }, s.floorTitle(floor)), list.map(card)])));
  }

  draw();
  await load();
}
