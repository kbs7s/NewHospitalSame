// Billing (app/lib/screens/invoices_screen.dart, invoice_detail_screen.dart):
// the invoices list, starting a new invoice, the invoice page with its
// payments, receipts, cancel, reversal and the discount decision.
import { api, ApprovalPending } from '../api.js';
import { s, fmtDate, fmtDateTime, isArabic } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, field, toast, fab, emptyState, spinner } from '../ui.js';
import { money, state } from '../state.js';
import { sectionCard, infoRow, statusBadge } from './patient_detail.js';
import { appAlert } from '../dash.js';
import { chip, askReason, sentForApproval } from '../kit.js';
import { pickPatient } from '../lab_dialogs.js';
import { printInvoice, printReceipt, usdText } from '../print/billing.js';
import { downloadCsv } from '../csv.js';

const tr = (en, ar) => (isArabic() ? ar : en);

/**
 * The money summary strip on top of the billing pages (as the accounts
 * program's cards): what patients still owe, today's cash in, the open
 * in-patient accounts, and the services in the price list.
 */
export function moneyKpis() {
  const host = h('div.rx-stats');
  const card = (label, value, sub, tone, ic) => h('div.card.rx-stat.money-stat',
    h('div', h('div.muted', label), h('b', { style: { color: tone } }, value), sub ? h('div.faint', { style: { fontSize: '11.5px', fontWeight: 700 } }, sub) : null),
    h('span.money-stat-icon', { style: { '--t': tone } }, icon(ic, 22)));
  const paint = (d, services) => put(host,
    card(tr('Unpaid by patients', 'ذمم المراجعين غير المسددة'), d ? money(d.owedByPatients || 0) : '—', d && d.owedByInsurers ? `${tr('Insurers', 'شركات التأمين')}: ${money(d.owedByInsurers)}` : null, '#E11D48', 'account_balance_wallet_outlined'),
    card(tr("Today's cash in", 'تحصيلات الصندوق اليومية'), d ? money(d.todayInIqd || 0) : '—', d && d.todayOutIqd ? `${tr('Paid out', 'المصروف')}: ${money(d.todayOutIqd)}` : tr('Today', 'اليوم'), '#4F46E5', 'payments_outlined'),
    card(tr('Open in-patient accounts', 'حسابات الرقود المفتوحة'), d ? money(d.openStaysAmount || 0) : '—', d ? `${d.openStays || 0} ${tr('patients', 'مريض')}` : null, '#0284C7', 'bed_outlined'),
    card(tr('Services in the price list', 'الخدمات الطبية المسجلة'), services == null ? '—' : String(services), tr('Active', 'نشطة'), '#059669', 'sell_outlined'));
  paint(null, null);
  Promise.all([api.get('/api/money/dashboard').catch(() => null), api.get('/api/billing/services').catch(() => null)])
    .then(([d, sv]) => paint(d, sv ? sv.filter((x) => x.active !== false).length : null));
  return host;
}

export const invoiceTone = (st) => ({ paid: 'success', partial: 'warning', cancelled: 'neutral' })[st] || 'surgery';
const balance = (inv) => inv.total - inv.paid;
const decimals = () => state.branding.currencyDecimals || 0;
/** parseMoney (utils/money.dart): the smallest unit, or null. */
export function parseMoney(input, dec = decimals()) {
  const t = String(input).trim().replace(/[,٬]/g, '');
  const m = t.match(/^(\d+)(?:\.(\d*))?$/);
  if (!m) return null;
  const frac = m[2] || '';
  if (frac.length > dec) return null;
  return Number(m[1]) * 10 ** dec + (frac ? Number(frac.padEnd(dec, '0')) : 0);
}
export const moneyInput = (amount, dec = decimals()) => (dec === 0 ? String(amount) : `${Math.floor(amount / 10 ** dec)}.${String(amount % 10 ** dec).padStart(dec, '0')}`);

export function invoiceCard(inv, { showPatient = true, onClick } = {}) {
  const tone = invoiceTone(inv.status);
  return h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px', padding: '12px' }, onclick: onClick },
    h('span.room-avatar', { style: { background: `var(--${tone}-tint)`, color: `var(--${tone})` } }, icon('receipt_long_rounded', 20)),
    h('div', { style: { flex: 1, minWidth: 0 } },
      h('b', showPatient ? (inv.patientName || inv.pid) : inv.number),
      h('div.muted', { style: { fontSize: '12.5px' } }, [showPatient ? inv.number : null, inv.isOutside ? s.outsidePatient : null, inv.patientDoctor ? s.drName(inv.patientDoctor) : null, fmtDate(inv.createdAt)].filter(Boolean).join('  ·  '))),
    h('div', { style: { display: 'flex', flexDirection: 'column', alignItems: 'flex-end', gap: '4px' } },
      h('b', money(inv.total)), statusBadge(s.invoiceStatus(inv.status), tone, { dense: true }),
      inv.status === 'partial' ? h('span.muted', { style: { fontSize: '11.5px' } }, `${s.balanceDue}: ${money(balance(inv))}`) : null));
}

export function render(el, ctx) {
  if (ctx.name === 'invoice') return invoicePage(el, ctx);
  return invoicesPage(el, ctx);
}

/** startNewInvoice: a registered patient or one from outside. */
export async function startNewInvoice(openScreen, onDone, patient) {
  if (!patient) {
    const kind = await dialog({
      content: (close) => h('div', { style: { display: 'flex', flexDirection: 'column' } },
        h('button.choice-tile', { type: 'button', onclick: () => close('patient') }, icon('person_search_outlined', 24), h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', s.registeredPatient), h('div.muted', { style: { fontSize: '12.5px' } }, s.registeredPatientHint))),
        h('button.choice-tile', { type: 'button', onclick: () => close('outside') }, icon('directions_walk_rounded', 24), h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', s.outsidePatient), h('div.muted', { style: { fontSize: '12.5px' } }, s.outsidePatientHint)))),
    });
    if (!kind) return;
    if (kind === 'outside') {
      const o = await outsidePatientDialog();
      if (o) openScreen('invoice-form', { pid: '', outside: o, onClose: onDone });
      return;
    }
  }
  const p = patient || await pickPatient();
  if (p) openScreen('invoice-form', { pid: p.pid, patientName: p.pName, patient: p, onClose: onDone });
}

function outsidePatientDialog() {
  const name = field(`${s.patientName} *`);
  const phone = field(s.phone, { dir: 'ltr', type: 'tel' });
  const age = field(s.age);
  const note = field(s.noteOptional);
  let sex = null;
  const seg = h('div.segmented');
  const drawSeg = () => put(seg, ...['M', 'F'].map((x) => h(`button.seg${sex === x ? '.on' : ''}`, { type: 'button', onclick: () => { sex = sex === x ? null : x; drawSeg(); } }, s.sexLabel(x))));
  drawSeg();
  return dialog({
    title: s.outsidePatient,
    content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '10px', paddingTop: '6px' } }, name, phone, age, seg, note),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.continueLabel, {
      onClick: () => {
        if (!name.input.value.trim()) { name.classList.add('error'); return; }
        const t = (f) => f.input.value.trim() || null;
        close({ name: name.input.value.trim(), phone: t(phone), age: t(age), sex, note: t(note) });
      },
    })],
  });
}

function invoicesPage(el, ctx) {
  let status = 'open';
  let outsideOnly = false;
  let q = '';
  let list = null;
  let total = 0;
  let hasMore = false;
  let error = null;
  let debounce;
  const load = async () => {
    try {
      const p = await api.page('/api/billing/invoices', { status, q: q || null, kind: outsideOnly ? 'outside' : null }, 0, 100);
      list = p.items; total = p.total; hasMore = p.hasMore; error = null;
    } catch (e) { error = e.message; }
    draw();
  };
  const more = async () => { try { const p = await api.page('/api/billing/invoices', { status, q: q || null, kind: outsideOnly ? 'outside' : null }, list.length, 100); list = list.concat(p.items); hasMore = p.hasMore; draw(); } catch (e) { error = e.message; draw(); } };
  const open = (inv) => ctx.openScreen('invoice', { id: inv.id, onClose: load });
  const csv = () => {
    const m = (v) => money(v, false);
    downloadCsv('invoices', [s.invoiceNumberLabel, s.date, s.fileNumber, s.patientName, s.total, s.paidLabel, s.balanceLabel, s.status],
      list.map((i) => [i.number, fmtDate(i.createdAt), i.isOutside ? '' : i.pid, i.patientName || '', m(i.total), m(i.paid), m(balance(i)), s.invoiceStatus(i.status)]));
    toast(s.csvSaved('invoices.csv'), 'success');
  };
  const search = h('input.box', { type: 'search', placeholder: s.searchInvoicesHint });
  search.addEventListener('input', (e) => { q = e.target.value.trim(); clearTimeout(debounce); debounce = setTimeout(load, 300); });
  const statusSel = h('select.box.dense', [['open', s.toCollect], ['paid', s.invoiceStatus('paid')], ['cancelled', s.invoiceStatus('cancelled')], ['', s.filterAll]].map(([v, label]) => h('option', { value: v }, label)));
  statusSel.value = status ?? '';
  statusSel.onchange = () => { status = statusSel.value || null; load(); };
  const reprint = async (inv) => { try { printInvoice(await api.get(`/api/billing/invoices/${inv.id}`)); } catch (e) { toast(s.actionFailed(e.message), 'error'); } };
  const body = h('div');
  el.append(h('div.rx-page', moneyKpis(), h('div.card.rx-card',
    h('div.rx-card-head', h('b', icon('receipt_long_outlined', 19, 'var(--brand)'), tr('Invoices and transactions', 'سجل الفواتير والمعاملات المالية')),
      h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center', flexWrap: 'wrap' } },
        h('div', { style: { width: '260px' } }, search),
        h('div.select-wrap', { style: { width: '160px' } }, statusSel, icon('expand_more', 20)),
        chip(s.outsidePatients, outsideOnly, () => { outsideOnly = !outsideOnly; load(); }, 'directions_walk_rounded'),
        button(tr('Excel', 'تصدير Excel'), { kind: 'save', small: true, icon: 'table_view_outlined', onClick: () => list && list.length && csv() }),
        button(s.newInvoice, { small: true, icon: 'add_rounded', onClick: () => startNewInvoice(ctx.openScreen, load) }))),
    body)));
  function draw() {
    const act = (cls, label, fn) => h(`button.rx-act.${cls}`, { type: 'button', onclick: (ev) => { ev.stopPropagation(); fn(); } }, label);
    put(body,
      error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error))
        : list == null ? spinner()
          : !list.length ? h('div', { style: { height: '300px' } }, emptyState('receipt_long_outlined', s.noInvoices, s.noInvoicesHint))
            : [
              !hasMore ? h('div.muted', { style: { fontWeight: 700, fontSize: '13px', margin: '0 4px 10px' } }, s.invoicesSummary(list.length, money(list.filter((i) => i.status !== 'cancelled').reduce((n, i) => n + balance(i), 0)))) : null,
              h('div.rx-table-wrap', h('table.rx-table', { style: { minWidth: '940px' } },
                h('thead', h('tr', [s.invoiceNumberLabel, tr('Date and time', 'التاريخ والوقت'), s.patientName, s.doctor, tr('Services', 'الخدمات الطبية'), tr('Net', 'الصافي'), s.balanceLabel, s.status, tr('Actions', 'الإجراءات')].map((x) => h('th', x)))),
                h('tbody', list.map((i) => h(`tr.click${i.status === 'cancelled' ? '.rx-cancelled' : ''}`, { onclick: () => open(i) },
                  h('td', h('b', { dir: 'ltr', style: { color: 'var(--brand)' } }, i.number)),
                  h('td', { dir: 'ltr', style: { whiteSpace: 'nowrap', fontSize: '12.5px' } }, fmtDateTime(i.createdAt)),
                  h('td', h('b', i.patientName || i.pid), h('div.muted', { style: { fontSize: '11.5px' } }, i.isOutside ? s.outsidePatient : i.pid)),
                  h('td.muted', i.patientDoctor || '—'),
                  h('td.muted.rx-drugs-cell', (i.items || []).map((x) => x.description).join('، ') || '—'),
                  h('td', h('b', money(i.total))),
                  h('td', { style: { color: balance(i) > 0 && i.status !== 'cancelled' ? 'var(--surgery)' : 'var(--text-muted)', fontWeight: 700 } }, i.status === 'cancelled' ? '—' : money(balance(i))),
                  h('td', statusBadge(s.invoiceStatus(i.status), invoiceTone(i.status), { dense: true })),
                  h('td.rx-actions', act('blue', tr('Open', 'فتح'), () => open(i)), i.status !== 'cancelled' ? act('amber', tr('Print', 'طباعة'), () => reprint(i)) : null)))))),
              h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(list.length, total)), hasMore ? button(s.loadMore, { kind: 'outlined', small: true, onClick: more }) : null),
            ]);
  }
  draw();
  load();
}

// ------------------------------------------------------------- one invoice
function invoicePage(el, ctx) {
  let inv = null;
  let error = null;
  let settings = { usdRate: 0 };
  let paymentOpened = false;
  const role = state.user.role;
  const head = h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close(true) }), h('h1', s.invoice), h('div.head-actions'));
  const body = h('div', { style: { maxWidth: '820px', margin: '0 auto', padding: '16px 16px 96px', display: 'flex', flexDirection: 'column', gap: '12px' } }, spinner());
  const fabHost = h('div');
  el.append(head, body, fabHost);

  const isInsured = () => inv.insuranceCompanyId != null;
  const patientShare = () => inv.total - (inv.insuranceShare || 0);
  const patientBalance = () => patientShare() - (inv.paid - (inv.insurancePaid || 0));
  const insuranceBalance = () => (inv.insuranceShare || 0) - (inv.insurancePaid || 0);
  const editable = () => inv.status !== 'cancelled' && inv.paid === 0 && !inv.changePending;
  const canTakePayment = () => inv.status !== 'cancelled' && balance(inv) > 0 && !inv.isOpen && inv.discountStatus !== 'pending' && !inv.changePending;

  async function load() {
    try { inv = await api.get(`/api/billing/invoices/${ctx.params.id}`); error = null; } catch (e) { error = e.message; }
    try { settings = await api.get('/api/money/settings'); } catch { /* defaults */ }
    draw();
    if (ctx.params.openPayment && !paymentOpened && inv && canTakePayment()) { paymentOpened = true; recordPayment(); }
  }

  async function recordPayment() {
    let payer = isInsured() && patientBalance() <= 0 ? 'insurance' : 'patient';
    const due = (p) => (!isInsured() ? balance(inv) : p === 'insurance' ? insuranceBalance() : patientBalance());
    let method = payer === 'insurance' ? 'transfer' : 'cash';
    let currency = 'IQD';
    const rate = settings.usdRate || 0;
    const amount = h('input.box', { type: 'text', inputMode: 'decimal' });
    amount.value = moneyInput(due(payer));
    const note = field(s.noteOptional);
    const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
    const dueLine = h('div.muted', { style: { fontWeight: 700 } });
    const helper = h('div.muted', { style: { fontSize: '12px' } });
    const typed = () => {
      if (currency === 'IQD') return parseMoney(amount.value);
      const cents = parseMoney(amount.value, 2);
      return cents == null ? null : Math.round(cents * rate / 100);
    };
    const segs = h('div', { style: { display: 'flex', flexDirection: 'column', gap: '8px' } });
    const draw = () => {
      dueLine.textContent = `${s.balanceDue}: ${money(due(payer))}`;
      helper.textContent = currency === 'USD' ? `${s.usdRateLine(String(rate))}${typed() == null ? '' : `  ·  ${money(typed())}`}` : '';
      const seg = (opts, cur, on) => h('div.segmented.full', opts.map(([v, label, ic]) => h(`button.seg${cur === v ? '.on' : ''}`, { type: 'button', onclick: () => { on(v); draw(); } }, ic ? icon(ic, 18) : null, label)));
      put(segs, 
        isInsured() ? seg([['patient', s.payerLabel('patient')], ['insurance', s.payerLabel('insurance')]], payer, (v) => { payer = v; amount.value = moneyInput(due(payer)); if (payer === 'insurance') method = 'transfer'; }) : '',
        rate > 0 ? seg([['IQD', s.currencyName('IQD')], ['USD', s.currencyName('USD')]], currency, (v) => { currency = v; amount.value = currency === 'IQD' ? moneyInput(due(payer)) : moneyInput(Math.floor(due(payer) * 100 / rate), 2); }) : '');
      put(methods, ...[['cash', 'payments_outlined'], ['card', 'credit_card_rounded'], ['transfer', 'account_balance_outlined']].map(([v, ic]) => h(`button.seg${method === v ? '.on' : ''}`, { type: 'button', onclick: () => { method = v; draw(); } }, icon(ic, 18), s.paymentMethod(v))));
    };
    const methods = h('div.segmented.full');
    amount.addEventListener('input', () => { err.hidden = true; draw(); });
    draw();
    const result = await dialog({
      title: s.recordPayment,
      content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '10px' } },
        segs, dueLine,
        h('label.labeled', h('span.labeled-label', `${s.amount} (${currency === 'USD' ? 'USD' : state.branding.currency})`), h('div', { style: { display: 'flex', gap: '6px' } }, amount, button(s.fullBalance, { kind: 'text', small: true, onClick: () => { currency = 'IQD'; amount.value = moneyInput(due(payer)); draw(); } }))),
        helper, methods, note, err),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.save, {
        onClick: () => {
          const v = typed();
          if (v == null || v <= 0) { err.textContent = s.invalidAmount; err.hidden = false; return; }
          if (v > due(payer)) { err.textContent = s.amountOverBalance; err.hidden = false; return; }
          close([currency === 'USD' ? parseMoney(amount.value, 2) / 100 : v, method, note.input.value.trim() || null]);
        },
      })],
    });
    if (!result) return;
    try {
      inv = await api.post(`/api/billing/invoices/${inv.id}/payments`, { amount: result[0], method: result[1], payer, ...(currency !== 'IQD' ? { currency } : {}), ...(result[2] ? { note: result[2] } : {}) });
      draw();
      const paid = inv.payments[inv.payments.length - 1];
      toast(s.paymentRecorded, 'success');
      if (paid) receiptOffer(paid);
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }

  // The app's snackbar action "Print receipt".
  function receiptOffer(p) {
    const bar = h('div.toast.toast-success', { style: { position: 'fixed', bottom: '24px', insetInlineStart: '50%', transform: 'translateX(-50%)', zIndex: 1000 } }, icon('check_circle_rounded', 20), h('span', s.paymentRecorded),
      h('button.btn.btn-text.btn-sm', { type: 'button', style: { color: '#5EEAD4' }, onclick: () => { bar.remove(); printReceipt(inv, p); } }, s.printReceipt));
    document.body.append(bar);
    setTimeout(() => bar.remove(), 8000);
  }

  async function cancelInvoice() {
    const why = await askReason({ title: s.cancelInvoice, body: s.cancelInvoiceBody, action: s.cancelInvoice });
    if (!why) return;
    try { inv = await api.post(`/api/billing/invoices/${inv.id}/cancel`, { reason: why }); draw(); } catch (e) { if (e instanceof ApprovalPending) { sentForApproval(); load(); } else toast(s.actionFailed(e.message), 'error'); }
  }
  async function reverse(p) {
    const why = await askReason({ title: s.reversePayment, body: s.reversePaymentBody, action: s.reversePayment });
    if (!why) return;
    try { inv = await api.post(`/api/billing/payments/${p.id}/reverse`, { reason: why }); draw(); } catch (e) { if (e instanceof ApprovalPending) { sentForApproval(); load(); } else toast(s.actionFailed(e.message), 'error'); }
  }
  async function decide(ok) {
    try { inv = await api.post(`/api/billing/invoices/${inv.id}/discount`, { decision: ok ? 'approve' : 'refuse' }); draw(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }

  function draw() {
    if (error && !inv) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (!inv) return;
    head.querySelector('h1').textContent = inv.number;
    const actions = head.querySelector('.head-actions');
    put(actions, 
      iconButton('print_outlined', { title: s.printInvoice, onClick: () => printInvoice(inv) }),
      editable() ? iconButton('edit_outlined', { title: s.edit, onClick: () => ctx.openScreen('invoice-form', { pid: inv.pid, patientName: inv.patientName, existing: inv, onClose: async (result) => { await load(); if (result === 'pay' && inv && canTakePayment()) recordPayment(); } }) }) : null,
      editable() ? iconButton('more_vert_rounded', { title: s.cancelInvoice, onClick: cancelInvoice }) : null);
    put(fabHost, canTakePayment() ? fab(s.recordPayment, 'payments_outlined', recordPayment) : '');
    const tone = invoiceTone(inv.status);
    const cancelled = inv.status === 'cancelled';
    put(body, 
      h('div.card.card-pad', { style: { display: 'flex', gap: '12px', alignItems: 'center' } },
        h('div', { style: { flex: 1, minWidth: 0 } },
          h('div', { style: { fontSize: '19px', fontWeight: 800 } }, inv.patientName || inv.pid),
          h('div.muted', { style: { fontSize: '12.5px' } }, [inv.isOutside ? s.outsidePatient : `${s.patientId}: ${inv.pid}`, inv.patientDoctor ? s.drName(inv.patientDoctor) : null, inv.patientRoom ? s.roomFloorShort(inv.patientRoom, inv.patientFloor) : null, inv.patientPhone, fmtDateTime(inv.createdAt)].filter(Boolean).join('  ·  ')),
          h('div.faint', { style: { fontSize: '12px' } }, s.issuedBy(inv.createdBy))),
        h('div', { style: { display: 'flex', flexDirection: 'column', alignItems: 'flex-end', gap: '4px' } }, h('div', { style: { fontSize: '19px', fontWeight: 800 } }, money(inv.total)), statusBadge(s.invoiceStatus(inv.status), tone))),
      inv.isOpen && !cancelled ? h('div', { style: { color: 'var(--brand)', fontWeight: 700 } }, s.openInvoiceNoPayment) : null,
      inv.discountStatus === 'pending' && !cancelled ? h('div.card.card-pad', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } },
        icon('hourglass_top_rounded', 22, 'var(--surgery)'),
        h('b', `${s.discountStatus('pending')}: ${money(inv.discount)}${inv.discountReason ? ` — ${inv.discountReason}` : ''}`),
        h('span.muted', { style: { fontSize: '12.5px' } }, s.paymentsWaitForApproval),
        role === 'Admin' ? [button(s.refuse, { kind: 'outlined', onClick: () => decide(false) }), button(s.approve, { onClick: () => decide(true) })] : null) : null,
      inv.changePending && !cancelled ? appAlert({ kind: 'warning', icon: 'hourglass_top_rounded', text: s.changeWaitingBanner(inv.changeKind || 'invoice_edit', inv.changeBy || '') }) : null,
      cancelled ? h('div', { style: { color: 'var(--surgery)', fontWeight: 700 } }, s.cancelledBy(inv.cancelledBy || '', inv.cancelReason || ''))
        : !editable() && !inv.changePending ? h('div.muted', { style: { fontSize: '12.5px' } }, s.invoiceLockedHint) : null,
      sectionCard({
        title: s.items, icon: 'list_alt_rounded',
        children: [
          (inv.items || []).map((i) => h('div', { style: { display: 'flex', gap: '8px', padding: '6px 0' } },
            h('div', { style: { flex: 1 } }, h('b', i.qty > 1 ? `${i.description}  × ${i.qty}` : i.description), i.auto ? h('div.muted', { style: { fontSize: '12px' } }, i.autoEdited ? `${s.autoLine} · ${s.autoEditedLine}` : s.autoLine) : null),
            h('b', money(i.qty * i.unitPrice)))),
          h('hr.hr'),
          infoRow(s.subtotal, money(inv.subtotal), { numeric: true }),
          inv.discount > 0 ? infoRow(s.discount, `- ${money(inv.discount)}${inv.discountReason ? ` (${inv.discountReason})` : ''}${inv.discountStatus === 'refused' ? ` · ${s.discountStatus('refused')}` : ''}`, { numeric: true }) : null,
          infoRow(s.total, money(inv.total), { numeric: true }),
          infoRow(s.paidAmount, money(inv.paid), { numeric: true, color: 'var(--success)' }),
          infoRow(s.balanceDue, money(balance(inv)), { numeric: true, color: balance(inv) > 0 && !cancelled ? 'var(--surgery)' : null }),
          inv.notes ? infoRow(s.notes, inv.notes) : null,
        ],
      }),
      isInsured() ? sectionCard({
        title: s.insurance, icon: 'health_and_safety_outlined',
        children: [
          infoRow(s.insuranceCompany, inv.insuranceCompanyName), infoRow(s.policyNumber, inv.policyNumber),
          infoRow(s.insuranceShare, money(inv.insuranceShare), { numeric: true }),
          infoRow(s.insuranceBalance, money(insuranceBalance()), { numeric: true, color: insuranceBalance() > 0 && !cancelled ? 'var(--surgery)' : null }),
          h('hr.hr'),
          infoRow(s.patientShare, money(patientShare()), { numeric: true }),
          infoRow(s.patientBalance, money(patientBalance()), { numeric: true, color: patientBalance() > 0 && !cancelled ? 'var(--surgery)' : null }),
        ],
      }) : null,
      sectionCard({
        title: s.payments, icon: 'payments_outlined',
        children: !(inv.payments || []).length ? h('div.faint', { style: { fontSize: '13px' } }, s.noPayments)
          : inv.payments.map((p) => {
            const reversal = p.reversalOf != null;
            return h('div.pay-row',
              icon(reversal ? 'undo_rounded' : p.method === 'card' ? 'credit_card_rounded' : 'payments_outlined', 22, reversal || p.reversed ? 'var(--surgery)' : 'var(--success)'),
              h('div', { style: { flex: 1, minWidth: 0 } },
                h('b', { style: { textDecoration: p.reversed ? 'line-through' : null } }, p.currency === 'USD' ? `${usdText(p.amountCur)}  (${money(p.amount)})` : money(p.amount)),
                h('div.muted', { style: { fontSize: '12.5px' } }, [reversal ? s.reversalTag : null, p.reversed ? s.reversedTag : null, isInsured() ? s.payerLabel(p.payer) : null, s.paymentMethod(p.method), p.currency === 'USD' ? s.usdRateLine(String(p.rate)) : null, fmtDateTime(p.receivedAt), s.byUser(p.receivedBy), p.note, p.reason].filter(Boolean).join('  ·  '))),
              ['Admin', 'Billing'].includes(role) && !reversal && !p.reversed && p.id != null ? iconButton('undo_rounded', { title: s.reversePayment, onClick: () => reverse(p) }) : null,
              !reversal ? iconButton('receipt_outlined', { title: s.printReceipt, onClick: () => printReceipt(inv, p) }) : null);
          }),
      }),
      (inv.history || []).length ? sectionCard({
        title: s.history, icon: 'history_rounded',
        children: inv.history.map((x) => h('div.muted', { style: { fontSize: '12.5px', padding: '4px 0' } }, `${fmtDateTime(x.timestamp)}  ·  ${s.billingAction(x.action)}${x.details ? ` — ${x.details}` : ''}  ·  ${s.byUser(x.username)}`)),
      }) : null);
  }

  load();
}
