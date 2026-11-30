// The writer's home (letters_home_screen.dart) and the licences register
// (licenses_screen.dart).
import { api } from '../api.js';
import { s } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, fab, emptyState, spinner } from '../ui.js';
import { state } from '../state.js';
import { workHome, dashTop, kpiGrid, kpi, dashTable, dashTag, linkButton, appAlert } from '../dash.js';
import { greetingTitle } from './admin_home.js';
import { LETTER_TYPES, printedDate } from '../letters.js';

export function render(el, ctx) {
  return ctx.name === 'licenses' ? licensesPage(el, ctx) : homePage(el, ctx);
}

const TYPE_ICON = { medical_report: 'medical_information_outlined', confirmation: 'verified_outlined', sick_leave: 'sick_outlined', birth: 'child_friendly_outlined' };

function homePage(el, ctx) {
  let st = null;
  let next = null;
  let recent = [];
  let loaded = false;
  const n = (v) => Math.round(Number(v) || 0);
  const registerTab = ctx.tabs?.find((t) => t.screen === 'letters');
  const openRegister = registerTab ? () => ctx.selectTab(ctx.tabs.indexOf(registerTab)) : null;
  const go = (name, params = {}) => ctx.openScreen(name, { ...params, onClose: load });
  async function load() {
    const quiet = (p) => p.catch(() => null);
    const [a, b, c] = await Promise.all([quiet(api.get('/api/letters/stats')), quiet(api.get('/api/letters/next-number')), quiet(api.get('/api/letters', { direction: 'outgoing', page: '1', pageSize: '15' }))]);
    st = a; next = b?.next ?? null; recent = c?.items || []; loaded = true;
    draw();
  }
  function draw() {
    const trend = () => {
      if (st?.lastMonth == null) return null;
      const diff = n(st.month) - n(st.lastMonth);
      if (diff === 0) return h('span', s.dashSameAsLastMonth);
      return h('span', h('span', { style: { color: diff > 0 ? 'var(--success)' : 'var(--surgery)', fontWeight: 700 } }, diff > 0 ? `▲ +${diff}` : `▼ ${diff}`), `  ${s.dashVsLastMonth}`);
    };
    const unanswered = n(st?.unanswered);
    const drafts = n(st?.drafts);
    put(el, workHome({
      summary: [
        dashTop({ title: greetingTitle(state.user.username), subtitle: `${s.letters}  ·  ${s.longDate(new Date())}`, pillLabel: next == null ? null : s.dashNextNumber, pillValue: next == null ? null : String(next) }),
        st ? kpiGrid([
          kpi({ value: n(st.today), label: s.dashLettersToday, detail: s.dashLive }),
          kpi({ value: n(st.week), label: s.dashThisWeek, detail: s.dashSinceSaturday }),
          kpi({ value: n(st.month), label: s.dashThisMonth, detail: trend() }),
          kpi({ value: n(st.all), label: s.dashArchive, detail: s.dashAllSaved }),
        ]) : null,
      ],
      actionsTitle: s.deptWork,
      groups: [{
        actions: [
          ...LETTER_TYPES.map((t) => ({ label: s.letterTypeLabel(t), icon: TYPE_ICON[t] || 'outbox_outlined', primary: t === 'free' || t === 'sick_leave', add: true, caption: st ? s.dashLettersCount(n(st.byType?.[t])) : null, onClick: () => go('letter-out', { initialType: t }) })),
          { label: s.registerIncoming, icon: 'move_to_inbox_outlined', color: 'var(--floor)', onClick: () => go('letter-in') },
          openRegister ? { label: s.dashAllLetters, icon: 'folder_open_outlined', caption: next == null ? null : `${s.dashNextNumber}: ${next}`, onClick: openRegister } : null,
        ].filter(Boolean),
      }],
      notices: [
        unanswered > 0 ? appAlert({ kind: 'warning', icon: 'mark_email_unread_outlined', text: s.dashUnanswered(unanswered), action: s.unansweredLetters, onAction: () => go('letters', { view: 'unanswered' }) }) : null,
        drafts > 0 ? appAlert({ kind: 'info', icon: 'drafts_outlined', text: s.dashDrafts(drafts), action: s.draftLetters, onAction: () => go('letters', { view: 'drafts' }) }) : null,
      ],
      listTitle: s.dashRecentLetters, listIcon: 'history_rounded', listAction: openRegister ? linkButton(s.dashAllLetters, openRegister) : null,
      list: !loaded ? spinner() : dashTable({
        columns: [s.dashNumber, s.date, s.dashKind, s.recipient], flex: [3, 3, 3, 5], empty: s.noLetters,
        rows: recent.map((l) => {
          const d = printedDate(l);
          return {
            onClick: () => go('letter', { id: l.id }),
            cells: [h('b', { style: { color: 'var(--brand-strong)' } }, l.number || '—'), `${d.getFullYear()}/${String(d.getMonth() + 1).padStart(2, '0')}/${String(d.getDate()).padStart(2, '0')}`, dashTag(s.letterTypeLabel(l.letterType)), h('span.ellipsis', { style: { fontWeight: 600 } }, l.patientName || l.correspondent || '—')],
          };
        }),
      }),
    }));
  }
  draw();
  load();
}

// ------------------------------------------------------------ licences
const licDate = (iso) => (!iso || iso.length < 10 ? '—' : `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(0, 4)}`);
const isoOf = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const dayOf = (iso) => new Date(`${iso}T00:00`);
const addDays = (d, n) => { const x = new Date(d); x.setDate(x.getDate() + n); return x; };
const diffDays = (a, b) => Math.round((dayOf(a) - dayOf(b)) / 864e5);
const lengthOf = (l) => diffDays(l.end, l.start) + 1;
const needsRenewal = (l) => l.status === 'warn' || l.status === 'bad';
const tone = (st) => ({ ok: 'success', warn: 'warning', bad: 'surgery' })[st] || 'text-muted';

function licensesPage(el, ctx) {
  let rows = null;
  let error = null;
  let filter = 'all';
  let query = '';
  let confirmDelete = null;
  const body = h('div');
  if (ctx.layer) el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.licRegister)));
  el.append(body, fab(s.licAdd, 'add_rounded', () => openForm()));
  async function load() {
    try { rows = await api.get('/api/licenses'); error = null; } catch (e) { error = e.message; }
    draw();
  }
  async function openForm(l, mode = 'new') {
    const saved = await licenseForm(l, mode);
    if (saved) { toast(saved, 'success'); load(); }
  }
  async function del(l) {
    confirmDelete = null;
    try { await api.request('DELETE', `/api/licenses/${l.id}`, { body: {} }); toast(s.licDeleted); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    load();
  }
  function draw() {
    const order = { bad: 0, warn: 1, ok: 2, done: 3 };
    const sorted = [...(rows || [])].sort((a, b) => (order[a.status] - order[b.status]) || String(a.end).localeCompare(String(b.end)));
    const counts = { ok: 0, warn: 0, bad: 0, done: 0 };
    sorted.forEach((l) => { counts[l.status] = (counts[l.status] || 0) + 1; });
    const due = sorted.filter(needsRenewal);
    const q = query.trim().toLowerCase();
    const shown = sorted.filter((l) => (filter === 'all' || l.status === filter) && (!q || [l.name, l.kind, l.ref, l.issuer, l.notes].some((v) => String(v || '').toLowerCase().includes(q))));
    const stat = (key, label, n, color) => h('button.lic-stat', { type: 'button', class: filter === key ? 'on' : '', style: { '--tone': color }, onclick: () => { filter = filter === key && key !== 'all' ? 'all' : key; draw(); } }, h('b', String(n)), h('span', label));
    const row = (l) => {
      const t = tone(l.status);
      const total = Math.max(1, diffDays(l.end, l.start));
      const passed = (lengthOf(l) - 1) - l.daysLeft;
      const pct = l.renewedBy != null ? 1 : Math.min(1, Math.max(0, passed / total));
      const asking = confirmDelete === l.id;
      return h('div.lic-row', { style: { borderColor: needsRenewal(l) ? `var(--${t})` : null, borderWidth: needsRenewal(l) ? '1.5px' : null } },
        h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '10px', alignItems: 'center' } }, h('b', { style: { fontSize: '15px' } }, l.name), l.kind ? h('span', { style: { color: 'var(--brand)', fontWeight: 600 } }, l.kind) : null,
          h('span.badge', { class: `tone-${t === 'text-muted' ? 'neutral' : t}` }, s.licStatus(l.status))),
        h('div.muted', { style: { fontSize: '12.5px' } }, [l.issued ? s.licLetterLine(l.ref || '—', licDate(l.issued)) : l.ref ? s.licLetterNo(l.ref) : null, l.issuer ? s.licIssuerLine(l.issuer) : null].filter(Boolean).join('  ·  ')),
        l.notes ? h('div.muted', { style: { fontSize: '12.5px' } }, l.notes) : null,
        h('div', { style: { color: `var(--${t})`, fontWeight: 700, fontSize: '13px', marginTop: '10px' } }, s.licLeft(l.daysLeft, l.renewedBy != null)),
        h('div.lic-bar', h('span', { style: { width: `${pct * 100}%`, background: `var(--${t})` } })),
        h('div.muted', { style: { fontSize: '12px' } }, s.licFromTo(licDate(l.start), licDate(l.end))),
        h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '6px', justifyContent: 'flex-end', marginTop: '8px' } },
          asking ? [h('span', { style: { color: 'var(--surgery)', fontSize: '13px', alignSelf: 'center' } }, s.licDeleteAsk), h('button.btn.btn-text', { type: 'button', style: { color: 'var(--surgery)' }, onclick: () => del(l) }, s.delete), button(s.cancel, { kind: 'text', onClick: () => { confirmDelete = null; draw(); } })]
            : [l.renewedBy == null ? button(s.licRenew, { kind: needsRenewal(l) ? 'tonal' : 'outlined', onClick: () => openForm(l, 'renew') }) : null, button(s.edit, { kind: 'outlined', onClick: () => openForm(l, 'edit') }), h('button.btn.btn-text', { type: 'button', style: { color: 'var(--surgery)' }, onclick: () => { confirmDelete = l.id; draw(); } }, s.delete)]));
    };
    const search = h('input', { type: 'text', placeholder: s.licSearch, value: query });
    search.addEventListener('input', () => { query = search.value; drawList(); });
    const listHost = h('div');
    const drawList = () => {
      const qq = query.trim().toLowerCase();
      const list = sorted.filter((l) => (filter === 'all' || l.status === filter) && (!qq || [l.name, l.kind, l.ref, l.issuer, l.notes].some((v) => String(v || '').toLowerCase().includes(qq))));
      put(listHost, error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : !rows ? spinner() : !rows.length ? h('div', { style: { height: '240px' } }, emptyState('event_repeat_rounded', s.licNone))
        : !list.length ? h('div.muted', { style: { padding: '24px', textAlign: 'center' } }, s.licNoMatch) : list.map(row));
    };
    put(body, h('div', { style: { maxWidth: '1000px', margin: '0 auto', padding: '16px 16px 96px', display: 'flex', flexDirection: 'column', gap: '12px' } },
      !ctx.layer ? h('div', { style: { fontSize: '22px', fontWeight: 800 } }, s.licRegister) : null,
      h('div.muted', s.licIntro),
      h('div.lic-stats', stat('all', s.licAll, sorted.length, 'var(--brand)'), stat('ok', s.licStatus('ok'), counts.ok, 'var(--success)'), stat('warn', s.licStatus('warn'), counts.warn, 'var(--warning)'), stat('bad', s.licStatus('bad'), counts.bad, 'var(--surgery)')),
      due.length ? h('div.lic-tray', h('b', { style: { color: 'var(--warning)', fontSize: '15px' } }, s.licTrayTitle(due.length)),
        due.map((l) => h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', padding: '4px 0' } },
          h('div', { style: { flex: 1 } }, h('b', l.name), l.kind ? ` · ${l.kind}` : '', ` — ${s.licLeft(l.daysLeft, false)} `, h('span.muted', { style: { fontSize: '12.5px' } }, `(${s.licEndsOn(licDate(l.end))})`)),
          button(s.licRenewNow, { small: true, onClick: () => openForm(l, 'renew') })))) : null,
      h('label.search-box', icon('search_rounded'), search),
      listHost));
    drawList();
  }
  draw();
  load();
}

async function licenseForm(l, mode) {
  const today = isoOf(new Date());
  const v = { name: l?.name || '', kind: l?.kind || '', issuer: l?.issuer || '', remind: l?.remindDays ?? 7, ref: '', notes: '', issued: null, start: null, end: null, days: '' };
  if (mode === 'renew' && l) {
    v.issued = today;
    const nextDay = addDays(dayOf(l.end), 1);
    const start = nextDay < dayOf(today) ? dayOf(today) : nextDay;
    v.start = isoOf(start);
    v.end = isoOf(addDays(start, lengthOf(l) - 1));
    v.days = String(lengthOf(l));
  } else {
    v.ref = l?.ref || ''; v.notes = l?.notes || ''; v.issued = l?.issued ?? (l ? null : today); v.start = l?.start || null; v.end = l?.end || null; v.days = l ? String(lengthOf(l)) : '';
  }
  const err = h('div', { style: { color: 'var(--surgery)', fontSize: '13px' }, hidden: true });
  const computed = h('div', { style: { padding: '10px', borderRadius: '8px', background: 'var(--brand-soft)', fontSize: '13px' } });
  const inputs = {};
  const text = (k, label, opts = {}) => { const i = h(opts.multiline ? 'textarea' : 'input', { type: 'text', placeholder: ' ', rows: 2, list: opts.list }); i.value = v[k] || ''; i.addEventListener('input', () => { v[k] = i.value; if (k === 'days') fromDays(); refresh(); }); inputs[k] = i; return h(`label.field${opts.multiline ? '.multiline' : ''}`, i, h('span.field-label', label)); };
  const date = (k, label) => { const i = h('input', { type: 'date', placeholder: ' ', value: v[k] || '' }); i.onchange = () => { v[k] = i.value || null; if (k === 'start') fromDays(); if (k === 'end' && v.start && v.end && v.end >= v.start) { v.days = String(diffDays(v.end, v.start) + 1); inputs.days.value = v.days; } refresh(); }; inputs[k] = i; return h('label.field', i, h('span.field-label', label)); };
  const fromDays = () => { const n = parseInt(String(v.days).trim(), 10); if (v.start && n > 0) { v.end = isoOf(addDays(dayOf(v.start), n - 1)); if (inputs.end) inputs.end.value = v.end; } };
  const refresh = () => {
    if (!v.start || !v.end) computed.textContent = s.licPickDates;
    else if (v.end < v.start) computed.textContent = s.licEndBeforeStart;
    else computed.textContent = s.licComputed(diffDays(v.end, v.start) + 1, licDate(isoOf(addDays(dayOf(v.end), -v.remind))));
  };
  const remind = h('select', [3, 5, 7, 10, 14, 30].map((d) => h('option', { value: d }, s.licDays(d))));
  remind.value = String(v.remind);
  remind.onchange = () => { v.remind = Number(remind.value); refresh(); };
  refresh();
  const title = ({ edit: s.licEdit, renew: s.licRenewTitle })[mode] || s.licAdd;
  return dialog({
    title,
    content: () => h('div', { style: { width: '560px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '10px', paddingTop: '6px' } },
      text('name', s.licName),
      h('div', text('kind', s.licKind, { list: 'lic-kinds' }), h('datalist', { id: 'lic-kinds' }, s.licKinds.map((k) => h('option', { value: k })))),
      h('div', { style: { display: 'flex', gap: '10px' } }, h('div', { style: { flex: 1 } }, text('ref', s.licRef)), h('div', { style: { flex: 1 } }, date('issued', s.licIssued))),
      text('issuer', s.licIssuer),
      h('div', { style: { display: 'flex', gap: '10px' } }, h('div', { style: { flex: 1 } }, date('start', s.licStart)), h('div', { style: { flex: 1 } }, text('days', s.licLengthDays))),
      h('div', { style: { display: 'flex', gap: '10px' } }, h('div', { style: { flex: 1 } }, date('end', s.licEnd)), h('label.field.field-select', { style: { flex: 1 } }, remind, h('span.field-label', s.licRemind), h('span.field-caret', icon('expand_more', 20)))),
      text('notes', s.notes, { multiline: true }), computed, err),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.save, {
      onClick: async (ev) => {
        const fail = (m) => { err.textContent = m; err.hidden = false; };
        if (!v.name.trim()) return fail(s.licNameRequired);
        if (!v.start || !v.end) return fail(s.licPickDates);
        if (v.end < v.start) return fail(s.licEndBeforeStart);
        const b = ev.currentTarget;
        b.disabled = true;
        const fields = { name: v.name.trim(), kind: v.kind.trim(), ref: v.ref.trim(), issued: v.issued || '', issuer: v.issuer.trim(), start: v.start, end: v.end, remindDays: v.remind, notes: v.notes.trim() };
        try {
          if (mode === 'edit') await api.put(`/api/licenses/${l.id}`, fields);
          else await api.post('/api/licenses', { ...fields, ...(mode === 'renew' ? { renewalOf: l.id } : {}) });
          close(mode === 'renew' ? s.licRenewedToast : s.licSaved);
        } catch (x) { fail(s.actionFailed(x.message)); b.disabled = false; }
      },
    })],
  });
}
