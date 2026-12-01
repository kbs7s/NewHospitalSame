// "Multi-stage result validation, pathologist approval & official release":
// every result not yet released, with technical verification, approval &
// release (the approvers only) and the controlled amendment of a released
// result. Releasing answers the hospital's own lab orders on that sample.
import { api } from '../../api.js';
import { h, put, toast, spinner, dialog, button } from '../../ui.js';
import { tr, card, table, stageBadge, flagPill, sampleTests, resultFlag, rangeText, input } from './common.js';

export function page(L) {
  let samples = null;
  let showReleased = false;
  const host = h('div.lis-stack', spinner());

  async function load() {
    try {
      const open = await api.get('/api/lis/samples', { pending: '1', limit: '300' });
      const done = showReleased ? (await api.get('/api/lis/samples', { status: 'Completed', limit: '30' })).filter((x) => !x.legacy) : [];
      samples = [...open, ...done];
    } catch (e) { samples = []; toast(e.message, 'error'); }
    draw();
  }

  /** The hospital's own orders answered by this sample, once released. */
  async function answerOrders(smp) {
    for (const id of smp.orderIds || []) {
      try {
        const o = (await api.get('/api/lab/orders', { status: 'ordered' })).find((x) => x.id === id);
        if (!o) continue;
        const t = L.tests.find((x) => (o.code != null && x.code === o.code) || x.name === o.testName || x.id === o.testId);
        const v = t && smp.stages?.[t.id]?.stage === 'released' ? String(smp.results[t.id] || '').trim() : '';
        if (v) await api.post(`/api/lab/orders/${id}/result`, { value: v, abnormal: false, notes: smp.interpretation || null, profile: smp.gender });
      } catch { /* the order stays open */ }
    }
  }

  async function transition(smp, stage, testIds) {
    try {
      const out = await api.post(`/api/lis/samples/${smp.id}/verify`, { stage, ...(testIds ? { testIds } : {}) });
      if (stage === 'released') await answerOrders(out);
      toast(stage === 'released' ? tr('Approved & released', 'اعتُمد وأُصدر') : tr('Technically verified', 'تم التحقق الفني'), 'success');
      L.refreshSummary();
      load();
    } catch (e) { toast(e.message, 'error'); }
  }

  async function batch(stage) {
    const list = (samples || []).filter((x) => !['Completed', 'Stored'].includes(x.status));
    if (!list.length) return;
    let n = 0;
    for (const smp of list) {
      const pending = Object.keys(smp.results || {}).filter((k) => {
        const st = smp.stages?.[k]?.stage;
        return stage === 'verified' ? st === 'review' : st === 'review' || st === 'verified';
      });
      if (!pending.length) continue;
      try { const out = await api.post(`/api/lis/samples/${smp.id}/verify`, { stage, testIds: pending.map(Number) }); if (stage === 'released') await answerOrders(out); n++; } catch (e) { toast(`${smp.sampleId}: ${e.message}`, 'error'); }
    }
    toast(tr(`${n} sample(s) updated`, `حُدّثت ${n} عينة`), 'success');
    L.refreshSummary();
    load();
  }

  async function amend(smp, t) {
    const val = input(smp.results[t.id] || '', { dir: 'ltr' });
    const why = input('', { placeholder: tr('e.g. Dilution repeat confirmed a new titer', 'مثال: تأكدت قيمة جديدة بعد إعادة الفحص') });
    const ok = await dialog({
      title: tr(`Controlled amendment — ${smp.sampleId} (${t.name})`, `تعديل مضبوط — ${smp.sampleId} (${t.name})`),
      content: () => h('div', { style: { width: '460px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '10px' } },
        h('p.muted', tr(`Released value: ${smp.results[t.id]}. Silent changes are not allowed: enter the corrected value and the reason.`, `القيمة المعتمدة: ${smp.results[t.id]}. لا يُسمح بالتعديل الصامت: أدخل القيمة المصححة والسبب.`)),
        h('label.lis-field', h('span', tr('Corrected value *', 'القيمة المصححة *')), val),
        h('label.lis-field', h('span', tr('Reason for amendment *', 'سبب التعديل *')), why)),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Record amendment', 'تسجيل التعديل'), { onClick: () => close(true) })],
    });
    if (!ok) return;
    try { await api.post(`/api/lis/samples/${smp.id}/amend`, { testId: t.id, value: val.value.trim(), reason: why.value.trim() }); toast(tr('Amended, with the reason in the audit trail', 'عُدّلت النتيجة مع تسجيل السبب في سجل التدقيق'), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
  }

  function draw() {
    if (!samples) return put(host, spinner());
    const rows = [];
    for (const smp of samples) {
      for (const t of sampleTests(smp, L.tests)) {
        const v = smp.results?.[t.id];
        if (v == null || String(v).trim() === '') continue;
        const st = smp.stages?.[t.id] || {};
        const stage = st.stage || 'draft';
        if (stage === 'released' && !showReleased) continue;
        rows.push({
          cls: stage === 'released' ? 'lis-row-green' : '',
          cells: [
            h('div', h('b.lis-mono', { dir: 'ltr' }, smp.sampleId), h('div', smp.patientName)),
            h('div', h('b', { dir: 'auto' }, t.name), h('div.lis-sub.lis-mono', { dir: 'ltr' }, (t.code || '').toUpperCase())),
            h('div', h('b.lis-mono', { dir: 'ltr' }, String(v)), ' ', h('span.lis-sub', { dir: 'ltr' }, t.unit || ''), st.note ? h('div.lis-sub.amber', st.note) : null),
            h('div', flagPill(resultFlag(t, v, smp.gender)), ' ', h('span.lis-sub', { dir: 'ltr' }, rangeText(t, smp.gender))),
            h('div', h('div', st.by || '—'), st.verifiedBy ? h('div.lis-sub', tr(`verified: ${st.verifiedBy}`, `تحقق: ${st.verifiedBy}`)) : null, st.releasedBy ? h('div.lis-sub', tr(`released: ${st.releasedBy}`, `اعتمد: ${st.releasedBy}`)) : null),
            stageBadge(stage),
            h('div.lis-row-acts.col',
              stage === 'review' ? h('button.lis-mini.blue', { type: 'button', disabled: !L.lis.canVerify, onclick: () => transition(smp, 'verified', [t.id]) }, tr('Tech verify', 'تحقق فني')) : null,
              stage === 'review' || stage === 'verified' ? h('button.lis-mini.green.solid', { type: 'button', disabled: !L.lis.canRelease, onclick: () => transition(smp, 'released', [t.id]) }, tr('Approve & release', 'اعتماد وإصدار')) : null,
              stage === 'draft' ? h('button.lis-mini', { type: 'button', onclick: () => L.go('ws', { sample: smp.id }) }, tr('Open entry', 'فتح الإدخال')) : null,
              stage === 'released' ? h('button.lis-mini.amber', { type: 'button', disabled: !L.lis.canRelease, onclick: () => amend(smp, t) }, tr('Amend released', 'تعديل معتمد')) : null),
          ],
        });
      }
    }
    const toggle = h('input', { type: 'checkbox' });
    toggle.checked = showReleased;
    toggle.onchange = () => { showReleased = toggle.checked; load(); };
    put(host, card(tr('Multi-stage result validation, pathologist approval & official release', 'التحقق متعدد المراحل واعتماد الطبيب الاختصاصي والإصدار الرسمي'), {
      sub: tr('Draft → pending technical review → technically verified → approved & released', 'مسودة ← بانتظار المراجعة الفنية ← مُتحقق فنياً ← معتمد ومُصدر'),
      actions: [
        h('button.lis-btn.indigo', { type: 'button', disabled: !L.lis.canVerify, onclick: () => batch('verified') }, tr('Batch technical verify', 'تحقق فني جماعي')),
        h('button.lis-btn.green', { type: 'button', disabled: !L.lis.canRelease, onclick: () => batch('released') }, tr('Approve & release all', 'اعتماد وإصدار الكل')),
      ],
    },
    !L.lis.canRelease ? h('div.lis-warn', tr('Your account may verify but not release: the lab director or a pathologist releases (Settings, roles & audit).', 'حسابك يستطيع التحقق دون الإصدار: يعتمد مدير المختبر أو الطبيب الاختصاصي (الإعدادات والصلاحيات).')) : null,
    h('label.lis-check-inline', toggle, h('span', tr('Show released results of recent samples (to amend)', 'عرض النتائج المعتمدة للعينات الأخيرة (للتعديل)'))),
    table([tr('Sample & patient', 'العينة والمريض'), tr('Test', 'الفحص'), tr('Result & unit', 'النتيجة والوحدة'), tr('Ref. range & flag', 'المدى والعلامة'), tr('Entered by', 'أدخلها'), tr('Current stage', 'المرحلة الحالية'), tr('Actions', 'الإجراءات')], rows,
      { empty: tr('Nothing waiting for verification', 'لا توجد نتائج بانتظار التحقق') })));
  }

  draw();
  load();
  return host;
}
