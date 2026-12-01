// "Critical values alert & read-back notification registry": every panic
// value logged at entry, until the clinician who was told and the read-back
// are documented.
import { api } from '../../api.js';
import { h, put, toast, spinner, dialog, button } from '../../ui.js';
import { tr, card, table, input, select, when } from './common.js';

export function page(L) {
  let rows = null;
  let all = false;
  const host = h('div.lis-stack', spinner());

  async function load() {
    try { rows = await api.get('/api/lis/critical', { all: all ? '1' : null }); } catch (e) { rows = []; toast(e.message, 'error'); }
    draw();
  }

  async function document_(c) {
    const who = input(c.doctor || '', { placeholder: tr('Dr. … / charge nurse …', 'د. ... / الممرض المسؤول ...') });
    const how = select([['Phone', tr('Phone call', 'اتصال هاتفي')], ['In person', tr('In person', 'شخصياً')], ['Secure message', tr('Secure message', 'رسالة آمنة')]], 'Phone');
    const rb = h('input', { type: 'checkbox' });
    const ok = await dialog({
      title: tr(`Document read-back — ${c.testName}`, `توثيق الإبلاغ والتكرار — ${c.testName}`),
      content: () => h('div', { style: { width: '460px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '10px' } },
        h('div.lis-crit-val', `${c.testName}: ${c.value}`),
        h('label.lis-field', h('span', tr('Clinician told *', 'الطبيب الذي أُبلغ *')), who),
        h('label.lis-field', h('span', tr('Method', 'الطريقة')), how),
        h('label.lis-check-inline', rb, h('span', tr('The clinician read the value back and it was confirmed', 'كرر الطبيب القيمة وتم التأكيد')))),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Save read-back', 'حفظ التوثيق'), { onClick: () => close(true) })],
    });
    if (!ok) return;
    try { await api.post(`/api/lis/critical/${c.id}/ack`, { contacted: who.value.trim(), method: how.value, readBack: rb.checked }); toast(tr('Read-back documented', 'وُثّق الإبلاغ'), 'success'); L.refreshSummary(); load(); } catch (e) { toast(e.message, 'error'); }
  }

  function draw() {
    const toggle = h('input', { type: 'checkbox' });
    toggle.checked = all;
    toggle.onchange = () => { all = toggle.checked; load(); };
    put(host,
      h('div.lis-critical-head', h('h3', tr('Critical values alert & read-back notification registry', 'سجل تنبيهات القيم الحرجة وتوثيق الإبلاغ')),
        h('p', tr('Read-back documentation is required for every panic value (LL / HH) before it is closed (CAP / ISO 15189).', 'يجب توثيق الإبلاغ والتكرار لكل قيمة حرجة (LL / HH) قبل إغلاقها (CAP / ISO 15189).'))),
      card(null, null, h('label.lis-check-inline', toggle, h('span', tr('Show documented calls too', 'عرض البلاغات الموثقة أيضاً'))),
        rows == null ? spinner() : table(
          [tr('Alert time & sample', 'وقت التنبيه والعينة'), tr('Patient & phone', 'المريض والهاتف'), tr('Critical test & value', 'الفحص والقيمة الحرجة'), tr('Critical limits', 'الحدود الحرجة'), tr('Notification & read-back', 'الإبلاغ والتكرار'), ''],
          rows.map((c) => ({
            cls: c.acknowledged ? '' : 'lis-row-red',
            cells: [
              h('div', h('b.lis-mono', { dir: 'ltr' }, c.sampleId || '—'), h('div.lis-sub', when(c.detectedAt))),
              h('div', h('b', c.patientName), c.phone ? h('div.lis-sub', { dir: 'ltr' }, c.phone) : null),
              h('span.lis-crit-pill', `${c.testName}: ${c.value}`),
              h('span.lis-mono', { dir: 'ltr' }, c.limits || '—'),
              c.acknowledged ? h('div', h('span.lis-badge.green', tr('Read back', 'تم التكرار')), h('div.lis-sub', `${c.contacted} · ${c.method}`), h('div.lis-sub', `${c.documentedBy} · ${when(c.acknowledgedAt)}`))
                : h('span.lis-badge.red', tr('Pending read-back call', 'بانتظار الإبلاغ')),
              c.acknowledged ? '' : h('button.lis-btn.red', { type: 'button', onclick: () => document_(c) }, tr('Document read-back', 'توثيق الإبلاغ')),
            ],
          })), { empty: tr('No critical values waiting', 'لا توجد قيم حرجة بانتظار الإبلاغ') })));
  }

  draw();
  load();
  return host;
}
