// "Internal quality control (IQC) entry" beside the Levey-Jennings chart and
// the multi-rule Westgard engine (1-2s warning; 1-3s, 2-2s, R-4s, 4-1s, 10x
// reject). The server applies the rules to every run.
import { api } from '../../api.js';
import { h, put, toast, spinner, dialog, button } from '../../ui.js';
import { tr, card, table, field, input, select, when } from './common.js';

const SVG = 'http://www.w3.org/2000/svg';
const svg = (tag, attrs = {}, ...kids) => { const e = document.createElementNS(SVG, tag); for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v); kids.forEach((k) => e.append(k)); return e; };
const isReject = (rule) => !['Pass', '1-2s'].includes(rule);

function ljChart(lot) {
  const W = 760; const H = 260; const P = 34;
  const runs = lot.runs.slice(-30);
  const y = (z) => H / 2 - (Math.max(-4, Math.min(4, z)) / 4) * (H / 2 - 16);
  const x = (i) => P + (runs.length < 2 ? (W - P * 2) / 2 : (i / (runs.length - 1)) * (W - P * 2));
  const g = svg('svg', { viewBox: `0 0 ${W} ${H}`, class: 'lis-lj', role: 'img', 'aria-label': 'Levey-Jennings' });
  for (const [z, cls, label] of [[3, 'sd3', '+3SD'], [2, 'sd2', '+2SD'], [1, 'sd1', '+1SD'], [0, 'mean', tr('Mean', 'المتوسط')], [-1, 'sd1', '-1SD'], [-2, 'sd2', '-2SD'], [-3, 'sd3', '-3SD']]) {
    g.append(svg('line', { x1: P, x2: W - 8, y1: y(z), y2: y(z), class: `lj-line ${cls}` }));
    const t = svg('text', { x: 2, y: y(z) + 4, class: 'lj-label' }); t.textContent = label; g.append(t);
  }
  if (runs.length > 1) g.append(svg('polyline', { points: runs.map((r, i) => `${x(i)},${y(r.z)}`).join(' '), class: 'lj-path' }));
  runs.forEach((r, i) => {
    const c = svg('circle', { cx: x(i), cy: y(r.z), r: 5, class: `lj-dot ${isReject(r.rule) ? 'bad' : r.rule === '1-2s' ? 'warn' : 'ok'}` });
    const tt = svg('title'); tt.textContent = `#${i + 1} ${r.value} ${lot.unit || ''} (${r.z.toFixed(2)} SD) ${r.rule}`; c.append(tt);
    g.append(c);
  });
  return g;
}

export function page(L) {
  let lots = null;
  let cur = null;
  const host = h('div.lis-grid-qc');
  const val = input('', { type: 'number', step: 'any', placeholder: '104.5', dir: 'ltr' });
  const analyzer = input('', { placeholder: 'Cobas c311 #1', dir: 'ltr' });
  const note = input('', { placeholder: tr('Recalibrated reagent rotor; repeated control…', 'إعادة معايرة؛ إعادة الكنترول...') });

  async function load(keep) {
    try { lots = await api.get('/api/lis/qc'); } catch (e) { lots = []; toast(e.message, 'error'); }
    cur = lots.find((l) => l.id === keep) || lots.find((l) => l.active) || lots[0] || null;
    if (cur && !analyzer.value) analyzer.value = cur.analyzer || '';
    draw();
  }

  async function addRun() {
    if (!cur) return;
    if (val.value.trim() === '') { val.focus(); return toast(tr('Enter the observed QC result', 'أدخل نتيجة الكنترول'), 'error'); }
    try {
      const lot = await api.post(`/api/lis/qc/${cur.id}/runs`, { value: Number(val.value), analyzer: analyzer.value.trim() || null, note: note.value.trim() || null });
      const r = lot.runs[lot.runs.length - 1];
      toast(isReject(r.rule) ? tr(`REJECT: Westgard ${r.rule} — stop reporting and correct`, `رفض: قاعدة Westgard ${r.rule} — أوقف إصدار النتائج وصحح`) : r.rule === '1-2s' ? tr('Warning 1-2s', 'تحذير 1-2s') : tr('In control', 'ضمن الحدود'), isReject(r.rule) ? 'error' : r.rule === '1-2s' ? 'warning' : 'success');
      val.value = ''; note.value = '';
      await load(cur.id);
      L.refreshSummary();
    } catch (e) { toast(e.message, 'error'); }
  }

  async function editLot(lot) {
    const f = { name: input(lot?.name || ''), lot: input(lot?.lot || '', { dir: 'ltr' }), expiry: input(lot?.expiry || '', { type: 'date' }), mean: input(lot?.mean ?? '', { type: 'number', step: 'any', dir: 'ltr' }),
      sd: input(lot?.sd ?? '', { type: 'number', step: 'any', dir: 'ltr' }), unit: input(lot?.unit || '', { dir: 'ltr' }), analyzer: input(lot?.analyzer || '', { dir: 'ltr' }) };
    const active = h('input', { type: 'checkbox' }); active.checked = lot ? lot.active : true;
    const ok = await dialog({
      title: lot ? tr('Edit control lot', 'تعديل دفعة الكنترول') : tr('New QC control material', 'مادة كنترول جديدة'),
      content: () => h('div.lis-form', { style: { width: '520px', maxWidth: '100%' } },
        field(tr('Control material & assay', 'مادة الكنترول والفحص'), f.name, { req: true, wide: true }), field(tr('Lot no.', 'رقم الدفعة'), f.lot), field(tr('Expiry', 'الانتهاء'), f.expiry),
        field(tr('Assigned mean', 'المتوسط المحدد'), f.mean, { req: true }), field(tr('Standard deviation (1SD)', 'الانحراف المعياري'), f.sd, { req: true }), field(tr('Unit', 'الوحدة'), f.unit), field(tr('Analyzer', 'الجهاز'), f.analyzer),
        lot ? h('label.lis-check-inline.wide', active, h('span', tr('In use', 'قيد الاستخدام'))) : null),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Save', 'حفظ'), { onClick: () => close(true) })],
    });
    if (!ok) return;
    const body = { ...Object.fromEntries(Object.entries(f).map(([k, e]) => [k, e.value.trim() || null])), active: active.checked };
    try { const out = lot ? await api.put(`/api/lis/qc/${lot.id}`, body) : await api.post('/api/lis/qc', body); load(out.id); } catch (e) { toast(e.message, 'error'); }
  }

  function draw() {
    if (lots == null) return put(host, spinner());
    const sel = select(lots.map((l) => [String(l.id), `${l.name}${l.lot ? ` · ${l.lot}` : ''}${l.active ? '' : ` (${tr('retired', 'متوقفة')})`}`]), cur ? String(cur.id) : '');
    sel.onchange = () => { cur = lots.find((l) => String(l.id) === sel.value); analyzer.value = cur?.analyzer || ''; draw(); };
    const last = cur?.runs?.[cur.runs.length - 1];
    const status = !last ? null : isReject(last.rule) ? h('span.lis-badge.red', tr(`OUT OF CONTROL (Westgard ${last.rule})`, `خارج السيطرة (Westgard ${last.rule})`))
      : last.rule === '1-2s' ? h('span.lis-badge.amber', tr('WARNING (1-2s)', 'تحذير (1-2s)')) : h('span.lis-badge.green', tr('IN CONTROL (Westgard pass)', 'ضمن السيطرة (Westgard)'));
    put(host,
      card(tr('Internal quality control (IQC) entry', 'إدخال ضبط الجودة الداخلي'), { actions: h('button.lis-mini.blue', { type: 'button', onclick: () => editLot(null) }, tr('+ New control lot', '+ دفعة جديدة')) },
        !lots.length ? h('div.lis-sub', tr('Add the first control material (mean and SD from the insert).', 'أضف أول مادة كنترول (المتوسط والانحراف من النشرة).')) : [
          field(tr('QC control material & assay', 'مادة الكنترول والفحص'), sel, { wide: true }),
          cur ? h('div.lis-info',
            h('div', h('span', tr('Assigned mean', 'المتوسط المحدد')), h('b', { dir: 'ltr' }, `${cur.mean} ${cur.unit || ''}`)),
            h('div', h('span', tr('Standard deviation (1SD)', 'الانحراف المعياري')), h('b', { dir: 'ltr' }, `±${cur.sd} ${cur.unit || ''}`)),
            h('div', h('span', tr('±2SD acceptable range', 'المدى المقبول ±2SD')), h('b', { dir: 'ltr' }, `${(cur.mean - 2 * cur.sd).toFixed(2)} — ${(cur.mean + 2 * cur.sd).toFixed(2)}`)),
            h('div', h('span', tr('Lot expiry', 'انتهاء الدفعة')), h('b', { dir: 'ltr' }, cur.expiry || '—')),
            h('button.lis-link', { type: 'button', onclick: () => editLot(cur) }, tr('Edit lot', 'تعديل الدفعة'))) : null,
          h('div.lis-form', field(tr('Observed QC result', 'نتيجة الكنترول'), val, { req: true }), field(tr('Analyzer', 'الجهاز'), analyzer),
            field(tr('Corrective action (if flagged)', 'الإجراء التصحيحي (عند الإنذار)'), note, { wide: true })),
          h('button.lis-btn.blue.full', { type: 'button', disabled: !cur, onclick: addRun }, tr('Plot QC run & evaluate Westgard rules', 'رسم النتيجة وتطبيق قواعد Westgard')),
        ]),
      card(tr('Levey-Jennings control chart & multi-rule Westgard engine', 'مخطط Levey-Jennings ومحرك قواعد Westgard'), {
        sub: tr('1-2s warning; 1-3s, 2-2s, R-4s, 4-1s and 10x reject', 'تحذير 1-2s؛ رفض 1-3s و2-2s وR-4s و4-1s و10x'), actions: status,
      }, cur ? [cur.runs.length ? ljChart(cur) : h('div.lis-sub', tr('No runs yet for this lot', 'لا توجد نتائج لهذه الدفعة بعد')),
        table([tr('Run # & date', 'التشغيل والتاريخ'), tr('Observed value', 'القيمة'), tr('Z-score (SD)', 'الانحراف (SD)'), tr('Westgard', 'Westgard'), tr('Technician & corrective action', 'الفني والإجراء')],
          cur.runs.slice().reverse().slice(0, 40).map((r, i) => [
            h('span.lis-mono', `#${cur.runs.length - i} (${when(r.at)})`), h('b.lis-mono', { dir: 'ltr' }, `${r.value} ${cur.unit || ''}`), h('span.lis-mono', { dir: 'ltr' }, `${r.z.toFixed(2)} SD`),
            h(`span.lis-badge.${isReject(r.rule) ? 'red' : r.rule === '1-2s' ? 'amber' : 'green'}`, r.rule === 'Pass' ? tr('Pass (±2SD)', 'مقبول (±2SD)') : r.rule),
            h('span', `${r.tech}${r.analyzer ? ` · ${r.analyzer}` : ''}${r.note ? ` — ${r.note}` : ''}`),
          ]))] : h('div.lis-sub', '—')));
  }

  draw();
  load();
  return host;
}
