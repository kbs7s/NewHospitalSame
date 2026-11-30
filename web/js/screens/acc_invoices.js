// Accounts → Invoices (acc_invoices_screen.dart): every hospital invoice,
// read only, with filters, totals, CSV and print.
import { api } from '../api.js';
import { s, fmtDate } from '../i18n.js';
import { h, put, icon, button, toast, spinner } from '../ui.js';
import { money, can } from '../state.js';
import { kpiGrid, kpi } from '../dash.js';
import { invoiceTone } from './billing.js';
import { statusBadge } from './patient_detail.js';
import { downloadCsv } from '../csv.js';
import { printTable } from '../print/money.js';

const PAGE = 300;

export function render(el) {
  let f = { from: '', to: '', doctor: '', q: '', number: '', status: '', ptype: '', operation: '', insurerId: '' };
  let rows = null;
  let totals = {};
  let choices = { doctors: [], operations: [], insurers: [] };
  let hasMore = false;
  let error = null;
  const filtersHost = h('div');
  const totalsHost = h('div');
  const body = h('div');
  const typeLabel = (t) => (t === 'outside' ? s.outsidePatient : t === 'pharmacy' ? s.deptPharmacy : s.typeLabel(t));
  const query = (offset, limit = PAGE) => ({ ...Object.fromEntries(Object.entries(f).filter(([, v]) => String(v).trim()).map(([k, v]) => [k, String(v).trim()])), limit: String(limit), offset: String(offset) });
  const fetchPage = (offset, limit) => api.get('/api/accounts/invoices', query(offset, limit));

  el.append(h('div', { style: { maxWidth: '1300px', margin: '0 auto', padding: '16px', width: '100%' } },
    h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px' } },
      h('b', { style: { flex: 1, fontSize: '18px', fontWeight: 800 } }, s.accInvoicesTitle),
      can('csv_export') ? button(s.exportCsvFile, { kind: 'outlined', icon: 'table_view_outlined', onClick: () => exportAs('csv') }) : null,
      button(s.printLabel, { kind: 'outlined', icon: 'print_outlined', onClick: () => exportAs('print') })),
    h('div', { style: { height: '12px' } }), filtersHost, h('div', { style: { height: '12px' } }), totalsHost, h('div', { style: { height: '12px' } }), body));

  async function load() {
    error = null;
    try {
      const r = await fetchPage(0);
      rows = (r.items || []).filter((m) => f.ptype !== 'pharmacy' || m.patientType === 'pharmacy');
      totals = r.totals || {};
      hasMore = r.hasMore === true;
      const ch = r.choices || {};
      choices = { doctors: (ch.doctors || []).map(String), operations: (ch.operations || []).map(String), insurers: (ch.insurers || []).map((i) => [Math.round(i.id), String(i.name)]) };
    } catch (e) { error = e.message; }
    drawFilters();
    draw();
  }
  async function more() {
    try { const r = await fetchPage(rows.length); rows = rows.concat(r.items || []); hasMore = r.hasMore === true; draw(); } catch { /* keep */ }
  }
  const set = (patch) => { f = { ...f, ...patch }; rows = null; draw(); load(); };

  function drawFilters() {
    const drop = (label, key, items) => {
      const sel = h('select', h('option', { value: '' }, s.filterAll), items.map(([v, l]) => h('option', { value: v }, l)));
      sel.value = f[key];
      sel.onchange = () => set({ [key]: sel.value });
      return h('label.field.field-select.dense', { style: { width: '200px' } }, sel, h('span.field-label', label), h('span.field-caret', icon('expand_more', 20)));
    };
    const text = (label, key, width, prefix) => {
      const i = h('input', { type: 'text', placeholder: ' ', value: f[key] });
      i.addEventListener('keydown', (e) => { if (e.key === 'Enter') set({ [key]: i.value }); });
      i.dataset.k = key;
      return h(`label.field.dense${prefix ? '.has-prefix' : ''}`, { style: { width } }, prefix ? h('span.field-prefix', icon(prefix, 22)) : null, i, h('span.field-label', label));
    };
    const date = (label, key) => { const i = h('input', { type: 'date', placeholder: ' ', value: f[key] }); i.onchange = () => set({ [key]: i.value }); return h('label.field.dense', { style: { width: '160px' } }, i, h('span.field-label', label)); };
    const any = Object.values(f).some((v) => String(v).trim());
    put(filtersHost, h('div.card.card-pad', h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
      date(s.accFrom, 'from'), date(s.accTo, 'to'),
      text(s.patientName, 'q', '200px', 'search_rounded'), text(s.invoiceNo, 'number', '160px'),
      drop(s.doctor, 'doctor', choices.doctors.map((d) => [d, d])),
      drop(s.status, 'status', ['paid', 'partial', 'unpaid', 'cancelled'].map((x) => [x, s.invoiceStatus(x)])),
      drop(s.patientType, 'ptype', ['Regular', 'Insurance', 'Catheterization', 'outside', 'pharmacy'].map((x) => [x, typeLabel(x)])),
      drop(s.surgeryType, 'operation', choices.operations.map((o) => [o, o])),
      drop(s.insuranceCompany, 'insurerId', choices.insurers.map(([id, n]) => [String(id), n])),
      button(s.accApplyFilters, { kind: 'tonal', icon: 'filter_alt_outlined', onClick: () => { const q = filtersHost.querySelector('[data-k=q]').value; const n = filtersHost.querySelector('[data-k=number]').value; set({ q, number: n }); } }),
      any ? button(s.accClearFilters, { kind: 'text', onClick: () => set({ from: '', to: '', doctor: '', q: '', number: '', status: '', ptype: '', operation: '', insurerId: '' }) }) : null)));
  }

  function draw() {
    const m = (v) => money(Math.round(v || 0));
    put(totalsHost, kpiGrid([
      kpi({ value: Math.round(totals.count || 0), label: s.accInvoicesCount }),
      kpi({ value: m(totals.total), label: s.total }),
      kpi({ value: m(totals.paid), label: s.paidAmount }),
      kpi({ value: m(totals.balance), label: s.balanceDue }),
      kpi({ value: m(totals.insuranceShare), label: s.insuranceShare }),
    ]));
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (!rows) return put(body, spinner());
    if (!rows.length) return put(body, h('div.muted', { style: { padding: '40px', textAlign: 'center' } }, s.accNoInvoices));
    put(body, h('div.card', { style: { overflowX: 'auto' } }, h('table.data-table',
      h('thead', h('tr', [s.invoiceNo, s.date, s.patientName, s.doctor, s.patientType, s.status, s.total, s.balanceDue].map((x, i) => h('th', { style: { textAlign: i >= 6 ? 'end' : null } }, x)))),
      h('tbody',
        rows.map((i) => h('tr',
          h('td', h('b', i.number)), h('td.muted', fmtDate(i.date)),
          h('td', { style: { whiteSpace: 'normal' } }, [i.patientName || '—', i.operation || null].filter(Boolean).join(' · ')),
          h('td', i.doctor || '—'), h('td.muted', [typeLabel(i.patientType || 'Regular'), i.insurer || null].filter(Boolean).join(' · ')),
          h('td', statusBadge(s.invoiceStatus(i.status), invoiceTone(i.status), { dense: true })),
          h('td', { style: { textAlign: 'end' } }, m(i.total)), h('td', { style: { textAlign: 'end', fontWeight: i.balance > 0 ? 800 : null } }, m(i.balance)))),
        h('tr.totals', h('td', { colSpan: 6 }, `${s.accTotalsRow} (${totals.count ?? rows.length})`), h('td', { style: { textAlign: 'end' } }, m(totals.total)), h('td', { style: { textAlign: 'end' } }, m(totals.balance))))),
    hasMore ? h('div', { style: { padding: '8px', textAlign: 'center' } }, button(s.loadMore, { kind: 'text', icon: 'expand_more_rounded', onClick: more })) : null));
  }

  async function exportAs(what) {
    try {
      const r = await fetchPage(0, 2000);
      const list = r.items || [];
      const t = r.totals || {};
      const headers = [s.invoiceNo, s.date, s.patientName, s.doctor, s.patientType, s.surgeryType, s.insuranceCompany, s.status, s.total, s.paidAmount, s.balanceDue];
      const data = [...list.map((i) => [i.number, fmtDate(i.date), i.patientName || '', i.doctor || '', typeLabel(i.patientType || 'Regular'), i.operation || '', i.insurer || '', s.invoiceStatus(i.status), i.total, i.paid, i.balance]),
        [`${s.accTotalsRow} (${t.count ?? list.length})`, '', '', '', '', '', '', '', t.total, t.paid, t.balance]];
      const d = new Date();
      const name = `invoices_${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, '0')}${String(d.getDate()).padStart(2, '0')}_${String(d.getHours()).padStart(2, '0')}${String(d.getMinutes()).padStart(2, '0')}`;
      if (what === 'csv') { downloadCsv(name, headers, data); toast(s.fileSaved(`${name}.csv`), 'success'); } else printTable(s.accInvoicesTitle, headers, data);
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }

  drawFilters();
  draw();
  load();
}
