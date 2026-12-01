// Architectural Bed & Room Matrix (Rooms Department Screen):
// Full-width hospital occupancy summary, floor filter bar, and visual bed-slot cards.
import { api } from '../api.js';
import { s, isArabic } from '../i18n.js';
import { h, icon, iconButton, button, dialog, field, toast, emptyState, spinner } from '../ui.js';
import { money, state } from '../state.js';
import { statusBadge } from './patient_detail.js';

const tr = (en, ar) => (isArabic() ? ar : en);

export async function render(el, ctx) {
  let rooms = null;
  let floorFilter = 'all';
  const body = h('div');
  const standalone = !!ctx.close;
  if (standalone) {
    el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.manageRooms)));
  }
  el.append(body);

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

  function roomTile(r) {
    const full = r.active && r.available <= 0;
    const tone = !r.active ? 'var(--text-faint)' : full ? 'var(--surgery)' : r.occupied > 0 ? 'var(--floor)' : 'var(--success)';
    const slots = Math.min(r.bedCount || 1, 8);
    const filled = Math.min(r.occupied || 0, slots);

    return h(`div.card.room-tile${!r.active ? '.inactive' : ''}`,
      h('div.room-tile-head',
        h('div.room-tile-title',
          h('span.room-tile-ic', { style: { '--rt-tone': tone } }, icon('meeting_room_outlined', 19)),
          h('div',
            h('b', s.roomTitle(r.roomNumber)),
            h('div.muted', { style: { fontSize: '12px' } }, s.floorTitle(r.floor)))),
        h('div.room-tile-acts',
          full ? statusBadge(s.full, 'surgery', { dense: true }) : !r.active ? statusBadge(s.hidden, 'neutral', { dense: true }) : statusBadge(tr(`${r.available} open`, `${r.available} شاغر`), 'success', { dense: true }),
          iconButton('edit_outlined', { title: s.edit, size: 18, onClick: () => editor(r) }),
          iconButton(r.active ? 'visibility_off_outlined' : 'visibility_outlined', { title: r.active ? s.hideFromList : s.showInList, size: 18, onClick: () => toggle(r) }))),
      h('div.bed-slots', { 'aria-label': s.bedsOccupied(r.occupied, r.bedCount) },
        Array.from({ length: slots }, (_, i) => h(`span.bed-slot${i < filled ? '.used' : ''}`, { style: i < filled ? { '--rt-tone': tone } : null }))),
      h('div.room-tile-foot',
        h('span.num', s.bedsOccupied(r.occupied, r.bedCount)),
        r.dailyRate != null ? h('span.num.muted', s.perNight(money(r.dailyRate))) : h('span.muted', '—')));
  }

  function draw() {
    if (rooms == null) return body.replaceChildren(spinner());
    if (!rooms.length) return body.replaceChildren(emptyState('meeting_room_outlined', s.noRooms, s.noRoomsHint));

    const floors = [...new Set(rooms.map((r) => String(r.floor)))].sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));
    const active = rooms.filter((r) => r.active);
    const totalBeds = active.reduce((n, r) => n + r.bedCount, 0);
    const usedBeds = active.reduce((n, r) => n + r.occupied, 0);
    const openBeds = Math.max(0, totalBeds - usedBeds);
    const pct = totalBeds ? Math.round((usedBeds / totalBeds) * 100) : 0;

    const shown = floorFilter === 'all' ? rooms : rooms.filter((r) => String(r.floor) === floorFilter);
    const byFloor = new Map();
    for (const r of shown) {
      if (!byFloor.has(r.floor)) byFloor.set(r.floor, []);
      byFloor.get(r.floor).push(r);
    }

    const kpis = h('div.dept-kpi-row', { style: { '--kpi-cols': '4' } },
      h('div.card.dept-kpi-card',
        h('div.kpi-label', tr('Occupancy rate', 'نسبة الإشغال')),
        h('div.kpi-value', `${pct}%`),
        h('div.flow-bar', { style: { marginTop: '4px' } }, h('span', { style: { width: `${pct}%`, background: pct > 85 ? 'var(--surgery)' : 'var(--floor)' } }))),
      h('div.card.dept-kpi-card',
        h('div.kpi-label', tr('Beds occupied', 'الأسرّة المشغولة')),
        h('div.kpi-value', { style: { color: 'var(--floor)' } }, String(usedBeds)),
        h('div.kpi-sub', s.bedsInUse(usedBeds, totalBeds))),
      h('div.card.dept-kpi-card',
        h('div.kpi-label', tr('Available beds', 'الأسرّة الشاغرة')),
        h('div.kpi-value', { style: { color: 'var(--success)' } }, String(openBeds)),
        h('div.kpi-sub', tr('Ready for admission', 'جاهزة لاستقبال المرضى'))),
      h('div.card.dept-kpi-card',
        h('div.kpi-label', tr('Active rooms', 'الغرف الفعّالة')),
        h('div.kpi-value', String(active.length)),
        h('div.kpi-sub', tr(`${floors.length} hospital floors`, `${floors.length} طوابق في المستشفى`))));

    const filterBar = h('div.card.board-controls',
      h('div.segmented',
        h(`button.seg${floorFilter === 'all' ? '.on' : ''}`, { type: 'button', onclick: () => { floorFilter = 'all'; draw(); } }, tr('All floors', 'كل الطوابق')),
        floors.map((f) => h(`button.seg${floorFilter === f ? '.on' : ''}`, { type: 'button', onclick: () => { floorFilter = f; draw(); } }, s.floorTitle(f)))),
      button(s.addRoom, { kind: 'primary', small: true, icon: 'add_rounded', onClick: () => editor() }));

    body.replaceChildren(h('div.dept-shell', { style: { paddingBottom: '96px' } },
      kpis,
      filterBar,
      [...byFloor.entries()].map(([floor, list]) => h('section.board-floor-sec',
        h('div.board-floor-head',
          icon('layers_outlined', 17, 'var(--floor)'),
          h('b', s.floorTitle(floor)),
          h('span.muted', `· ${list.length} ${tr('rooms', 'غرفة')}`)),
        h('div.room-matrix', list.map(roomTile))))));
  }

  draw();
  await load();
}
