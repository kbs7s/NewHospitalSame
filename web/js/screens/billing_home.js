// The billing dashboard (BillingDashboardScreen, money_reports_screen.dart)
// and the charge requests list (charge_requests_screen.dart).
import { api, ApprovalPending } from '../api.js';
import { s, fmtDate, fmtDateTime } from '../i18n.js';
import { h, put, iconButton, button, toast, emptyState, spinner } from '../ui.js';
import { money, state } from '../state.js';
import { workHome, dashTop, kpiGrid, kpi, dashCard, dashTable, dashTag, linkButton, appAlert } from '../dash.js';
import { greetingTitle } from './admin_home.js';
import { chip, askReason, sentForApproval } from '../kit.js';
import { avatar } from '../patient_status.js';
import { usdText } from '../print/billing.js';
import { inpatientsCard } from '../charges.js';
import { startNewInvoice, invoiceTone } from './billing.js';
import { watchPatients } from '../patients_store.js';

const n = (v) => (typeof v === 'number' ? Math.round(v) : parseInt(v, 10) || 0);

export function render(el, ctx) {
  return ctx.name === 'charge-requests' ? chargesPage(el, ctx) : homePage(el, ctx);
}

function homePage(el, ctx) {
  let d = null;
  let approvals = [];
  let changes = [];
  let recent = [];
  let openCharges = 0;
  let error = null;
  const isAdmin = state.user.role === 'Admin';
  const go = (name, params = {}) => ctx.openScreen(name, { ...params, onClose: load });
  const quiet = (p) => p.catch(() => null);

  async function load() {
    try {
      [d, approvals] = await Promise.all([api.get('/api/money/dashboard'), api.get('/api/billing/approvals')]);
      error = null;
    } catch (e) { error = e.message; draw(); return; }
    draw();
    const [c, r, o] = await Promise.all([quiet(api.get('/api/changes')), quiet(api.page('/api/billing/invoices', {}, 0, 15)), quiet(api.get('/api/charges', { status: 'open' }))]);
    changes = c || [];
    recent = r?.items || [];
    openCharges = (o || []).length;
    draw();
  }

  function draw() {
    if (error) return put(el, h('div.empty', s.couldNotLoad(error)));
    if (!d) return put(el, spinner());
    const m = (v) => money(n(v));
    const shifts = d.openShifts || [];
    const waiting = approvals.length + changes.length;
    const usd = n(d.todayUsdCents);
    const recentTable = dashTable({
      columns: [s.invoiceNumberShort, s.patientName, s.date, s.total, s.status], flex: [3, 4, 3, 3, 3], numeric: [3], empty: s.noInvoices,
      rows: recent.map((i) => ({
        onClick: () => go('invoice', { id: i.id }),
        cells: [h('b', { style: { color: 'var(--brand-strong)' } }, i.number), h('span.ellipsis', { style: { fontWeight: 600 } }, i.patientName || i.pid), fmtDate(i.createdAt), m(i.total), dashTag(s.invoiceStatus(i.status), invoiceTone(i.status))],
      })),
    });
    const drawers = dashCard({
      title: `${s.openDrawers} (${shifts.length})`, icon: 'point_of_sale_outlined', iconColor: 'var(--success)',
      child: !shifts.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noEntries) : h('div', shifts.map((x) => h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', padding: '6px 0' } },
        avatar(String(x.username), 32),
        h('div', { style: { flex: 1, minWidth: 0 } }, h('b', String(x.username)), h('div.muted', { style: { fontSize: '12px' } }, fmtDateTime(x.openedAt).slice(-5))),
        h('b', `${m(x.expectedIqd)}${n(x.expectedUsdCents) ? `  ·  ${usdText(n(x.expectedUsdCents))}` : ''}`)))),
    });
    const requests = !waiting ? null : dashCard({
      title: `${isAdmin ? s.approvalsTitle : s.myChangeRequests} (${waiting})`, icon: 'hourglass_top_rounded', iconColor: 'var(--warning)',
      action: linkButton(s.reviewRequests, () => go('approvals')),
      child: h('div',
        changes.slice(0, 5).map((r) => h('div', { style: { display: 'flex', gap: '8px', padding: '4px 0' } }, h('b.ellipsis', { style: { flex: 1 } }, [s.changeKindLabel(r.kind), r.details?.number].filter(Boolean).join(' · ')), h('span.muted', { style: { fontSize: '12.5px' } }, r.requestedBy))),
        approvals.slice(0, 5).map((i) => h('div', { style: { display: 'flex', gap: '8px', padding: '4px 0' } }, h('b.ellipsis', { style: { flex: 1 } }, `${s.discount} · ${i.number} · ${i.patientName || i.pid}`), h('span.muted', { style: { fontSize: '12.5px' } }, m(i.discount))))),
    });
    put(el, workHome({
      summary: [
        dashTop({ title: greetingTitle(state.user.username), subtitle: `${s.billingDashboard}  ·  ${s.longDate(new Date())}`, pillLabel: s.todayTakings, pillValue: m(d.todayInIqd) }),
        kpiGrid([
          kpi({ value: m(d.todayInIqd), label: s.todayTakings, detail: `${s.paidOutToday}: ${m(d.todayOutIqd)}${usd ? `  ·  ${usdText(usd)}` : ''}` }),
          kpi({ value: m(d.owedByPatients), label: s.owedByPatients, detail: `${s.owedByInsurers}: ${m(d.owedByInsurers)}` }),
          kpi({ value: m(d.openStaysAmount), label: `${s.openStays} (${n(d.openStays)})` }),
          kpi({ value: m(d.depositsHeld), label: s.depositsHeld }),
        ]),
        inpatientsCard({ onOpen: (p) => ctx.openScreen('patient', { pid: p.pid }) }),
      ],
      notices: [
        waiting > 0 ? appAlert({ kind: 'warning', icon: 'hourglass_top_rounded', title: s.awaitingApproval, text: isAdmin ? s.approvalsWaiting(waiting) : `${s.changeStatusLabel('pending')}: ${waiting}`, action: s.reviewRequests, onAction: () => go('approvals') }) : null,
        requests,
        shifts.length ? drawers : null,
      ],
      actionsTitle: s.deptWork,
      groups: [{
        actions: [
          { label: s.newInvoice, icon: 'note_add_outlined', primary: true, add: true, onClick: () => startNewInvoice(ctx.openScreen, load) },
          { label: s.myShift, icon: 'point_of_sale_outlined', caption: `${s.todayTakings}: ${m(d.todayInIqd)}`, onClick: () => go('my-shift') },
          { label: isAdmin ? s.cashShifts : s.drawerHistory, icon: 'history_rounded', onClick: () => go('shifts') },
          { label: s.moneyReports, icon: 'table_chart_outlined', onClick: () => go('money-reports') },
          { label: s.chargeRequests, icon: 'request_quote_outlined', badge: openCharges, color: openCharges > 0 ? 'var(--surgery)' : null, onClick: () => go('charge-requests') },
          { label: isAdmin ? s.approvalsTitle : s.myChangeRequests, icon: 'approval_outlined', badge: waiting, color: waiting > 0 ? 'var(--warning)' : null, onClick: () => go('approvals') },
        ],
      }],
      listTitle: s.dashRecentInvoices, listIcon: 'receipt_long_outlined', list: recentTable,
    }));
  }

  draw();
  load();
  return watchPatients(() => { if (d) draw(); });
}

function chargesPage(el, ctx) {
  let status = 'open';
  let rows = null;
  let error = null;
  const settler = ['Admin', 'Billing'].includes(state.user.role);
  const body = h('div', { style: { maxWidth: '900px', margin: '0 auto', padding: '16px', width: '100%' } });
  if (ctx.layer) el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.chargeRequests)));
  el.append(body);
  async function load() {
    try { rows = await api.get('/api/charges', { status }); error = null; } catch (e) { error = e.message; }
    draw();
  }
  const settle = (r) => ctx.openScreen('invoice-form', {
    pid: r.pid, patientName: r.patientName, initialItems: (r.items || []).map((i) => [i.description, i.amount || 0, i.serviceId ?? null]),
    onSaved: async (inv) => { try { await api.post(`/api/charges/${r.id}/settle`, { invoiceId: inv.id }); } catch { /* settled */ } },
    onClose: load,
  });
  async function cancel(r) {
    const why = await askReason({ title: s.chargeRequest, action: s.cancel });
    if (!why) return;
    try { await api.post(`/api/charges/${r.id}/cancel`, { reason: why }); } catch (e) { if (e instanceof ApprovalPending) sentForApproval(); else toast(s.actionFailed(e.message), 'error'); }
    load();
  }
  function draw() {
    put(body,
      h('div.chips', [['open', s.chargeOpen], ['settled', s.chargeSettled], ['cancelled', s.chargeCancelled]].map(([v, label]) => chip(label, status === v, () => { status = v; rows = null; draw(); load(); }))),
      h('div', { style: { height: '12px' } }),
      error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : null,
      rows == null && !error ? spinner() : null,
      rows && !rows.length ? h('div', { style: { height: '280px' } }, emptyState('receipt_long_outlined', s.chargeNone)) : null,
      rows && rows.length ? dashCard({
        title: `${s.chargeRequests} (${rows.length})`, icon: 'receipt_long_rounded',
        child: h('div', rows.map((r) => h('div', { style: { display: 'flex', gap: '12px', padding: '10px 0', borderBottom: '1px solid var(--divider)' } },
          h('div', { style: { flex: 1, minWidth: 0 } },
            h('button.link', { type: 'button', style: { fontWeight: 800, fontSize: '14px', color: 'var(--text)' }, onclick: () => ctx.openScreen('patient', { pid: r.pid }) }, r.patientName || r.pid),
            h('div.muted', { style: { fontSize: '12px' } }, [s.roleLabel(r.department), r.createdBy, r.createdAt ? fmtDateTime(r.createdAt) : null].filter(Boolean).join(' · ')),
            (r.items || []).map((i) => h('div', { style: { fontSize: '13px', marginTop: '2px' } }, `• ${i.description}${i.amount > 0 ? `  ${money(i.amount)}` : ''}`)),
            r.note ? h('div.muted', { style: { fontSize: '12.5px', fontStyle: 'italic' } }, r.note) : null,
            r.cancelReason ? h('div', { style: { color: 'var(--surgery)', fontSize: '12.5px' } }, r.cancelReason) : null),
          h('div', { style: { display: 'flex', flexDirection: 'column', alignItems: 'flex-end', gap: '6px' } },
            h('b', r.amount > 0 ? money(r.amount) : '—'),
            r.status === 'open' && settler ? button(s.chargeSettle, { icon: 'point_of_sale_rounded', small: true, onClick: () => settle(r) }) : null,
            r.status === 'open' ? button(s.cancel, { kind: 'text', small: true, onClick: () => cancel(r) }) : null,
            r.status !== 'open' ? dashTag(r.status === 'settled' ? s.chargeSettled : s.chargeCancelled, r.status === 'settled' ? 'success' : 'neutral') : null)))),
      }) : null);
  }
  draw();
  load();
}
