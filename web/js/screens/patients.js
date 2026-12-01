// Patients Directory — Editorial Clinical Workspace:
// Unified control bar, segmented stay filter, Table / Card Grid view switcher,
// structured filter dialog, live polling, CSV export & print list.
import { api } from '../api.js';
import { s, isArabic } from '../i18n.js';
import { h, icon, button, dialog, toast, emptyState, spinner } from '../ui.js';
import { money } from '../state.js';
import { patientStatus, awaitingSurgery, avatar, roomText } from '../patient_status.js';
import { patientCard, cardGrid } from '../patient_card.js';
import { downloadCsv } from '../csv.js';

const PAGE = 50;
const FLEX = [5, 2, 3, 3, 2, 3, 2];
const tr = (en, ar) => (isArabic() ? ar : en);

export async function render(el, ctx) {
  const inpatientsOnly = !!ctx.params.inpatientsOnly;
  const f = { stay: 'active', surgery: 'all', room: 'all', sex: 'all', doctor: 'all', type: 'all', sort: 'newest' };
  let q = '';
  let view = 'table';
  let results = { items: [], total: 0, hasMore: false };
  let loading = true;
  let error = null;
  let doctors = [];
  let request = 0;
  let debounce;

  const extraCount = () => ['surgery', 'room', 'sex', 'doctor', 'type'].filter((k) => f[k] !== 'all').length + (f.sort !== 'newest' ? 1 : 0);
  const fetchPage = (offset, limit) => api.page('/api/patients/search', { q: q.trim() || null, ...f }, offset, limit);

  async function reload(keep = false) {
    const id = ++request;
    const want = keep ? Math.min(Math.max(results.items.length, PAGE), 1000) : PAGE;
    if (!keep) { loading = true; draw(); }
    try {
      const page = await fetchPage(0, want);
      if (id !== request) return;
      results = page;
      error = null;
    } catch (e) {
      if (id !== request) return;
      error = e.message;
    }
    loading = false;
    draw();
  }

  async function loadMore() {
    try {
      const next = await fetchPage(results.items.length, PAGE);
      results = { items: results.items.concat(next.items), total: next.total, hasMore: next.hasMore };
      draw();
    } catch (e) { toast(e.message, 'error'); }
  }

  const open = (p) => ctx.openScreen('patient', { pid: p.pid, onClose: () => reload(true) });

  // ---- Control Bar ----
  const search = h('input', { type: 'text', placeholder: s.searchPatientsHint, 'aria-label': s.searchPatientsHint });
  search.addEventListener('input', () => {
    q = search.value;
    clearTimeout(debounce);
    debounce = setTimeout(() => reload(), 300);
  });

  const filterBadge = h('span.filter-count', { hidden: true });
  const filterBtn = h('button.btn.btn-outlined.btn-sm.pt-tool-btn', {
    type: 'button',
    title: s.filters,
    onclick: openFilters,
  }, icon('tune_rounded', 17), h('span', s.filters), filterBadge);

  const exportBtn = h('button.btn.btn-outlined.btn-sm.pt-tool-btn', {
    type: 'button',
    title: s.exportOrPrint,
    onclick: (e) => exportMenu(e.currentTarget),
  }, icon('ios_share_rounded', 17), h('span', tr('Export', 'تصدير')));

  const staySegEl = h('div.segmented');
  const viewSegEl = h('div.segmented');
  const countEl = h('span.pt-count-meta');
  const listEl = h('div.patients-list');

  const controls = h('div.card.board-controls.pt-controls',
    h('div.pt-controls-row',
      h('label.search-box.pt-search', icon('search_rounded', 18), search),
      h('div.pt-controls-acts', filterBtn, exportBtn)),
    h('div.pt-controls-row.pt-controls-sub',
      staySegEl,
      h('div.board-controls-end',
        countEl,
        viewSegEl)));

  el.append(h('div.dept-shell.patients-shell', controls, listEl));

  function draw() {
    const stayBtn = (value, label) => h(`button.seg${f.stay === value ? '.on' : ''}`, {
      type: 'button',
      onclick: () => { f.stay = value; reload(); },
    }, label);
    staySegEl.replaceChildren(
      stayBtn('active', s.inHospitalNow),
      ...(inpatientsOnly ? [] : [stayBtn('discharged', s.statusDischarged), stayBtn('all', s.filterAll)]));

    viewSegEl.replaceChildren(
      h(`button.seg${view === 'table' ? '.on' : ''}`, {
        type: 'button',
        title: tr('Table view', 'عرض جدول'),
        onclick: () => { view = 'table'; draw(); },
      }, icon('table_rows_outlined', 16), tr('Table', 'جدول')),
      h(`button.seg${view === 'cards' ? '.on' : ''}`, {
        type: 'button',
        title: tr('Card grid view', 'عرض بطاقات'),
        onclick: () => { view = 'cards'; draw(); },
      }, icon('dashboard_outlined', 16), tr('Cards', 'بطاقات')));

    countEl.textContent = s.resultsCount(results.total);
    const n = extraCount();
    filterBadge.textContent = n || '';
    filterBadge.hidden = !n;

    const list = results.items;
    if (loading && !list.length) return listEl.replaceChildren(spinner());
    if (error && !list.length) return listEl.replaceChildren(h('div.card', h('div.empty', { style: { color: 'var(--surgery)' } }, error)));
    if (!list.length) return listEl.replaceChildren(h('div.card', emptyState('search_off_rounded', s.noPatientsMatch, n ? s.tryResetFilters : null)));

    const footer = h('div.load-more-row',
      h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(list.length, results.total)),
      results.hasMore ? button(s.loadMore, { kind: 'outlined', icon: 'expand_more_rounded', onClick: loadMore, small: true }) : null);

    if (view === 'cards') {
      return listEl.replaceChildren(
        cardGrid(list.map((p) => patientCard(p, {
          onClick: () => open(p),
          extra: ctx.params.mode === 'round' ? roundBadge(p) : null,
        }))),
        footer);
    }

    const tpl = FLEX.map((x) => `minmax(0, ${x}fr)`).join(' ') + ' 20px';
    const head = h('div.pt-row.pt-head', { style: { gridTemplateColumns: tpl } },
      [s.patientName, `${s.age} · ${s.sex}`, s.doctor, s.surgeryType, s.room, s.status, s.balanceDue].map((t) => h('span', t)), h('span'));
    const rows = list.map((p) => {
      const st = patientStatus(p);
      const extra = ctx.params.mode === 'round' ? roundBadge(p) : null;
      return h('div.pt-row.click', { style: { gridTemplateColumns: tpl }, onclick: () => open(p) },
        h('div.name-cell', avatar(p.pName || p.pid),
          h('div', { style: { minWidth: 0 } },
            h('b.ellipsis', p.pName || '—'),
            awaitingSurgery(p) ? h('span.await-line', icon('schedule_rounded', 12), s.statusAwaitingSurgery) : null,
            h('small.ellipsis', p.pid), extra)),
        h('span.ellipsis', [p.pAge ? s.ageYears(p.pAge) : null, p.pSex ? s.sexLabel(p.pSex) : null].filter(Boolean).join(' · ')),
        h('span.ellipsis', p.doctorName || '—'),
        h('span.ellipsis', p.surgType || '—'),
        h('span.ellipsis', roomText(p)),
        h('span', h(`span.badge.tone-${st.tone}`, icon(st.icon, 13), st.label)),
        p.balanceDue > 0 ? h('span.ellipsis.num', { style: { color: 'var(--surgery)', fontWeight: 700, fontSize: '13px' } }, money(p.balanceDue)) : h('span.muted', '—'),
        icon('chevron_right_rounded', 20, 'var(--text-faint)'));
    });
    listEl.replaceChildren(h('div.card.pt-table', head, h('div.pt-body', rows)), footer);
  }

  function roundBadge(p) {
    const r = p.round;
    if (!r) return null;
    return r.examined ? h('span.badge.tone-success', icon('check_rounded', 12), s.roundExamined || '✓') : null;
  }

  async function openFilters() {
    const before = JSON.stringify(f);
    const group = (title, options, key) => h('div.filter-group',
      h('div.filter-title', title),
      h('div.chips', options.map(([v, label]) => {
        const b = h(`button.chip${f[key] === v ? '.on' : ''}`, { type: 'button' }, label);
        b.onclick = () => { f[key] = v; b.parentElement.querySelectorAll('.chip').forEach((x) => x.classList.toggle('on', x === b)); };
        return b;
      })));
    const body = () => h('div',
      group(s.surgery, [['all', s.filterAll], ['inSurgery', s.statusInSurgery], ['finished', s.surgeryFinished]], 'surgery'),
      group(s.room, [['all', s.filterAll], ['assigned', s.roomAssigned], ['unassigned', s.statusAwaitingRoom]], 'room'),
      group(s.sex, [['all', s.filterAll], ['M', s.male], ['F', s.female]], 'sex'),
      group(s.patientType, [['all', s.filterAll], ['Regular', s.typeLabel('Regular')], ['Insurance', s.typeLabel('Insurance')], ['Catheterization', s.typeLabel('Catheterization')]], 'type'),
      doctors.length ? group(s.doctor, [['all', s.filterAll], ...doctors.map((n) => [n, n])], 'doctor') : null,
      group(s.sortBy, [['newest', s.sortNewest], ['oldest', s.sortOldest], ['nameAsc', s.sortNameAsc], ['nameDesc', s.sortNameDesc]], 'sort'));
    let content;
    await dialog({
      title: s.filters,
      content: () => (content = h('div', body())),
      actions: (close) => [
        button(s.reset, { kind: 'text', onClick: () => { Object.assign(f, { surgery: 'all', room: 'all', sex: 'all', doctor: 'all', type: 'all', sort: 'newest' }); content.replaceChildren(body()); } }),
        button(s.showResults, { onClick: () => close(true) }),
      ],
    });
    if (JSON.stringify(f) !== before) reload();
  }

  function exportMenu(anchor) {
    const menu = h('div.menu',
      h('button.menu-item', { type: 'button', onclick: () => { menu.remove(); exportCsv(); } }, s.exportCsv(results.total)),
      h('button.menu-item', { type: 'button', onclick: () => { menu.remove(); printList(); } }, s.printList(results.total)));
    const r = anchor.getBoundingClientRect();
    Object.assign(menu.style, { top: r.bottom + 4 + 'px', [document.dir === 'rtl' ? 'left' : 'right']: (document.dir === 'rtl' ? r.left : window.innerWidth - r.right) + 'px' });
    document.body.append(menu);
    setTimeout(() => document.addEventListener('click', function off(e) { if (!menu.contains(e.target)) { menu.remove(); document.removeEventListener('click', off); } }), 0);
  }

  async function allRows() {
    if (results.items.length >= results.total) return results.items;
    toast(s.gettingWholeList || '…', 'info');
    return api.all('/api/patients/search', { q: q.trim() || null, ...f });
  }

  async function exportCsv() {
    try {
      const list = await allRows();
      const headers = [s.patientId, s.name, s.age, s.sex, s.phone, s.motherName, s.doctor, s.anesthesiaDoctor, s.surgeryType, s.patientType, s.room, s.floor, s.statusInSurgery, s.statusDischarged, s.registeredOn];
      const rows = list.map((p) => [p.pid, p.pName, p.pAge, p.pSex ? s.sexLabel(p.pSex) : '', p.phone, p.momName, p.doctorName, p.drAnest, p.surgType, p.type ? s.typeLabel(p.type) : '', p.roomNumber, p.floor, p.inSurgery ? s.yes : s.no, p.discharged ? s.yes : s.no, p.dt]);
      const stamp = new Date().toISOString().split('.')[0].replace(/:/g, '-');
      downloadCsv(`patients_${stamp}`, headers, rows);
      toast(s.csvSaved(`patients_${stamp}.csv`), 'success');
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }

  async function printList() {
    try {
      const list = await allRows();
      const { printPatientList } = await import('../print/patient_list.js');
      printPatientList(list);
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }

  reload();
  api.get('/api/patients/doctor-names').then((d) => { doctors = d || []; }).catch(() => {});
  const timer = setInterval(() => { if (!document.hidden) reload(true); }, 10000);
  return () => clearInterval(timer);
}
