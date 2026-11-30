// The cash drawer (cashier_screens.dart): my shift and closing it, the
// shifts list, one shift.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, fab, emptyState, spinner } from '../ui.js';
import { money, state } from '../state.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { parseMoney, moneyInput } from './billing.js';
import { usdText } from '../print/billing.js';
import { printShiftReport } from '../print/money.js';

const envelope = (j) => (j && j.shift ? { ...j.shift, entries: j.entries || [] } : null);

export function render(el, ctx) {
  if (ctx.name === 'shifts') return shiftsPage(el, ctx);
  if (ctx.name === 'shift') return onePage(el, ctx);
  return myShiftPage(el, ctx);
}

const figure = (label, value, color) => h('div.money-figure', h('div.muted', { style: { fontSize: '12px' } }, label), h('b', { style: { color, fontSize: '15px' } }, value));

/** ShiftView */
export function shiftView(sh) {
  const open = !sh.closedAt;
  const diff = (v, f) => (v == null ? '-' : v > 0 ? `+${f(v)}` : f(v));
  const diffColor = (v) => (v == null || v === 0 ? null : v < 0 ? 'var(--surgery)' : 'var(--warning)');
  return h('div', { style: { maxWidth: '860px', margin: '0 auto', padding: '20px 20px 96px', width: '100%' } },
    h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
      h('b', { style: { fontSize: '18px', fontWeight: 800 } }, s.shiftNo(sh.id)),
      statusBadge(open ? s.shiftOpen : s.shiftClosed, open ? 'success' : 'neutral'),
      h('span.muted', `${s.cashier}: ${sh.username}`)),
    h('div.muted', { style: { fontSize: '12.5px' } }, `${s.openedAt}: ${fmtDateTime(sh.openedAt)}${sh.closedAt ? `  ·  ${s.closedAt}: ${fmtDateTime(sh.closedAt)}` : ''}`),
    h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', margin: '12px 0' } },
      figure(`${s.expected} · IQD`, money(sh.expectedIqd)), figure(`${s.expected} · USD`, usdText(sh.expectedUsdCents)),
      open ? null : [
        figure(`${s.counted} · IQD`, sh.countedIqd == null ? '-' : money(sh.countedIqd)), figure(`${s.counted} · USD`, sh.countedUsdCents == null ? '-' : usdText(sh.countedUsdCents)),
        figure(`${s.difference} · IQD`, diff(sh.differenceIqd, money), diffColor(sh.differenceIqd)), figure(`${s.difference} · USD`, diff(sh.differenceUsdCents, usdText), diffColor(sh.differenceUsdCents))]),
    sectionCard({
      title: s.entryKind('payment'), icon: 'receipt_long_outlined',
      children: !(sh.entries || []).length ? h('div.faint', { style: { fontSize: '13px' } }, s.noEntries) : sh.entries.map((e) => h('div', { style: { display: 'flex', gap: '12px', alignItems: 'center', padding: '6px 0' } },
        icon(e.amount < 0 ? 'north_east_rounded' : 'south_west_rounded', 22, e.amount < 0 ? 'var(--surgery)' : 'var(--success)'),
        h('div', h('b', e.currency === 'USD' ? `${usdText(e.amountCur)}  (${money(e.amount)})` : money(e.amount)),
          h('div.muted', { style: { fontSize: '12.5px' } }, [s.entryKind(e.kind), e.ref, s.paymentMethod(e.method), fmtDateTime(e.at).slice(-5)].filter(Boolean).join('  ·  '))))),
    }));
}

const head = (ctx, title, actions) => h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title), h('div.head-actions', actions));

function myShiftPage(el, ctx) {
  let sh;
  let error = null;
  let working = false;
  const actions = h('span');
  const body = h('div', spinner());
  const fabHost = h('div');
  el.append(head(ctx, s.myShift, actions), body, fabHost);
  async function load() {
    try { sh = envelope(await api.get('/api/money/shifts/current')); error = null; } catch (e) { error = e.message; }
    draw();
  }
  async function close() {
    const iqd = h('input', { type: 'text', inputMode: 'numeric', placeholder: ' ', value: String(sh.expectedIqd) });
    const usd = h('input', { type: 'text', inputMode: 'decimal', placeholder: ' ', value: moneyInput(sh.expectedUsdCents, 2) });
    const note = h('input', { type: 'text', placeholder: ' ' });
    const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
    const ok = await dialog({
      title: s.closeShift,
      content: () => h('div', { style: { width: '400px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '14px' } },
        h('div', s.closeShiftBody),
        h('b.muted', `${s.expected}: ${money(sh.expectedIqd)}  ·  ${usdText(sh.expectedUsdCents)}`),
        h('label.field.has-suffix', iqd, h('span.field-label', s.countedIqd), h('span.field-suffix', 'IQD')),
        h('label.field.has-suffix', usd, h('span.field-label', s.countedUsd), h('span.field-suffix', 'USD')),
        h('label.field', note, h('span.field-label', s.noteOptional)), err),
      actions: (done) => [button(s.cancel, { kind: 'text', onClick: () => done(false) }), button(s.closeShift, {
        onClick: () => { if (parseMoney(iqd.value, 0) == null || parseMoney(usd.value, 2) == null) { err.textContent = s.invalidAmount; err.hidden = false; } else done(true); },
      })],
    });
    if (!ok) return;
    working = true;
    draw();
    try {
      const closed = envelope(await api.post('/api/money/shifts/close', { countedIqd: parseMoney(iqd.value, 0), countedUsd: parseMoney(usd.value, 2) / 100, ...(note.value.trim() ? { note: note.value.trim() } : {}) }));
      if (closed) printShiftReport(closed);
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    working = false;
    load();
  }
  function draw() {
    put(actions, sh ? iconButton('print_outlined', { title: s.printShiftReport, onClick: () => printShiftReport(sh) }) : null);
    put(fabHost, sh && !working ? fab(s.closeShift, 'lock_clock_outlined', close) : null);
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (sh === undefined || working) return put(body, spinner());
    if (!sh) return put(body, h('div', { style: { height: '60vh' } }, emptyState('point_of_sale_outlined', s.myShift, s.noOpenShift)));
    put(body, shiftView(sh));
  }
  load();
}

function shiftsPage(el, ctx) {
  let list = null;
  let error = null;
  const isAdmin = state.user.role === 'Admin';
  const body = h('div', { style: { maxWidth: '860px', margin: '0 auto', padding: '16px', width: '100%' } }, spinner());
  el.append(head(ctx, isAdmin ? s.cashShifts : s.myShift), body);
  (async () => {
    try { list = await api.get('/api/money/shifts'); } catch (e) { error = e.message; }
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (!list.length) return put(body, h('div', { style: { height: '60vh' } }, emptyState('point_of_sale_outlined', s.cashShifts, s.noOpenShift)));
    put(body, list.map((x) => {
      const open = !x.closedAt;
      return h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px' }, onclick: () => ctx.openScreen('shift', { id: x.id }) },
        icon('point_of_sale_outlined', 24, open ? 'var(--success)' : 'var(--text-muted)'),
        h('div', { style: { flex: 1, minWidth: 0 } }, h('b', `${s.shiftNo(x.id)}  ·  ${x.username}`),
          h('div.muted', { style: { fontSize: '12.5px' } }, [fmtDateTime(x.openedAt), open ? s.shiftOpen : s.shiftClosed, `${s.expected} ${money(x.expectedIqd)}`, x.differenceIqd ? `${s.difference} ${money(x.differenceIqd)}` : null].filter(Boolean).join('  ·  '))));
    }));
  })();
}

function onePage(el, ctx) {
  const actions = h('span');
  const body = h('div', spinner());
  el.append(head(ctx, s.shiftNo(ctx.params.id), actions), body);
  api.get(`/api/money/shifts/${ctx.params.id}`).then((j) => {
    const sh = envelope(j);
    put(actions, iconButton('print_outlined', { title: s.printShiftReport, onClick: () => printShiftReport(sh) }));
    put(body, shiftView(sh));
  }).catch((e) => put(body, h('div.empty', s.couldNotLoad(e.message))));
}
