// A patient's stay account (patient_account_screen.dart): charges,
// deposits and refunds, using a deposit, making the stay final, letting a
// patient who owes leave, the clearance and the statement.
import { api, ApprovalPending } from '../api.js';
import { s, fmtDate, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, spinner } from '../ui.js';
import { money, state } from '../state.js';
import { sectionCard, infoRow, statusBadge } from './patient_detail.js';
import { askReason, sentForApproval } from '../kit.js';
import { cashDialog } from '../money.js';
import { usdText, printStatement } from '../print/billing.js';
import { printDepositReceipt, printRefundReceipt, printClearanceSlip } from '../print/money.js';

const cashText = (e) => (e.currency === 'USD' ? `${usdText(e.amountCur)} (${money(e.amount)})` : money(e.amount));

export async function openStatement(pid) {
  try { printStatement(await api.get('/api/billing/statement', { pid })); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
}

export async function openClearance(pid) {
  try {
    const c = await api.get(`/api/money/patients/${encodeURIComponent(pid)}/clearance`);
    if (!c.cleared) return toast(s.notCleared, 'warning');
    printClearanceSlip(c);
  } catch (e) { toast(s.actionFailed(e.message), 'error'); }
}

export function render(el, ctx) {
  const pid = ctx.params.pid;
  let a = null;
  let settings = { usdRate: 0 };
  let error = null;
  let working = false;
  const moneyRole = ['Admin', 'Billing'].includes(state.user.role);
  const actions = h('div.head-actions');
  const body = h('div', { style: { flex: 1 } }, spinner());
  const bar = h('div.inv-bottom', { style: { justifyContent: 'flex-end' } });
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.stayAccount), actions), body, bar);
  const name = () => a?.patientName || ctx.params.patientName || pid;
  const base = `/api/money/patients/${encodeURIComponent(pid)}`;

  async function load() {
    try { [a, settings] = await Promise.all([api.get(`${base}/account`), api.get('/api/money/settings')]); error = null; } catch (e) { error = e.message; }
    draw();
  }
  async function run(fn) {
    working = true; draw();
    try { await fn(); } catch (e) { if (e instanceof ApprovalPending) sentForApproval(); else toast(s.actionFailed(e.message), 'error'); }
    working = false;
    await load();
  }
  const owed = () => a.owed;
  const refundable = () => (a.net >= 0 ? 0 : Math.min(-a.net, a.depositBalance));

  async function takeDeposit() {
    const input = await cashDialog({ title: s.takeDeposit, usdRate: settings.usdRate || 0 });
    if (!input) return;
    run(async () => {
      const d = await api.post(`${base}/deposits`, { amount: input.amount, currency: input.currency, method: input.method, ...(input.text ? { note: input.text } : {}) });
      const t = toast(`${s.depositTaken} · ${d.number}`, 'success', { duration: 8000, action: s.printReceipt, onAction: () => printDepositReceipt(d, name()) });
      return t;
    });
  }
  async function useDeposit() {
    const payable = a.invoices.filter((i) => !i.isOpen && i.discountStatus !== 'pending' && i.patientBalance > 0 && i.status !== 'cancelled');
    if (!payable.length) return toast(s.nothingOwed);
    const suggest = (i) => Math.min(i.patientBalance, a.depositBalance);
    const sel = h('select', payable.map((i) => h('option', { value: i.id }, `${i.number} · ${money(i.patientBalance)}`)));
    const amount = h('input', { type: 'text', inputMode: 'numeric', placeholder: ' ', value: String(suggest(payable[0])) });
    sel.onchange = () => { amount.value = String(suggest(payable.find((i) => String(i.id) === sel.value))); };
    const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
    const picked = await dialog({
      title: s.useDeposit,
      content: () => h('div', { style: { width: '400px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '14px' } },
        h('div', `${s.onDeposit}: ${money(a.depositBalance)}`),
        h('label.field.field-select', sel, h('span.field-label', s.invoice), h('span.field-caret', icon('expand_more', 20))),
        h('label.field', amount, h('span.field-label', s.amount)), err),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.save, {
        onClick: () => {
          const inv = payable.find((i) => String(i.id) === sel.value);
          const v = parseInt(amount.value.trim().replace(/,/g, ''), 10);
          if (!v || v <= 0 || v > inv.patientBalance || v > a.depositBalance) { err.textContent = s.invalidAmount; err.hidden = false; } else close([inv, v]);
        },
      })],
    });
    if (picked) run(() => api.post(`${base}/apply-deposit`, { invoiceId: picked[0].id, amount: picked[1] }));
  }
  async function refund() {
    const input = await cashDialog({ title: s.refundDeposit, suggested: refundable(), max: refundable(), usdRate: settings.usdRate || 0, reasonRequired: true, info: `${s.onDeposit}: ${money(a.depositBalance)}` });
    if (!input) return;
    run(async () => {
      const r = await api.post(`${base}/refunds`, { amount: input.amount, currency: input.currency, method: input.method, reason: input.text });
      printRefundReceipt(r, name());
    });
  }
  async function finalize() {
    const ok = await dialog({ title: s.makeFinalQ, content: () => h('div', { style: { maxWidth: '420px' } }, s.makeFinalBody), actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.makeFinal, { onClick: () => close(true) })] });
    if (ok) run(() => api.post(`${base}/finalize`, {}));
  }
  async function allowDischarge() {
    const why = await askReason({ title: s.allowDischarge, body: s.dischargeBlockedBody(money(a.net)), action: s.allowDischarge });
    if (why) run(async () => { await api.post(`${base}/discharge-approval`, { reason: why }); toast(s.dischargeAllowed, 'success'); });
  }

  const figure = (label, value, color) => h('div.money-figure', h('div.muted', { style: { fontSize: '12px' } }, label), h('b', { style: { color, fontSize: '15px' } }, value));

  function draw() {
    put(actions,
      a && a.net <= 0 ? iconButton('verified_outlined', { title: s.printClearance, onClick: () => openClearance(pid) }) : null,
      a ? iconButton('summarize_outlined', { title: s.printStatement, onClick: () => openStatement(pid) }) : null);
    if (!a) { put(bar); return put(body, error ? h('div.empty', s.couldNotLoad(error)) : spinner()); }
    const b = (label, ic, fn, kind = 'outlined') => { const x = button(label, { kind, icon: ic, onClick: fn }); x.disabled = working; return x; };
    put(bar, h('div.inv-buttons', { style: { justifyContent: 'flex-end', flex: 1 } },
      moneyRole && !a.discharged && a.net > 0 ? b(s.allowDischarge, 'door_front_door_outlined', allowDischarge) : null,
      moneyRole && a.openInvoiceId != null ? b(s.makeFinal, 'lock_outline_rounded', finalize) : null,
      moneyRole && refundable() > 0 ? b(s.refundDeposit, 'undo_rounded', refund) : null,
      moneyRole && a.depositBalance > 0 && owed() > 0 ? b(s.useDeposit, 'swap_horiz_rounded', useDeposit) : null,
      b(s.takeDeposit, 'savings_outlined', takeDeposit, 'primary')));
    const openInvoice = (id) => ctx.openScreen('invoice', { id, onClose: load });
    put(body, h('div', { style: { maxWidth: '860px', margin: '0 auto', padding: '20px', display: 'flex', flexDirection: 'column', gap: '12px', opacity: working ? 0.6 : 1 } },
      h('div', h('div', { style: { fontSize: '19px', fontWeight: 800 } }, name()),
        h('div.muted', { style: { fontSize: '12.5px' } }, [`${s.patientId}: ${a.pid}`, a.doctorName ? s.drName(a.doctorName) : null].filter(Boolean).join('  ·  '))),
      h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px' } },
        figure(s.charges, money(a.charges)), figure(s.paidAmount, money(a.paid), 'var(--success)'), figure(s.onDeposit, money(a.depositBalance)),
        a.insuranceOwed > 0 ? figure(s.insuranceOwes, money(a.insuranceOwed)) : null,
        a.net > 0 ? figure(s.stillOwesAfterDeposit, money(a.net), 'var(--surgery)') : a.net < 0 ? figure(s.leftOnDeposit, money(-a.net), 'var(--success)') : figure(s.balanceDue, s.nothingOwed, 'var(--success)')),
      a.insuranceOwed > 0 ? h('div.muted', { style: { fontSize: '12px' } }, s.insuranceDoesNotBlock) : null,
      a.openInvoiceId != null ? sectionCard({
        title: s.openStayInvoice, icon: 'hotel_outlined',
        trailing: moneyRole ? button(s.edit, { kind: 'text', small: true, onClick: () => openInvoice(a.openInvoiceId) }) : null,
        children: [
          h('div.muted', { style: { fontSize: '12.5px', marginBottom: '8px' } }, s.openStayHint),
          (a.openLines || []).map((l) => h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center', padding: '4px 0' } },
            h('span', { style: { flex: 1, fontWeight: 600 } }, l.qty > 1 ? `${l.description}  × ${l.qty}` : l.description),
            l.auto ? statusBadge(s.autoLine, 'brand') : null,
            h('b', money(l.lineTotal ?? l.qty * l.unitPrice)))),
          h('hr.divider'),
          infoRow(s.total, money((a.openLines || []).reduce((n, l) => n + (l.lineTotal ?? l.qty * l.unitPrice), 0))),
        ],
      }) : null,
      sectionCard({
        title: s.tabInvoices, icon: 'receipt_long_outlined',
        children: !a.invoices.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noInvoices) : a.invoices.map((i) => h('div', { style: { display: 'flex', gap: '8px', padding: '6px 0', cursor: moneyRole ? 'pointer' : null }, onclick: moneyRole ? () => openInvoice(i.id) : null },
          h('div', { style: { flex: 1 } }, h('b', i.number), h('div.muted', { style: { fontSize: '12.5px' } }, [fmtDate(i.createdAt), i.isOpen ? s.openInvoiceTag : s.invoiceStatus(i.status), i.discountStatus === 'pending' ? s.awaitingApproval : null].filter(Boolean).join('  ·  '))),
          h('div', { style: { textAlign: 'end' } }, h('b', money(i.total)), i.patientBalance > 0 ? h('div', { style: { color: 'var(--surgery)', fontSize: '12px' } }, s.owesAmount(money(i.patientBalance))) : null))),
      }),
      sectionCard({
        title: s.deposits, icon: 'savings_outlined',
        children: [
          !a.deposits.length && !a.refunds.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noEntries) : null,
          a.deposits.map((d) => h('div', { style: { display: 'flex', gap: '12px', alignItems: 'center', padding: '6px 0' } },
            icon('south_west_rounded', 22, 'var(--success)'),
            h('div', { style: { flex: 1, minWidth: 0 } }, h('b', `${d.number}  ·  ${cashText(d)}`), h('div.muted', { style: { fontSize: '12.5px' } }, [s.paymentMethod(d.method), fmtDateTime(d.receivedAt), s.byUser(d.receivedBy), d.note].filter(Boolean).join('  ·  '))),
            iconButton('receipt_outlined', { title: s.printReceipt, onClick: () => printDepositReceipt(d, name()) }))),
          a.refunds.map((r) => h('div', { style: { display: 'flex', gap: '12px', alignItems: 'center', padding: '6px 0' } },
            icon('north_east_rounded', 22, 'var(--surgery)'),
            h('div', { style: { flex: 1, minWidth: 0 } }, h('b', `${r.number}  ·  -${cashText(r)}`), h('div.muted', { style: { fontSize: '12.5px' } }, [s.paymentMethod(r.method), fmtDateTime(r.refundedAt), s.byUser(r.refundedBy), r.reason].filter(Boolean).join('  ·  '))),
            iconButton('receipt_outlined', { title: s.printReceipt, onClick: () => printRefundReceipt(r, name()) }))),
        ],
      })));
  }
  load();
}
