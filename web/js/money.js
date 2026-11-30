// The money desk's dialog (money_widgets.dart showCashDialog): an amount
// in IQD or USD, the method, and a note or reason.
import { s } from './i18n.js';
import { h, button, dialog } from './ui.js';
import { money, state } from './state.js';
import { parseMoney } from './screens/billing.js';

/** Resolves {amount, currency, method, text} or null. */
export function cashDialog({ title, suggested, max, usdRate = 0, reasonRequired = false, allowTransfer = true, info }) {
  let currency = 'IQD';
  let method = 'cash';
  const amount = h('input', { type: 'text', inputMode: 'decimal', placeholder: ' ', value: suggested == null ? '' : String(suggested) });
  const text = h('input', { type: 'text', placeholder: ' ' });
  const err = h('div', { style: { color: 'var(--surgery)' }, hidden: true });
  const helper = h('div.muted', { style: { fontSize: '12px', marginTop: '4px' } });
  const suffix = h('span.field-suffix');
  const curSeg = h('div.segmented.full');
  const methodSeg = h('div.segmented.full');
  const iqdValue = () => {
    if (currency === 'IQD') return parseMoney(amount.value);
    const cents = parseMoney(amount.value, 2);
    return cents == null ? null : Math.round((cents * usdRate) / 100);
  };
  const draw = () => {
    suffix.textContent = currency === 'USD' ? 'USD' : state.branding.currency;
    const v = iqdValue();
    helper.textContent = currency === 'USD' ? `${s.usdRateLine(String(usdRate))}${v == null ? '' : `  ·  ${money(v)}`}` : '';
    helper.hidden = currency !== 'USD';
    curSeg.replaceChildren(...['IQD', 'USD'].map((c) => h(`button.seg${currency === c ? '.on' : ''}`, { type: 'button', onclick: () => { currency = c; amount.value = ''; draw(); } }, s.currencyName(c))));
    methodSeg.replaceChildren(...['cash', 'card', ...(allowTransfer ? ['transfer'] : [])].map((m) => h(`button.seg${method === m ? '.on' : ''}`, { type: 'button', onclick: () => { method = m; draw(); } }, s.paymentMethod(m))));
  };
  amount.addEventListener('input', () => { err.hidden = true; draw(); });
  draw();
  return dialog({
    title,
    content: () => h('div', { style: { width: '400px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '14px', paddingTop: '6px' } },
      info ? h('b.muted', info) : null,
      usdRate > 0 ? curSeg : null,
      h('div', h('label.field.has-suffix', amount, h('span.field-label', s.amount), suffix), helper),
      methodSeg,
      h('label.field', text, h('span.field-label', reasonRequired ? s.reason : s.noteOptional)),
      err),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.save, {
      onClick: () => {
        const v = iqdValue();
        const t = text.value.trim();
        const fail = (m) => { err.textContent = m; err.hidden = false; };
        if (v == null || v <= 0) return fail(s.invalidAmount);
        if (max != null && v > max) return fail(s.amountOverBalance);
        if (reasonRequired && !t) return fail(s.reasonRequired);
        close({ amount: currency === 'IQD' ? v : parseMoney(amount.value, 2) / 100, currency, method, text: t || null });
      },
    })],
  });
}
