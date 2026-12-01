// "Connected laboratory analyzers", the HL7 / ASTM message parser, the
// unmatched-result holding queue, and the hospital bridge: the doctors'
// lab orders from the wards pulled in as samples, linked to the lab's
// patient index without duplicates.
import { api } from '../../api.js';
import { h, put, toast, spinner, dialog, button } from '../../ui.js';
import { printLabLabel } from '../../print/lab_label.js';
import { tr, card, table, field, input, select, when } from './common.js';

const SAMPLE_HL7 = (id) => `MSH|^~\\&|SYSMEX_XN1000|MAIN_LAB|BIOMED_LIS|HOSP|20261107163000||ORU^R01|MSG001|P|2.5
PID|1||PT-0001||PATIENT^NAME
OBR|1||${id || 'SMP-2026-0001'}|CBC^COMPLETE BLOOD COUNT
OBX|1|NM|HGB^Hemoglobin||14.6|g/dL|13.0-17.0|N|||F
OBX|2|NM|WBC^White blood cells||7.2|10^3/uL|4.0-11.0|N|||F`;

/** HL7 v2 ORU (OBR-3 the sample, OBX-3/5/6 code, value, unit) or ASTM E1394 (O|…|sample, R|…|^^^code|value|unit) into frames. */
export function parseMessage(text) {
  const frames = [];
  let cur = null;
  for (const raw of String(text).split(/\r\n|\r|\n/)) {
    const line = raw.replace(/^\d(?=[A-Z])/, '').trim();
    if (!line) continue;
    const p = line.split('|');
    const seg = p[0];
    if (seg === 'OBR') { cur = { sample: (p[3] || p[2] || '').split('^')[0].trim(), results: [] }; frames.push(cur); }
    else if (seg === 'OBX') {
      if (!cur) { cur = { sample: '', results: [] }; frames.push(cur); }
      const code = (p[3] || '').split('^')[0].trim(); const value = (p[5] || '').trim();
      if (code && value) cur.results.push({ code, value, unit: (p[6] || '').trim() });
    } else if (seg === 'O') { cur = { sample: (p[2] || '').split('^')[0].trim(), results: [] }; frames.push(cur); }
    else if (seg === 'R') {
      if (!cur) { cur = { sample: '', results: [] }; frames.push(cur); }
      const code = (p[2] || '').split('^').filter(Boolean).pop()?.trim() || ''; const value = (p[3] || '').trim();
      if (code && value) cur.results.push({ code, value, unit: (p[4] || '').trim() });
    }
  }
  return frames.filter((f) => f.results.length);
}

export function page(L) {
  let analyzers = null;
  let unmatched = [];
  let orders = [];
  let samples = [];
  let his = [];
  const host = h('div.lis-grid2');
  const msg = h('textarea.box.lis-code', { rows: 8, dir: 'ltr', spellcheck: false, placeholder: 'MSH|^~\\&|…\nOBR|1||SMP-2026-0001|…\nOBX|1|NM|HGB^Hemoglobin||14.6|g/dL|…' });
  const from = h('select.box');

  async function load() {
    try {
      const [a, u, o, s, au] = await Promise.all([
        api.get('/api/lis/analyzers'), api.get('/api/lis/unmatched'), api.all('/api/lab/orders', { status: 'ordered' }).catch(() => []),
        api.get('/api/lis/samples', { limit: '300' }), api.get('/api/lis/audit', { q: 'HIS_ORDER', limit: '20' }).catch(() => []),
      ]);
      analyzers = a; unmatched = u; samples = s.filter((x) => !x.legacy && !['Rejected', 'Completed', 'Stored'].includes(x.status)); his = au;
      const linked = new Set(s.flatMap((x) => x.orderIds || []));
      orders = o.filter((x) => !linked.has(x.id));
    } catch (e) { analyzers = analyzers || []; toast(e.message, 'error'); }
    draw();
  }

  async function editAnalyzer(a) {
    const f = { name: input(a?.name || '', { dir: 'ltr' }), dept: input(a?.dept || ''), protocol: input(a?.protocol || '', { dir: 'ltr', placeholder: 'HL7 v2.5.1 TCP/IP (port 5100)' }) };
    const st = select([['Online', tr('Online', 'متصل')], ['Standby', tr('Standby', 'استعداد')], ['Offline', tr('Offline', 'غير متصل')], ['Maintenance', tr('Maintenance', 'صيانة')]], a?.status || 'Online');
    const ok = await dialog({
      title: a ? tr('Edit analyzer', 'تعديل الجهاز') : tr('Add analyzer', 'إضافة جهاز'),
      content: () => h('div.lis-form', { style: { width: '480px', maxWidth: '100%' } }, field(tr('Analyzer', 'الجهاز'), f.name, { req: true, wide: true }), field(tr('Department', 'القسم'), f.dept), field(tr('Status', 'الحالة'), st), field(tr('Protocol / connection', 'البروتوكول / الاتصال'), f.protocol, { wide: true })),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Save', 'حفظ'), { onClick: () => close(true) })],
    });
    if (!ok) return;
    const body = { name: f.name.value.trim(), dept: f.dept.value.trim(), protocol: f.protocol.value.trim(), status: st.value };
    try { a ? await api.put(`/api/lis/analyzers/${a.id}`, body) : await api.post('/api/lis/analyzers', body); load(); } catch (e) { toast(e.message, 'error'); }
  }

  async function parse() {
    if (!msg.value.trim()) { msg.value = SAMPLE_HL7(samples[0]?.sampleId); }
    const frames = parseMessage(msg.value);
    if (!frames.length) return toast(tr('No results found in the message (OBX or R records)', 'لا توجد نتائج في الرسالة (OBX أو R)'), 'error');
    try {
      const r = await api.post('/api/lis/import', { analyzer: from.value || 'Analyzer', frames });
      toast(tr(`${r.matched} matched, ${r.held} held for review${r.skipped ? `, ${r.skipped} already released` : ''}`, `${r.matched} نتيجة مطابقة، ${r.held} محجوزة للمراجعة${r.skipped ? `، ${r.skipped} معتمدة مسبقاً` : ''}`), r.held ? 'warning' : 'success');
      msg.value = '';
      load(); L.refreshSummary();
    } catch (e) { toast(e.message, 'error'); }
  }

  async function assign(u) {
    const sel = select([['', tr('-- Choose the sample --', '-- اختر العينة --')], ...samples.map((x) => [String(x.id), `${x.sampleId} — ${x.patientName}`])], '');
    const ok = await dialog({
      title: tr(`Assign ${u.testCode} ${u.value} to a sample`, `ربط ${u.testCode} ${u.value} بعينة`),
      content: () => h('div', { style: { width: '440px', maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: '10px' } },
        h('p.muted', tr(`Received as "${u.rawSample || '—'}" from ${u.analyzer}. Check the tube before assigning.`, `وصلت باسم "${u.rawSample || '—'}" من ${u.analyzer}. تحقق من الأنبوب قبل الربط.`)), sel),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Assign', 'ربط'), { onClick: () => close(true) })],
    });
    if (!ok || !sel.value) return;
    try { await api.post(`/api/lis/unmatched/${u.id}/assign`, { sampleId: Number(sel.value) }); toast(tr('Assigned, waiting for technical review', 'رُبطت وهي بانتظار المراجعة الفنية'), 'success'); load(); L.refreshSummary(); } catch (e) { toast(e.message, 'error'); }
  }
  async function discard(u) {
    try { await api.del(`/api/lis/unmatched/${u.id}`); load(); L.refreshSummary(); } catch (e) { toast(e.message, 'error'); }
  }

  /** A ward order → the lab patient (found by the hospital file number, else registered) and a sample. */
  async function pull(list) {
    const o = list[0];
    try {
      let p = (await api.get('/api/lis/patients', { q: o.pid })).find((x) => x.pid === o.pid);
      if (!p) p = await api.post('/api/lis/patients', { nameEn: o.patientName || o.pid, pid: o.pid, gender: o.patientSex === 'Female' ? 'Female' : 'Male', doctor: o.patientDoctor || null, category: 'Inpatient' });
      const ids = list.map((x) => L.tests.find((t) => (x.code != null && t.code === x.code) || t.name === x.testName || t.id === x.testId)?.id).filter(Boolean);
      if (!ids.length) return toast(tr('None of these tests is in the catalog', 'لا يوجد أي من هذه الفحوص في الدليل'), 'error');
      const smp = await api.post('/api/lis/samples', { labPatientId: p.id, tests: ids, priority: list.some((x) => x.priority === 'urgent') ? 'Urgent' : 'Routine', status: 'Accepted', location: tr('Ward order', 'طلب من الردهة'), orderIds: list.map((x) => x.id), notes: list.map((x) => x.notes).filter(Boolean).join('؛ ') || null });
      printLabLabel({ sampleId: smp.sampleId || '', patientName: smp.patientName, pid: p.code, day: smp.day, tests: list.map((x) => x.testName).slice(0, 3).join(', ') });
      toast(tr(`Order pulled as ${smp.sampleId} for ${p.code}`, `سُحب الطلب كعينة ${smp.sampleId} للمريض ${p.code}`), 'success');
      load(); L.refreshSummary();
    } catch (e) { toast(e.message, 'error'); }
  }

  function draw() {
    if (analyzers == null) return put(host, spinner());
    put(from, analyzers.filter((a) => a.active).map((a) => h('option', { value: a.name }, a.name)), h('option', { value: 'Manual paste' }, tr('Manual paste', 'لصق يدوي')));
    const byPatient = new Map();
    for (const o of orders) { if (!byPatient.has(o.pid)) byPatient.set(o.pid, []); byPatient.get(o.pid).push(o); }
    put(host,
      h('div.lis-stack',
        card(tr('Connected laboratory analyzers', 'أجهزة المختبر المتصلة'), { sub: 'HL7 v2.5.1 · ASTM E1394 · TCP/IP · RS-232 · CSV', actions: h('button.lis-mini.blue', { type: 'button', onclick: () => editAnalyzer(null) }, tr('+ Add analyzer', '+ إضافة جهاز')) },
          analyzers.length ? h('div.lis-tiles', analyzers.map((a) => h('button.lis-tile', { type: 'button', onclick: () => editAnalyzer(a) },
            h('div.lis-field-row', h('b', a.name), h(`span.lis-badge.${a.status === 'Online' ? 'green' : a.status === 'Standby' ? 'amber' : 'red'}`, a.status)),
            h('div.lis-sub', a.dept || '—'), h('div.lis-sub.lis-mono', { dir: 'ltr' }, a.protocol || '')))) : h('div.lis-sub', tr('Add the lab\'s analyzers', 'أضف أجهزة المختبر')),
          h('div.lis-field-row', h('b', tr('Parse an incoming HL7 ORU^R01 or ASTM message', 'قراءة رسالة HL7 ORU^R01 أو ASTM واردة')),
            h('button.lis-link', { type: 'button', onclick: () => { msg.value = SAMPLE_HL7(samples[0]?.sampleId); } }, tr('Load a sample HL7 frame', 'تحميل مثال HL7'))),
          h('div.lis-toolbar', field(tr('From analyzer', 'من الجهاز'), from)), msg,
          h('button.lis-btn.indigo.full', { type: 'button', onclick: parse }, tr('Parse → match sample, or hold in the unmatched queue', 'قراءة ← مطابقة العينة أو حجزها في قائمة غير المطابق')))),
      h('div.lis-stack',
        card(tr('Unrecognized / unmatched analyzer results', 'نتائج الأجهزة غير المطابقة'), { sub: tr('For safety, results whose sample or test is not found are held here and never released automatically', 'للسلامة، تُحجز هنا النتائج التي لم تُعرف عينتها أو فحصها ولا تُعتمد آلياً') },
          unmatched.length ? h('div.lis-list', unmatched.map((u) => h('div.lis-list-item.amber',
            h('div', h('b', tr(`Sample "${u.rawSample || '—'}" — ${u.testCode}: ${u.value} ${u.unit || ''}`, `العينة "${u.rawSample || '—'}" — ${u.testCode}: ${u.value} ${u.unit || ''}`)), h('div.lis-sub', `${u.analyzer} · ${when(u.receivedAt)}`)),
            h('div.lis-row-acts', h('button.lis-mini.amber.solid', { type: 'button', onclick: () => assign(u) }, tr('Assign to sample', 'ربط بعينة')), h('button.lis-mini', { type: 'button', onclick: () => discard(u) }, tr('Discard', 'تجاهل')))))) : h('div.lis-ok', tr('No unmatched results', 'لا توجد نتائج غير مطابقة'))),
        card(tr('Hospital orders bridge (HIS)', 'ربط طلبات المستشفى'), { sub: tr('The doctors\' lab orders from the wards; pulling one links it to the lab\'s patient index without duplicates, and releasing answers it', 'طلبات الأطباء من الردهات؛ السحب يربطها بفهرس المرضى دون تكرار، والاعتماد يجيب عليها') },
          byPatient.size ? table([tr('Patient', 'المريض'), tr('Tests', 'الفحوص'), tr('Ordered', 'وقت الطلب'), ''], [...byPatient.values()].map((list) => [
            h('div', h('b', list[0].patientName || list[0].pid), h('div.lis-sub', { dir: 'ltr' }, list[0].pid)),
            h('div', list.some((x) => x.priority === 'urgent') ? h('span.lis-badge.amber', tr('Urgent', 'عاجل')) : null, ' ', list.map((x) => x.testName).join('، ')),
            h('span.lis-sub', when(list[0].orderedAt)),
            h('button.lis-mini.blue.solid', { type: 'button', onclick: () => pull(list) }, tr('+ Pull order', '+ سحب الطلب')),
          ])) : h('div.lis-ok', tr('No ward orders waiting', 'لا توجد طلبات من الردهات بانتظار السحب')),
          his.length ? h('div.lis-list', his.map((a) => h('div.lis-list-item', h('div', h('span.lis-mono.blue', a.action), h('div', a.details)), h('span.lis-sub', when(a.at))))) : null)));
  }

  draw();
  load();
  return host;
}
