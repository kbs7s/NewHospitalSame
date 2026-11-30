// The operating-room schedule (or_schedule_screen.dart): a day by theatre,
// a week as a calendar or a list, booking a surgery, starting and finishing
// it, and the theatres (Admin).
import { api } from '../api.js';
import { s, isArabic, parseServerDate } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, fab, emptyState, spinner, confirmDialog } from '../ui.js';
import { state } from '../state.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { chip } from '../kit.js';
import { weekCalendar, calendarColor } from '../week_calendar.js';
import { patientsChanged } from '../patients_store.js';

const role = () => state.user.role;
const canBook = () => ['Admin', 'Reception', 'Doctor'].includes(role());
const canStart = () => ['Admin', 'Doctor'].includes(role());
const toneOf = (st) => ({ in_progress: 'surgery', done: 'success', cancelled: 'neutral' })[st] || 'brand';
const dayOf = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate());
const addDays = (d, n) => new Date(d.getFullYear(), d.getMonth(), d.getDate() + n);
const hm = (t) => `${String(t.getHours()).padStart(2, '0')}:${String(t.getMinutes()).padStart(2, '0')}`;
const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const fmtDay = (d, opts) => new Intl.DateTimeFormat(isArabic() ? 'ar' : 'en', opts).format(d);
const bookingOf = (j) => ({ ...j, start: parseServerDate(j.startAt), end: parseServerDate(j.endAt) });

export function render(el, ctx) {
  return ctx.name === 'or-booking' ? formPage(el, ctx) : schedulePage(el, ctx);
}

function bookingTile(b, { showRoom = true, onClick } = {}) {
  const tone = toneOf(b.status);
  return h('div.card.or-tile', { style: { '--tone': `var(--${tone === 'neutral' ? 'text-muted' : tone})`, cursor: onClick ? 'pointer' : null }, onclick: onClick },
    h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px' } }, h('b', { dir: 'ltr' }, `${hm(b.start)}–${hm(b.end)}`), showRoom ? h('span.muted', { style: { fontSize: '12.5px' } }, b.roomName) : null, h('span', { style: { flex: 1 } }), statusBadge(s.bookingStatus(b.status), tone, { dense: true })),
    h('b', { style: { display: 'block', marginTop: '4px' } }, b.patientName || b.pid),
    b.surgeryType ? h('div.muted', { style: { fontSize: '12.5px' } }, b.surgeryType) : null,
    h('div.muted', { style: { fontSize: '12.5px' } }, [`${s.surgeon}: ${b.surgeon}`, b.anaesthetist ? `${s.anaesthetist}: ${b.anaesthetist}` : null].filter(Boolean).join('  ·  ')));
}

function schedulePage(el, ctx) {
  let week = !!ctx.params.week;
  let weekList = false;
  const roomFilter = new Set();
  let date = dayOf(new Date());
  let rooms = [];
  let bookings = null;
  let error = null;
  const days = () => (week ? 7 : 1);
  const toolbar = h('div');
  const body = h('div', { style: { flex: 1, minHeight: 0, display: 'flex', flexDirection: 'column' } });
  const fabHost = h('div');
  if (ctx.layer) el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.orSchedule)));
  el.append(toolbar, body, fabHost);
  if (ctx.layer) Object.assign(el.style, { display: 'flex', flexDirection: 'column' });
  async function load() {
    try {
      const [r, b] = await Promise.all([api.get('/api/or/rooms'), api.all('/api/or/bookings', { from: date.toISOString(), to: addDays(date, days()).toISOString() })]);
      rooms = r; bookings = b.map(bookingOf); error = null;
    } catch (e) { error = e.message; }
    draw();
  }
  const move = (dir) => { date = addDays(date, dir * days()); bookings = null; draw(); load(); };
  const openForm = (existing) => ctx.openScreen('or-booking', { existing, date, onClose: (saved) => { if (saved) load(); } });
  async function action(b, a) {
    if (a === 'cancel' && !(await confirmDialog(s.cancelBookingQ, `${b.patientName || b.pid} · ${b.roomName} · ${hm(b.start)}`, { ok: s.yes }))) return;
    try { await api.post(`/api/or/bookings/${b.id}/${a}`, {}); if (a === 'start' || a === 'finish') patientsChanged(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    load();
  }
  function showBooking(b) {
    dialog({
      content: (close) => h('div', { style: { width: '420px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '8px' } }, bookingTile(b),
        b.status === 'scheduled' && canStart() ? button(s.startSurgery, { icon: 'play_arrow_rounded', onClick: () => { close(); action(b, 'start'); } }) : null,
        b.status === 'in_progress' && canStart() ? button(s.finishSurgery, { icon: 'check_circle_outline_rounded', onClick: () => { close(); action(b, 'finish'); } }) : null,
        b.status === 'scheduled' && canBook() ? [button(s.editBooking, { kind: 'outlined', icon: 'edit_outlined', onClick: () => { close(); openForm(b); } }),
          button(s.cancelBooking, { kind: 'text', icon: 'event_busy_outlined', onClick: () => { close(); action(b, 'cancel'); } })] : null),
    });
  }
  async function manageRooms() {
    let list = [];
    const host = h('div');
    const name = h('input', { type: 'text', placeholder: ' ' });
    const save = async (id, body) => { try { if (id) await api.put(`/api/or/rooms/${id}`, body); else await api.post('/api/or/rooms', body); await reload(); } catch (e) { toast(s.actionFailed(e.message), 'error'); } };
    const reload = async () => {
      list = await api.get('/api/or/rooms', { includeInactive: 'true' });
      put(host, list.map((r) => { const cb = h('input', { type: 'checkbox' }); cb.checked = r.active; cb.onchange = () => save(r.id, { active: cb.checked }); return h('label.switch-row', h('span', { style: { color: r.active ? null : 'var(--text-muted)' } }, r.name), h('span.switch', cb, h('span.switch-track'))); }));
    };
    await reload();
    await dialog({
      title: s.operatingRooms,
      content: () => h('div', { style: { width: '400px', maxWidth: '100%' } }, host, h('div', { style: { display: 'flex', alignItems: 'center', gap: '4px', marginTop: '8px' } },
        h('label.field', { style: { flex: 1 } }, name, h('span.field-label', s.name)),
        iconButton('add_circle_outline_rounded', { title: s.addOperatingRoom, onClick: () => { if (name.value.trim()) { save(null, { name: name.value.trim() }); name.value = ''; } } }))),
      actions: (close) => [button(s.continueLabel, { kind: 'text', onClick: () => close() })],
    });
    load();
  }
  function draw() {
    const viewNow = week ? (weekList ? 'list' : 'week') : 'day';
    const seg = h('div.segmented', [['day', s.dayView, 'view_day_outlined'], ['week', s.weekView, 'calendar_view_week_outlined'], ['list', s.listView, 'view_agenda_outlined']].map(([v, l, ic]) => h(`button.seg${viewNow === v ? '.on' : ''}`, { type: 'button', onclick: () => {
      const was = week; week = v !== 'day'; weekList = v === 'list';
      if (was !== week) { bookings = null; load(); }
      draw();
    } }, icon(ic, 18), l)));
    const dateInput = h('input.box', { type: 'date', value: ymd(date), style: { width: '150px' } });
    dateInput.onchange = () => { if (dateInput.value) { date = dayOf(new Date(`${dateInput.value}T00:00`)); bookings = null; draw(); load(); } };
    const label = week ? `${fmtDay(date, { month: '2-digit', day: '2-digit' })} → ${fmtDay(addDays(date, 6), { month: '2-digit', day: '2-digit' })}` : `${ymd(date)}  ${fmtDay(date, { weekday: 'long' })}`;
    put(toolbar, h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center', padding: '12px 16px 0' } },
      seg,
      h('span', { style: { display: 'inline-flex', alignItems: 'center', gap: '2px' } }, iconButton(isArabic() ? 'chevron_right_rounded' : 'chevron_left_rounded', { title: s.previous, onClick: () => move(-1) }), h('b', { style: { padding: '0 6px' } }, label), dateInput, iconButton(isArabic() ? 'chevron_left_rounded' : 'chevron_right_rounded', { title: s.next, onClick: () => move(1) })),
      role() === 'Admin' ? button(s.operatingRooms, { kind: 'outlined', icon: 'meeting_room_outlined', onClick: manageRooms }) : null));
    put(fabHost, canBook() && rooms.length ? fab(s.bookSurgery, 'add_rounded', () => openForm()) : null);
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (!bookings) return put(body, spinner());
    if (!rooms.length) return put(body, h('div', { style: { height: '50vh' } }, emptyState('meeting_room_outlined', s.noOperatingRooms, s.noOperatingRoomsHint)));
    if (week && !weekList) {
      const shown = bookings.filter((b) => !roomFilter.size || roomFilter.has(b.roomId));
      put(body, h('div.chips', { style: { padding: '8px 16px' } }, chip(s.filterAll, !roomFilter.size, () => { roomFilter.clear(); draw(); }),
        rooms.map((r, i) => chip(h('span', { style: { display: 'inline-flex', alignItems: 'center', gap: '6px' } }, h('span', { style: { width: '10px', height: '10px', borderRadius: '50%', background: calendarColor(i) } }), r.name), roomFilter.has(r.id), () => { if (roomFilter.has(r.id)) roomFilter.delete(r.id); else roomFilter.add(r.id); draw(); }))),
      h('div.card', { style: { margin: '0 16px 16px', overflow: 'hidden', flex: 1, minHeight: '480px', display: 'flex' } }, weekCalendar({
        start: date,
        dayLabels: Array.from({ length: 7 }, (_, i) => { const d = addDays(date, i); return `${d.getDate()} - ${fmtDay(d, { weekday: 'short' })}`; }),
        items: shown.map((b) => ({ start: b.start, end: b.end, title: b.patientName || b.pid, subtitle: [b.roomName, b.surgeryType].filter(Boolean).join(' · '), color: b.status === 'cancelled' ? 'var(--text-faint)' : calendarColor(rooms.findIndex((r) => r.id === b.roomId)), badge: s.bookingStatus(b.status), onClick: () => showBooking(b) })),
      })));
      return;
    }
    if (week) {
      const todayT = dayOf(new Date()).getTime();
      put(body, h('div', { style: { padding: '16px 16px 96px' } }, Array.from({ length: 7 }, (_, i) => {
        const d = addDays(date, i);
        const list = bookings.filter((b) => dayOf(b.start).getTime() === d.getTime()).sort((a, b) => a.start - b.start);
        return h('div', { style: { marginBottom: '12px' } }, h('b', { style: { fontSize: '13px', color: d.getTime() === todayT ? 'var(--brand)' : 'var(--text-muted)' } }, `${fmtDay(d, { weekday: 'long' })}  ${ymd(d)}  ·  ${list.length}`),
          h('div', { style: { marginTop: '6px' } }, !list.length ? h('div.faint', '—') : list.map((b) => bookingTile(b, { onClick: () => showBooking(b) }))));
      })));
      return;
    }
    const column = (room) => {
      const list = bookings.filter((b) => b.roomId === room.id).sort((a, b) => a.start - b.start);
      return sectionCard({ title: room.name, icon: 'meeting_room_outlined', children: !list.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noBookings) : list.map((b) => bookingTile(b, { showRoom: false, onClick: () => showBooking(b) })) });
    };
    const side = window.innerWidth >= 900 && rooms.length <= 4;
    put(body, h('div', { style: { padding: '16px 16px 96px', display: side ? 'grid' : 'flex', gridTemplateColumns: side ? `repeat(${rooms.length}, minmax(0, 1fr))` : null, flexDirection: side ? null : 'column', gap: '12px', alignItems: 'start' } }, rooms.map(column)));
  }
  draw();
  load();
}

function formPage(el, ctx) {
  const e = ctx.params.existing || null;
  const DURATIONS = [30, 45, 60, 90, 120, 150, 180, 240, 300, 360];
  let rooms = [];
  let doctors = [];
  let roomId = e?.roomId ?? null;
  let pid = e?.pid ?? null;
  let patientName = e?.patientName ?? null;
  let date = e ? dayOf(e.start) : ctx.params.date || dayOf(new Date());
  let time = e ? hm(e.start) : '08:00';
  let duration = e ? Math.round((e.end - e.start) / 60000) : 60;
  const f = { surgeon: e?.surgeon || '', anaesthetist: e?.anaesthetist || '', type: e?.surgeryType || '', notes: e?.notes || '' };
  let saving = false;
  let error = null;
  async function choosePatient() {
    const { pickPatient } = await import('../lab_dialogs.js');
    const p = await pickPatient();
    if (!p) return;
    pid = p.pid; patientName = p.pName;
    if (!f.type && p.surgType) f.type = p.surgType;
    if (!f.surgeon && p.doctorName) f.surgeon = p.doctorName;
    if (!f.anaesthetist && p.drAnest) f.anaesthetist = p.drAnest;
    draw();
  }
  async function save() {
    if (!pid) { error = s.choosePatientFirst; draw(); return; }
    if (roomId == null) { error = s.chooseRoomFirst; draw(); return; }
    const [hh, mm] = time.split(':').map(Number);
    const start = new Date(date.getFullYear(), date.getMonth(), date.getDate(), hh, mm);
    const end = new Date(start.getTime() + duration * 60000);
    saving = true; error = null; draw();
    const body = { roomId, pid, surgeon: f.surgeon.trim(), anaesthetist: f.anaesthetist.trim() || null, surgeryType: f.type.trim() || null, startAt: start.toISOString(), endAt: end.toISOString(), notes: f.notes.trim() || null };
    try {
      if (e) await api.put(`/api/or/bookings/${e.id}`, body); else await api.post('/api/or/bookings', body);
      ctx.close(true);
    } catch (x) { error = x.message; saving = false; draw(); }
  }
  const doctorField = (key, label, anaesthesia) => {
    const i = h('input', { type: 'text', placeholder: ' ', value: f[key] });
    i.addEventListener('input', () => { f[key] = i.value; });
    const names = doctors.filter((d) => d.type === 'both' || d.type === (anaesthesia ? 'anesthesia' : 'surgeon')).map((d) => d.name);
    if (names.length) i.setAttribute('list', `or-doc-${key}`);
    return h('label.field', i, h('span.field-label', label), names.length ? h('datalist', { id: `or-doc-${key}` }, names.map((n) => h('option', { value: n }))) : null);
  };
  function draw() {
    const durations = [...new Set([...DURATIONS, duration])].sort((a, b) => a - b);
    const roomSel = h('select', h('option', { value: '' }, ''), rooms.map((r) => h('option', { value: r.id }, r.name)));
    roomSel.value = rooms.some((r) => r.id === roomId) ? String(roomId) : '';
    roomSel.onchange = () => { roomId = roomSel.value ? Number(roomSel.value) : null; };
    const dateI = h('input', { type: 'date', value: ymd(date), placeholder: ' ' });
    dateI.onchange = () => { if (dateI.value) { date = dayOf(new Date(`${dateI.value}T00:00`)); draw(); } };
    const timeI = h('input', { type: 'time', value: time, placeholder: ' ' });
    timeI.onchange = () => { if (timeI.value) { time = timeI.value; draw(); } };
    const durSel = h('select', durations.map((d) => h('option', { value: d }, s.minutes(d))));
    durSel.value = String(duration);
    durSel.onchange = () => { duration = Number(durSel.value); draw(); };
    const [hh, mm] = time.split(':').map(Number);
    const end = new Date(date.getFullYear(), date.getMonth(), date.getDate(), hh, mm + duration);
    const text = (k, label, multiline) => { const i = h(multiline ? 'textarea' : 'input', { type: 'text', placeholder: ' ', rows: 2 }); i.value = f[k]; i.addEventListener('input', () => { f[k] = i.value; }); return h(`label.field${multiline ? '.multiline' : ''}`, i, h('span.field-label', label)); };
    put(el, h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', e ? s.editBooking : s.bookSurgery)),
      h('div', { style: { maxWidth: '640px', margin: '0 auto', padding: '20px', width: '100%', display: 'flex', flexDirection: 'column', gap: '12px' } },
        sectionCard({ title: s.patientName, icon: 'person_outline_rounded', children: h('button.lookup-row', { type: 'button', disabled: !!e, onclick: e ? null : choosePatient },
          h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', { style: { color: pid ? null : 'var(--text-muted)' } }, pid ? patientName || pid : s.choosePatient), pid ? h('div.muted', { style: { fontSize: '12.5px' } }, `${s.patientId}: ${pid}`) : null), icon('search_rounded', 20)) }),
        sectionCard({ title: s.orSchedule, icon: 'event_outlined', children: h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } },
          h('label.field.field-select', roomSel, h('span.field-label', s.operatingRoom), h('span.field-caret', icon('expand_more', 20))),
          h('div', { style: { display: 'flex', gap: '8px' } }, h('label.field', { style: { flex: 1 } }, dateI, h('span.field-label', s.date)), h('label.field', { style: { flex: 1 } }, timeI, h('span.field-label', s.startTime))),
          h('div', h('label.field.field-select', durSel, h('span.field-label', s.duration), h('span.field-caret', icon('expand_more', 20))), h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, `→ ${hm(end)}`))) }),
        sectionCard({ title: s.surgery, icon: 'medical_services_outlined', children: h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } },
          doctorField('surgeon', s.surgeon, false), doctorField('anaesthetist', s.anaesthetist, true), text('type', s.surgeryType), text('notes', s.noteOptional, true)) }),
        error ? h('div', { style: { padding: '12px', borderRadius: '12px', background: 'var(--surgery-tint)', color: 'var(--surgery)', fontWeight: 700 } }, error) : null,
        Object.assign(button(s.save, { icon: 'check_rounded', onClick: save }), { disabled: saving })));
  }
  Promise.all([api.get('/api/or/rooms').catch(() => []), api.get('/api/doctors').catch(() => [])]).then(([r, d]) => { rooms = r; doctors = d; draw(); });
  draw();
}
