// Money reports (MoneyReportsScreen): daily cash, income, aging, insurers,
// adjustments, each as tables with CSV and print; and the billing settings
// (BillingSettingsScreen).
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, toast, spinner } from '../ui.js';
import { money } from '../state.js';
import { sectionCard } from './patient_detail.js';
import { chip } from '../kit.js';
import { usdText } from '../print/billing.js';
import { printTable, printInsurerStatement } from '../print/money.js';
import { downloadCsv } from '../csv.js';

const n = (v) => Math.round(Number(v) || 0);
const ymd = (t) => `${t.getFullYear()}-${String(t.getMonth() + 1).padStart(2, '0')}-${String(t.getDate()).padStart(2, '0')}`;

/** PeriodPicker: today, this month, all time or a custom range. */
export class PeriodPicker {
  constructor(period = 'month') { this.period = period; this.from = ''; this.to = ''; }
  bounds() {
    const now = new Date();
    const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    if (this.period === 'today') return [today, new Date(today.getTime() + 864e5)];
    if (this.period === 'month') return [new Date(now.getFullYear(), now.getMonth(), 1), new Date(now.getFullYear(), now.getMonth() + 1, 1)];
    if (this.period === 'custom' && this.from && this.to) { const b = new Date(`${this.to}T00:00`); return [new Date(`${this.from}T00:00`), new Date(b.getFullYear(), b.getMonth(), b.getDate() + 1)]; }
    return [null, null];
  }
  query() { const [f, t] = this.bounds(); return { from: f ? f.toISOString() : null, to: t ? t.toISOString() : null }; }
  label() {
    const [f, t] = this.bounds();
    if (!f) return s.allTime;
    const last = new Date(t.getTime() - 864e5);
    return ymd(f) === ymd(last) ? ymd(f) : `${ymd(f)} – ${ymd(last)}`;
  }
  chips(changed) {
    const c = (p, label) => chip(label, this.period === p, () => { this.period = p; if (p !== 'custom' || (this.from && this.to)) changed(); else changed(true); });
    const custom = this.period === 'custom' ? h('span', { style: { display: 'inline-flex', gap: '6px' } },
      h('input.box', { type: 'date', value: this.from, onchange: (e) => { this.from = e.target.value; if (this.to) changed(); } }),
      h('input.box', { type: 'date', value: this.to, onchange: (e) => { this.to = e.target.value; if (this.from) changed(); } })) : null;
    return h('div.chips', { style: { alignItems: 'center' } }, c('today', s.today), c('month', s.thisMonth), c('all', s.allTime), c('custom', s.customRange), custom);
  }
}

const KINDS = ['daily-cash', 'income', 'aging', 'insurers', 'adjustments'];
const title = (k) => ({ income: s.reportIncome, aging: s.reportAging, insurers: s.reportInsurers, adjustments: s.reportAdjustments })[k] || s.reportDailyCash;

export function render(el, ctx) {
  return ctx.name === 'billing-settings' ? settingsPage(el, ctx) : reportsPage(el, ctx);
}

function reportsPage(el, ctx) {
  let kind = ctx.params.kind || 'daily-cash';
  const period = new PeriodPicker();
  let d = null;
  let error = null;
  const top = h('div');
  const body = h('div');
  const csvBtn = iconButton('grid_on_rounded', { title: s.exportCsvFile, onClick: () => exportCsv() });
  const pdfBtn = iconButton('print_outlined', { title: s.exportPdf, onClick: () => exportPdf() });
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.moneyReports), h('div.head-actions', csvBtn, pdfBtn)),
    h('div', { style: { maxWidth: '1100px', margin: '0 auto', padding: '16px', width: '100%' } }, top, h('div', { style: { height: '12px' } }), body));

  async function load() {
    d = null; drawBody();
    try { d = await api.get(`/api/money/reports/${kind}`, period.query()); error = null; } catch (e) { error = e.message; }
    drawBody();
  }
  function drawTop() {
    put(top, h('div.chips', KINDS.map((k) => chip(title(k), kind === k, () => { kind = k; drawTop(); load(); }))),
      kind !== 'aging' ? h('div', { style: { marginTop: '8px' } }, period.chips((noLoad) => { drawTop(); if (!noLoad) load(); })) : null);
  }

  function tables() {
    const m = (v) => money(n(v));
    const rows = (v) => v || [];
    switch (kind) {
      case 'income': return [
        { title: s.byService, headers: [s.description, s.countLabel, s.amount], rows: rows(d.byService).map((r) => [r.name ?? s.roomNights, String(r.qty), m(r.amount)]), totals: [s.gross, '', m(d.gross)] },
        { title: s.byDoctor, headers: [s.doctor, s.tabInvoices, s.amount], rows: rows(d.byDoctor).map((r) => [r.outside === true ? s.outsidePatients : String(r.doctorName), String(r.count), m(r.amount)]) },
        { title: s.total, headers: [s.gross, s.discount, s.total, s.paidAmount], rows: [[m(d.gross), m(d.discount), m(d.net), m(d.paid)]] },
      ];
      case 'aging': {
        const buckets = ['d0_30', 'd31_60', 'd61_90', 'd90'];
        const t = d.totals || {};
        return [{ title: s.reportAging, headers: [s.patientId, s.name, ...buckets.map((b) => s.agingBucket(b)), s.total], rows: rows(d.patients).map((p) => [String(p.pid), p.patientName || '', ...buckets.map((b) => m(p[b])), m(p.total)]), totals: [s.total, '', ...buckets.map((b) => m(t[b])), m(t.total)] }];
      }
      case 'insurers': {
        const list = rows(d.insurers);
        return [{ title: s.reportInsurers, headers: [s.insuranceCompany, s.tabInvoices, s.insuranceShare, s.paidAmount, s.owed], rows: list.map((g) => [String(g.name), String(g.invoices), m(g.share), m(g.paid), m(g.owed)]), totals: [s.total, '', '', '', m(d.owed)], onTap: (i) => insurerStatement(list[i]) }];
      }
      case 'adjustments': return [
        { title: s.reportAdjustments, headers: [s.date, s.actions, s.userLabel, s.invoice, s.patientId, s.amount, s.reason], rows: rows(d.rows).map((r) => [fmtDateTime(r.at), s.entryKind(String(r.kind)), String(r.user), r.ref || '', r.pid || '', m(r.amount), `${r.reason || ''}${r.status === 'pending' ? ` (${s.awaitingApproval})` : ''}`]) },
        { title: s.userLabel, headers: [s.userLabel, s.entryKind('discount'), s.entryKind('refund'), s.entryKind('reversal')], rows: rows(d.byUser).map((u) => [String(u.user), m(u.discount), m(u.refund), m(u.reversal)]) },
      ];
      default: return [{
        title: s.reportDailyCash, headers: [s.dayLabel, s.userLabel, s.paymentMethodLabel, s.currencyLabel, s.countLabel, s.moneyIn, s.moneyOut, s.netLabel],
        rows: rows(d.rows).map((r) => [String(r.day), String(r.user), s.paymentMethod(String(r.method)), s.currencyName(String(r.currency)), String(r.count), m(r.inIqd), m(r.outIqd), r.currency === 'USD' ? usdText(n(r.netCur)) : m(r.netIqd)]),
        totals: [s.total, '', '', '', '', m(d.inIqd), m(d.outIqd), `${m(d.netIqd)}${n(d.netUsdCents) ? ` · ${usdText(n(d.netUsdCents))}` : ''}`],
      }];
    }
  }

  async function insurerStatement(g) {
    try { printInsurerStatement({ ...(await api.get(`/api/money/reports/insurers/${n(g.id)}`, period.query())), id: g.id }, period.label()); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }

  function drawBody() {
    csvBtn.disabled = pdfBtn.disabled = !d;
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (!d) return put(body, spinner());
    put(body, tables().map((t) => h('div', { style: { marginBottom: '12px' } }, sectionCard({
      title: t.title, icon: 'table_chart_outlined',
      children: [
        !t.rows.length ? h('div.faint', { style: { fontSize: '13px' } }, s.nothingInPeriod) : h('div', { style: { overflowX: 'auto' } }, h('table.data-table',
          h('thead', h('tr', t.headers.map((x) => h('th', x)))),
          h('tbody', t.rows.map((r, i) => h(`tr${t.onTap ? '.click' : ''}`, { onclick: t.onTap ? () => t.onTap(i) : null }, r.map((v) => h('td', v)))),
            t.totals ? h('tr.totals', t.totals.map((v) => h('td', v))) : null))),
        kind === 'insurers' && t.rows.length ? h('div.muted', { style: { fontSize: '12px', marginTop: '8px' } }, `${s.insurerStatement}: ${s.printOrPdf}`) : null,
      ],
    }))));
  }

  function exportCsv() {
    const rows = [];
    for (const t of tables()) rows.push([t.title], t.headers, ...t.rows, ...(t.totals ? [t.totals] : []), []);
    const name = `${kind}-${new Date().toISOString().split('.')[0].replace(/:/g, '-')}`;
    downloadCsv(name, [title(kind), period.label()], rows);
    toast(s.csvSaved(`${name}.csv`), 'success');
  }
  function exportPdf() {
    const ts = tables();
    const width = Math.max(...ts.map((t) => t.headers.length));
    const pad = (r) => [...r, ...Array(width - r.length).fill('')];
    const rows = [];
    for (const t of ts) {
      if (ts.length > 1) rows.push(pad([t.title]));
      if (t !== ts[0]) rows.push(pad(t.headers));
      rows.push(...t.rows.map(pad));
      if (t.totals) rows.push(pad(t.totals));
    }
    printTable(`${title(kind)} · ${period.label()}`, pad(ts[0].headers), rows);
  }

  drawTop();
  load();
}

function settingsPage(el, ctx) {
  const rate = h('input', { type: 'text', inputMode: 'numeric', placeholder: ' ' });
  const limit = h('input', { type: 'text', inputMode: 'numeric', placeholder: ' ' });
  const block = h('input', { type: 'checkbox' });
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  const body = h('div', { style: { maxWidth: '620px', margin: '0 auto', padding: '20px', width: '100%' } }, spinner());
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.billingSettings)), body);
  const save = async (ev) => {
    const r = rate.value.trim() ? parseInt(rate.value.trim().replace(/,/g, ''), 10) : 0;
    const l = parseInt(limit.value.trim(), 10);
    if (Number.isNaN(r) || r < 0 || Number.isNaN(l) || l < 0 || l > 100) { err.textContent = s.invalidAmount; err.hidden = false; return; }
    err.hidden = true;
    ev.currentTarget.disabled = true;
    const b = ev.currentTarget;
    try { await api.put('/api/money/settings', { usdRate: r, discountLimitPct: l, blockDischarge: block.checked }); toast(s.saved, 'success'); } catch (e) { err.textContent = e.message; err.hidden = false; }
    b.disabled = false;
  };
  api.get('/api/money/settings').then((st) => {
    rate.value = st.usdRate ? String(st.usdRate) : '';
    limit.value = String(st.discountLimitPct ?? 10);
    block.checked = st.blockDischarge !== false;
    put(body, h('div', { style: { display: 'flex', flexDirection: 'column', gap: '16px' } },
      h('label.field.has-suffix', rate, h('span.field-label', s.usdRate), h('span.field-suffix', 'IQD')),
      h('label.field.has-suffix', limit, h('span.field-label', s.discountLimit), h('span.field-suffix', '%')),
      h('label.switch-row', h('div', h('div', s.blockDischarge), h('div.muted', { style: { fontSize: '12.5px' } }, s.blockDischargeHint)), h('span.switch', block, h('span.switch-track'))),
      err,
      h('div', { style: { textAlign: 'end' } }, button(s.save, { icon: 'check_rounded', onClick: save }))));
  }).catch((e) => put(body, h('div.empty', s.couldNotLoad(e.message))));
}

