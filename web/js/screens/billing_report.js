// The billing report (billing_report_screen.dart) and the billing log.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, iconButton, button, emptyState, spinner } from '../ui.js';
import { money } from '../state.js';
import { sectionCard, infoRow } from './patient_detail.js';
import { chip } from '../kit.js';

export function render(el, ctx) {
  return ctx.name === 'billing-log' ? logPage(el, ctx) : reportPage(el, ctx);
}

function reportPage(el, ctx) {
  let range = 'month';
  let from = '';
  let to = '';
  let r = null;
  let error = null;
  const body = h('div', { style: { maxWidth: '900px', margin: '0 auto', padding: '16px', width: '100%' } });
  if (ctx.layer) el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.billingReport)));
  el.append(body);
  const bounds = () => {
    const n = new Date();
    const d0 = new Date(n.getFullYear(), n.getMonth(), n.getDate());
    if (range === 'today') return [d0, new Date(d0.getTime() + 864e5)];
    if (range === 'month') return [new Date(n.getFullYear(), n.getMonth(), 1), new Date(n.getFullYear(), n.getMonth() + 1, 1)];
    if (range === 'custom' && from && to) { const [a, b] = [new Date(`${from}T00:00`), new Date(`${to}T00:00`)]; return [a, new Date(b.getTime() + 864e5)]; }
    return [null, null];
  };
  async function load() {
    const [a, b] = bounds();
    try { r = await api.get('/api/billing/report', { from: a ? a.toISOString() : null, to: b ? b.toISOString() : null }); error = null; } catch (e) { error = e.message; }
    draw();
  }
  const stat = (label, v, color) => h('div.card.card-pad', { style: { flex: 1, minWidth: 0 } }, h('div.muted', { style: { fontSize: '12.5px' } }, label), h('div', { style: { color, fontSize: '18px', fontWeight: 800 } }, money(v || 0)));
  const bpo = (x) => s.billedPaidOutstanding(money(x?.billed || 0), money(x?.paid || 0), money(x?.outstanding || 0));
  function draw() {
    const set = (v) => () => { range = v; load(); };
    const dates = range === 'custom' ? h('span', { style: { display: 'inline-flex', gap: '6px' } },
      h('input.box', { type: 'date', value: from, onchange: (e) => { from = e.target.value; if (to) load(); } }),
      h('input.box', { type: 'date', value: to, onchange: (e) => { to = e.target.value; if (from) load(); } })) : null;
    put(body,
      h('div.chips', { style: { alignItems: 'center' } }, chip(s.today, range === 'today', set('today')), chip(s.thisMonth, range === 'month', set('month')), chip(s.allTime, range === 'all', set('all')), chip(s.customRange, range === 'custom', () => { range = 'custom'; draw(); }), dates),
      h('div', { style: { height: '12px' } }),
      error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : !r ? spinner() : [
        h('div', { style: { display: 'flex', gap: '8px' } }, stat(s.invoiced, r.invoiced, 'var(--text)'), stat(s.collected, r.paid, 'var(--success)'), stat(s.outstanding, r.outstanding, 'var(--surgery)')),
        h('div.muted', { style: { fontSize: '12.5px', margin: '6px 4px 12px' } }, s.invoiceCounts(r.invoiceCount || 0, r.cancelledCount || 0)),
        (r.insurance?.billed || 0) > 0 ? sectionCard({
          title: s.insuranceVsPatients, icon: 'health_and_safety_outlined',
          children: [infoRow(s.insurance, bpo(r.insurance)), infoRow(s.payerLabel('patient'), bpo(r.patients)),
            (r.byInsurer || []).length ? [h('hr.divider'), h('b.muted', { style: { fontSize: '13px' } }, s.byInsurer), r.byInsurer.map((i) => infoRow(`${i.label} (${i.count})`, bpo(i)))] : null],
        }) : null,
        h('div', { style: { height: '12px' } }),
        sectionCard({ title: s.byPaymentMethod, icon: 'payments_outlined', children: Object.entries(r.byMethod || {}).map(([k, v]) => infoRow(s.paymentMethod(k), money(v))) }),
        h('div', { style: { height: '12px' } }),
        sectionCard({ title: s.topItems, icon: 'leaderboard_outlined', children: !(r.byItem || []).length ? h('div.faint', { style: { fontSize: '13px' } }, s.noDataYet) : r.byItem.map((i) => infoRow(`${i.label} × ${i.qty}`, money(i.amount))) }),
        h('div', { style: { height: '12px' } }),
        button(s.billingLog, { kind: 'outlined', icon: 'history_rounded', onClick: () => ctx.openScreen('billing-log') }),
      ]);
  }
  draw();
  load();
}

function logPage(el, ctx) {
  let events = null;
  let total = 0;
  let hasMore = false;
  let error = null;
  const body = h('div', { style: { maxWidth: '900px', margin: '0 auto', padding: '16px', width: '100%' } });
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.billingLog)), body);
  const load = async (more) => {
    try { const p = await api.page('/api/billing/audit', {}, more ? events.length : 0, 100); events = more ? events.concat(p.items) : p.items; total = p.total; hasMore = p.hasMore; } catch (e) { error = e.message; }
    draw();
  };
  function draw() {
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (!events) return put(body, spinner());
    if (!events.length) return put(body, emptyState('history_rounded', s.noBillingActivity));
    put(body, events.map((e) => h('div.card.card-pad', { style: { marginBottom: '8px' } },
      h('b', [s.billingAction(e.action), e.invoiceNumber].filter(Boolean).join('  ·  ')),
      h('div.muted', { style: { fontSize: '12.5px', whiteSpace: 'pre-line' } }, [e.details, `${fmtDateTime(e.timestamp)}  ·  ${s.byUser(e.username)}`].filter(Boolean).join('\n')))),
    h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(events.length, total)), hasMore ? button(s.loadMore, { kind: 'outlined', small: true, onClick: () => load(true) }) : null));
  }
  draw();
  load();
}
