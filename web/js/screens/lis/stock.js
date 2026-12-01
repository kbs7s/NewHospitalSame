// "Reagent, kit & consumable lot inventory" (stock, minimum, expiry, use
// and stock-in) beside the lab's patient billing ledger (the fee of each
// sample and whether it was paid). The hospital's invoices stay in Billing.
import { api } from '../../api.js';
import { h, put, toast, spinner, dialog, button } from '../../ui.js';
import { money } from '../../state.js';
import { tr, card, table, field, input, when } from './common.js';

const today = () => new Date().toISOString().slice(0, 10);
const soon = (d) => d && d <= new Date(Date.now() + 30 * 864e5).toISOString().slice(0, 10);

export function page(L) {
  let items = null;
  let samples = null;
  let unpaidOnly = false;
  const host = h('div.lis-grid2');

  async function load() {
    try {
      const [i, s] = await Promise.all([api.get('/api/lis/inventory'), api.get('/api/lis/samples', { limit: '300' })]);
      items = i; samples = s.filter((x) => !x.legacy && x.status !== 'Rejected');
    } catch (e) { items = items || []; samples = samples || []; toast(e.message, 'error'); }
    draw();
  }

  async function edit(it) {
    const f = { code: input(it?.code || '', { dir: 'ltr' }), name: input(it?.name || ''), lot: input(it?.lot || '', { dir: 'ltr' }), expiry: input(it?.expiry || '', { type: 'date' }),
      qty: input(it?.qty ?? 0, { type: 'number', min: '0' }), minQty: input(it?.minQty ?? 0, { type: 'number', min: '0' }), unit: input(it?.unit || '', { placeholder: tr('Boxes, kits, vials…', 'علب، عدة، قناني...') }) };
    const active = h('input', { type: 'checkbox' }); active.checked = it ? it.active : true;
    const ok = await dialog({
      title: it ? tr('Edit stock item', 'تعديل المادة') : tr('Add reagent / consumable lot', 'إضافة كاشف / مادة مستهلكة'),
      content: () => h('div.lis-form', { style: { width: '520px', maxWidth: '100%' } },
        field(tr('Item', 'المادة'), f.name, { req: true, wide: true }), field(tr('Code', 'الرمز'), f.code), field(tr('Lot no.', 'رقم الدفعة'), f.lot), field(tr('Expiry', 'الانتهاء'), f.expiry),
        field(tr('Quantity', 'الكمية'), f.qty), field(tr('Minimum stock', 'الحد الأدنى'), f.minQty), field(tr('Unit', 'الوحدة'), f.unit),
        it ? h('label.lis-check-inline.wide', active, h('span', tr('In use', 'قيد الاستخدام'))) : null),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Save', 'حفظ'), { onClick: () => close(true) })],
    });
    if (!ok) return;
    const body = { ...Object.fromEntries(Object.entries(f).map(([k, e]) => [k, e.value.trim() || null])), qty: Number(f.qty.value) || 0, minQty: Number(f.minQty.value) || 0, active: active.checked };
    try { it ? await api.put(`/api/lis/inventory/${it.id}`, body) : await api.post('/api/lis/inventory', body); load(); L.refreshSummary(); } catch (e) { toast(e.message, 'error'); }
  }

  async function move(it, delta) {
    if (delta > 0) {
      const n = input('', { type: 'number', min: '1' });
      const ok = await dialog({ title: tr(`Stock in — ${it.name}`, `إدخال مخزون — ${it.name}`), content: () => h('div', { style: { width: '320px' } }, field(tr('Quantity received', 'الكمية المستلمة'), n)),
        actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Add', 'إضافة'), { onClick: () => close(true) })] });
      if (!ok) return;
      delta = Number(n.value) || 0;
      if (delta <= 0) return;
    }
    try { await api.post(`/api/lis/inventory/${it.id}/move`, { delta }); load(); L.refreshSummary(); } catch (e) { toast(e.message, 'error'); }
  }

  async function bill(x, patch) {
    try { await api.put(`/api/lis/samples/${x.id}/billing`, patch); load(); } catch (e) { toast(e.message, 'error'); }
  }
  async function invoice(x) {
    try { const out = await api.post(`/api/lis/samples/${x.id}/invoice`, {}); toast(tr(`Invoice ${out.invoiceNumber} made`, `أُنشئت الفاتورة ${out.invoiceNumber}`), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
  }
  async function setFee(x) {
    const n = input(x.fee ?? '', { type: 'number', min: '0', dir: 'ltr' });
    const ok = await dialog({ title: tr(`Amount — ${x.sampleId}`, `المبلغ — ${x.sampleId}`), content: () => h('div', { style: { width: '320px' } }, field(tr('Net amount', 'المبلغ الصافي'), n)),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Save', 'حفظ'), { onClick: () => close(true) })] });
    if (ok) bill(x, { fee: n.value.trim() === '' ? null : Number(n.value) });
  }

  function draw() {
    if (items == null) return put(host, spinner());
    const collected = samples.filter((x) => x.paid).reduce((a, x) => a + (x.fee || 0), 0);
    const owed = samples.filter((x) => !x.paid).reduce((a, x) => a + (x.fee || 0), 0);
    const tg = h('input', { type: 'checkbox' }); tg.checked = unpaidOnly; tg.onchange = () => { unpaidOnly = tg.checked; draw(); };
    put(host,
      card(tr('Reagent, kit & consumable lot inventory', 'مخزون الكواشف والعدد والمستهلكات'), {
        sub: tr('Stock levels, minimum thresholds and lot expiry warnings', 'مستويات المخزون والحد الأدنى وتنبيهات انتهاء الدفعات'),
        actions: h('button.lis-btn.blue', { type: 'button', onclick: () => edit(null) }, tr('+ Stock item', '+ مادة')),
      }, table([tr('Item / lot', 'المادة / الدفعة'), tr('Expiry', 'الانتهاء'), tr('Stock', 'المخزون'), tr('Status', 'الحالة'), tr('Use / stock in', 'صرف / إدخال')],
        items.map((it) => {
          const low = it.qty <= it.minQty;
          const exp = it.expiry && it.expiry < today();
          return {
            cls: low || exp ? 'lis-row-red' : '',
            cells: [
              h('button.lis-plain', { type: 'button', onclick: () => edit(it) }, h('b', it.name), h('div.lis-sub.lis-mono', { dir: 'ltr' }, [it.code, it.lot ? `Lot: ${it.lot}` : null].filter(Boolean).join(' | '))),
              h(`span.lis-mono${exp ? '.red-text' : soon(it.expiry) ? '.amber-text' : ''}`, { dir: 'ltr' }, it.expiry || '—'),
              h('b', `${it.qty} ${it.unit || ''}`),
              exp ? h('span.lis-badge.red', tr('Expired', 'منتهية')) : low ? h('span.lis-badge.red', tr('Low stock alert', 'تنبيه نقص المخزون')) : soon(it.expiry) ? h('span.lis-badge.amber', tr('Expires soon', 'تنتهي قريباً')) : h('span.lis-badge.green', tr('Adequate', 'كافٍ')),
              h('div.lis-row-acts', h('button.lis-mini', { type: 'button', disabled: it.qty < 1, onclick: () => move(it, -1) }, tr('−1 use', '−1 صرف')), h('button.lis-mini.blue', { type: 'button', onclick: () => move(it, 1) }, tr('+ in', '+ إدخال'))),
            ],
          };
        }), { empty: tr('No stock items yet', 'لا توجد مواد بعد') })),
      card(tr('Patient billing ledger', 'سجل حسابات المرضى'), {
        sub: tr('Each sample is priced from the price list and invoiced for the cashier; Billing takes the payment', 'كل عينة تُسعّر من قائمة الأسعار وتُصدر فاتورتها للمحاسب؛ والدفع في قسم الحسابات'),
        actions: h('div.lis-money', h('div', tr('Collected', 'المحصّل'), h('b.green-text', money(collected))), h('div', tr('Outstanding', 'غير المدفوع'), h('b.amber-text', money(owed)))),
      }, h('label.lis-check-inline', tg, h('span', tr('Unpaid only', 'غير المدفوع فقط'))),
      table([tr('Sample', 'العينة'), tr('Patient & category', 'المريض والفئة'), tr('Invoice / amount', 'الفاتورة / المبلغ'), tr('Payment', 'الدفع'), ''],
        samples.filter((x) => !unpaidOnly || !x.paid).slice(0, 150).map((x) => [
          h('div', h('b.lis-mono', { dir: 'ltr' }, x.sampleId), h('div.lis-sub', when(x.createdAt))),
          h('div', h('b', x.patientName), h('div.lis-sub', x.category || '')),
          x.invoiceId ? h('div', h('b.lis-mono', { dir: 'ltr' }, x.invoiceNumber), h('div.lis-sub.lis-mono', { dir: 'ltr' }, money(x.invoiceTotal)))
            : x.orderIds?.length ? h('span.lis-sub', tr('Ward orders: on the stay invoice', 'طلبات الردهة: على فاتورة الرقود'))
            : h('button.lis-plain', { type: 'button', onclick: () => setFee(x) }, h('b.lis-mono', { dir: 'ltr' }, x.fee != null ? money(x.fee) : tr('Set amount', 'تحديد المبلغ'))),
          x.invoiceId ? h(`span.lis-badge.${x.invoiceStatus === 'paid' ? 'green' : x.invoiceStatus === 'cancelled' ? 'slate' : 'amber'}`, ({ paid: tr('Paid', 'مدفوع'), partial: tr('Part paid', 'مدفوع جزئياً'), cancelled: tr('Cancelled', 'ملغاة') })[x.invoiceStatus] || tr('Unpaid', 'غير مدفوع'))
            : x.paid ? h('span.lis-badge.green', tr('Paid', 'مدفوع')) : h('span.lis-badge.amber', tr('Unpaid', 'غير مدفوع')),
          x.invoiceId ? h('span.lis-sub', tr('Paid at the cashier (Billing)', 'يُدفع عند المحاسب')) : x.orderIds?.length ? ''
            : h('div.lis-row-acts', h('button.lis-mini.blue.solid', { type: 'button', onclick: () => invoice(x) }, tr('Make invoice', 'إنشاء فاتورة')),
              h('button.lis-mini', { type: 'button', onclick: () => bill(x, { paid: !x.paid }) }, x.paid ? tr('Mark unpaid', 'غير مدفوع') : tr('Mark paid', 'تم الدفع'))),
        ]), { empty: tr('No samples', 'لا توجد عينات') })));
  }

  draw();
  load();
  return host;
}
