// The patients screen for a TV (app/lib/screens/display_board_screen.dart):
// large type, as many rows as fit, turning pages by itself.
import { api } from '../api.js';
import { s, fmtDate, pad2 } from '../i18n.js';
import { h, icon } from '../ui.js';
import { hospitalName, logoUrl } from '../state.js';

const FLEX = { name: 5, doctor: 4, room: 3 };
const TONE = { surgery: 'surgery', waiting_room: 'warning' };

export function render(el, ctx) {
  let columns = ['name', 'room', 'doctor', 'status'];
  let patients = [];
  let pageSeconds = 15;
  let page = 0;
  let loaded = false;
  let offline = false;
  let seconds = 0;

  const cell = (p, col) => {
    switch (col) {
      case 'name': return p.name || '';
      case 'room': return p.room ? s.roomFloorShort(p.room, p.floor) : '—';
      case 'doctor': return p.doctor || '—';
      case 'status': return p.status === 'surgery' ? s.statusInSurgery : p.status === 'waiting_room' ? s.statusAwaitingRoom : s.statusOnFloor;
      case 'admitted': return fmtDate(p.admitted);
      default: return '';
    }
  };
  const header = (col) => ({ name: s.patientName, room: s.room, doctor: s.doctor, status: s.status, admitted: s.admittedOn })[col] || col;

  const load = async () => {
    try {
      const b = await api.get('/api/display/board');
      columns = (b.columns || []).map(String);
      pageSeconds = Math.min(120, Math.max(5, b.pageSeconds || 15));
      patients = b.patients || [];
      loaded = true;
      offline = false;
    } catch { offline = true; }
    draw();
  };

  function draw() {
    const scale = Math.min(2, Math.max(0.8, window.innerWidth / 1280));
    const rowHeight = 64 * scale;
    const now = new Date();
    const tpl = columns.map((c) => `minmax(0, ${FLEX[c] || 3}fr)`).join(' ');
    const logo = logoUrl();
    const top = h('div', { style: { background: 'var(--panel)', padding: `${14 * scale}px ${28 * scale}px`, display: 'flex', alignItems: 'center', gap: `${16 * scale}px` } },
      h('div.side-logo', { style: { width: `${48 * scale}px`, height: `${48 * scale}px`, background: '#fff', color: 'var(--brand)' } }, logo ? h('img', { src: logo, alt: '' }) : icon('local_hospital_rounded', 28 * scale)),
      h('b', { style: { flex: 1, color: '#fff', fontSize: `${26 * scale}px`, fontWeight: 800 } }, hospitalName()),
      h('div', { style: { textAlign: 'end' } },
        h('div', { dir: 'ltr', style: { color: '#fff', fontSize: `${34 * scale}px`, fontWeight: 800, lineHeight: 1.2 } }, `${pad2(now.getHours())}:${pad2(now.getMinutes())}`),
        h('div', { style: { color: 'var(--panel-text)', fontSize: `${16 * scale}px` } }, s.longDate(now))),
      h('button.icon-btn', { type: 'button', title: s.signOut, onclick: ctx.params.onSignOut, style: { color: 'var(--panel-text)', opacity: 0.6 } }, icon('logout_rounded', 20 * scale)));
    const titleRow = h('div', { style: { display: 'flex', alignItems: 'center', gap: '16px', padding: `${18 * scale}px ${28 * scale}px ${8 * scale}px` } },
      h('b', { style: { flex: 1, fontSize: `${22 * scale}px`, fontWeight: 800 } }, s.displayTitle),
      offline ? h('span', { style: { color: 'var(--warning)', fontSize: `${15 * scale}px`, display: 'flex', alignItems: 'center', gap: '6px' } }, icon('cloud_off_rounded', 20 * scale), s.displayOffline) : null,
      h('span', { style: { color: 'var(--text-muted)', fontSize: `${17 * scale}px`, fontWeight: 700 } }, s.displayCount(patients.length)));
    const head = h('div', { style: { margin: `0 ${28 * scale}px`, padding: `${10 * scale}px ${18 * scale}px`, background: 'var(--surface)', borderRadius: `${16 * scale}px ${16 * scale}px 0 0`, borderBottom: '1px solid var(--divider)', display: 'grid', gridTemplateColumns: tpl, gap: '8px' } },
      columns.map((c) => h('span', { style: { fontSize: `${17 * scale}px`, color: 'var(--text-muted)', fontWeight: 700 } }, header(c))));
    const area = h('div', { style: { flex: 1, margin: `0 ${28 * scale}px ${20 * scale}px`, background: 'var(--surface)', borderRadius: `0 0 ${16 * scale}px ${16 * scale}px`, position: 'relative', overflow: 'hidden' } });
    el.replaceChildren(h('div', { style: { height: '100vh', display: 'flex', flexDirection: 'column', background: 'var(--background)' } }, top, titleRow, head, area));
    if (!loaded) return area.append(h('div.spinner-wrap', h('div.spinner')));
    if (!patients.length) return area.append(h('div', { style: { display: 'flex', height: '100%', alignItems: 'center', justifyContent: 'center', color: 'var(--text-muted)', fontSize: `${24 * scale}px` } }, s.displayEmpty));
    const perPage = Math.max(1, Math.floor(area.clientHeight / rowHeight));
    const pages = Math.ceil(patients.length / perPage);
    const pg = page % pages;
    patients.slice(pg * perPage, pg * perPage + perPage).forEach((p, i) => {
      area.append(h('div', { style: { height: `${rowHeight}px`, padding: `0 ${18 * scale}px`, display: 'grid', gridTemplateColumns: tpl, gap: '8px', alignItems: 'center', borderBottom: '1px solid var(--divider)', background: i % 2 ? 'color-mix(in srgb, var(--background) 50%, transparent)' : null } },
        columns.map((col) => (col === 'status'
          ? h('span', h('span', { style: { display: 'inline-block', padding: `${5 * scale}px ${14 * scale}px`, borderRadius: '999px', background: `var(--${TONE[p.status] || 'floor'}-tint)`, color: `var(--${TONE[p.status] || 'floor'})`, fontSize: `${18 * scale}px`, fontWeight: 800 } }, cell(p, col)))
          : h('span.ellipsis', { style: { fontSize: `${24 * scale}px`, fontWeight: 600 } }, cell(p, col))))));
    });
    if (pages > 1) area.append(h('span', { style: { position: 'absolute', insetInlineEnd: `${16 * scale}px`, bottom: `${8 * scale}px`, padding: `${4 * scale}px ${12 * scale}px`, borderRadius: '999px', background: 'var(--panel)', color: '#fff', fontSize: `${15 * scale}px`, fontWeight: 700 } }, `${pg + 1} / ${pages}`));
  }

  draw();
  load();
  const refresh = setInterval(load, 30000);
  const tick = setInterval(() => {
    seconds++;
    if (seconds % pageSeconds === 0) page++;
    if (seconds % pageSeconds === 0 || seconds % 30 === 0) draw();
  }, 1000);
  return () => { clearInterval(refresh); clearInterval(tick); };
}
