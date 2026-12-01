// The test catalog & reference ranges: the lab's tests with their ranges
// for men, women and children, critical limits, options and worked-out
// tests; the BioMed standard list can be added in one go.
import { api } from '../../api.js';
import { s } from '../../i18n.js';
import { h, put, icon, button, dialog, field, toast, confirmDialog } from '../../ui.js';
import { LAB_DEPARTMENTS, department, labRange, labCriticalOf } from '../../lab_model.js';
import { LAB_STANDARD } from '../../lab_std.js';
import { downloadCsv } from '../../csv.js';
import { tr, card, table, deptLabel, nameAr } from './common.js';

const critText = (c) => `${tr('Critical', 'حرجة')} \u2066${[c.low != null ? `≤${c.low}` : null, c.high != null ? `≥${c.high}` : null].filter(Boolean).join(' / ')}\u2069`;

export function page(L) {
  const host = h('div.lis-stack');
  let q = '';
  let dept = '';
  async function reload() { await L.reloadTests(); draw(); }
  function draw() {
      const list = L.tests;
      const n = (v) => (v == null ? '' : String(v));
      async function edit(t) {
        const fs = {
          name: field(s.name, { value: t?.name || '' }), group: field(s.labGroup, { value: t?.group || '' }), code: field(s.labCode, { value: t?.code || '', placeholder: 'hgb' }),
          unit: field(s.unit, { value: t?.unit || '', placeholder: 'mg/dL' }), low: field(s.normalLow, { value: n(t?.refLow) }), high: field(s.normalHigh, { value: n(t?.refHigh) }),
          lowF: field(s.labFemaleRange, { value: n(t?.refLowF) }), highF: field(s.normalHigh, { value: n(t?.refHighF) }),
          lowC: field(s.labChildRange, { value: n(t?.refLowC) }), highC: field(s.normalHigh, { value: n(t?.refHighC) }),
          text: field(s.normalText, { value: t?.refText || '', placeholder: s.normalTextHint }), options: field(s.labOptions, { value: (t?.options || []).join(' | '), placeholder: 'Negative | Positive' }),
        };
        const deptSel = h('select', null, LAB_DEPARTMENTS.map((d) => h('option', { value: d }, s.labDeptLabel(d))));
        deptSel.value = t ? department(t) : 'Chemistry';
        const calc = h('input', { type: 'checkbox' }); calc.checked = !!t?.calculated;
        const active = h('input', { type: 'checkbox' }); active.checked = t ? t.active : true;
        const ok = await dialog({
          title: t ? s.editLabTest : s.addLabTest,
          content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '10px', paddingTop: '6px' } },
            fs.name, h('label.field.field-select', deptSel, h('span.field-label', s.labDept), h('span.field-caret', icon('expand_more', 20))),
            h('div.pair', { style: { gridTemplateColumns: '2fr 1fr' } }, fs.group, fs.code), fs.unit, h('div.pair', fs.low, fs.high), h('div.pair', fs.lowF, fs.highF), h('div.pair', fs.lowC, fs.highC),
            fs.text, fs.options, h('label.check-row', calc, h('span', s.labCalculated)), t ? h('label.check-row', active, h('span', s.showInList)) : null),
          actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
        });
        if (!ok) return;
        const d = (x) => { const v = Number(x.input.value.trim().replace(',', '.')); return x.input.value.trim() === '' || Number.isNaN(v) ? null : v; };
        const body = {
          name: fs.name.input.value.trim(), unit: fs.unit.input.value.trim() || null, refLow: d(fs.low), refHigh: d(fs.high), refText: fs.text.input.value.trim() || null,
          ...(t ? { active: active.checked } : {}),
          code: fs.code.input.value.trim(), group: fs.group.input.value.trim(), refLowF: d(fs.lowF), refHighF: d(fs.highF), refLowC: d(fs.lowC), refHighC: d(fs.highC),
          options: fs.options.input.value.split('|').map((x) => x.trim()).filter(Boolean), calculated: calc.checked, dept: deptSel.value,
        };
        try { t ? await api.put(`/api/lab/tests/${t.id}`, body) : await api.post('/api/lab/tests', body); await reload(); } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
      }
      // The BioMed LIS standard list: only the tests whose code is not in the catalog yet.
      async function addStandard() {
        const have = new Set(list.map((t) => String(t.code || '').toLowerCase()).filter(Boolean));
        const missing = LAB_STANDARD.filter((x) => !have.has(x.code));
        if (!missing.length) { toast(tr('All standard tests are already in the catalog', 'كل الفحوص القياسية موجودة في الدليل'), 'info'); return; }
        const ok = await confirmDialog(tr('Add standard tests', 'إضافة الفحوص القياسية'),
          `${tr(`${missing.length} tests will be added (with normal ranges for men, women and children, and critical limits):`, `ستُضاف ${missing.length} فحصاً (مع المدى الطبيعي للرجال والنساء والأطفال والحدود الحرجة):`)}\n${missing.map((x) => x.name).join('، ')}`);
        if (!ok) return;
        let added = 0;
        const failed = [];
        for (const x of missing) {
          const body = { name: x.name, unit: x.unit || null, refLow: x.refLow, refHigh: x.refHigh, refText: x.refText, code: x.code, group: x.group, refLowF: x.refLowF, refHighF: x.refHighF, refLowC: x.refLowC, refHighC: x.refHighC, options: x.options || [], calculated: !!x.calculated, dept: x.dept };
          try { await api.post('/api/lab/tests', body); added++; } catch (e) { failed.push(`${x.name}: ${e.message}`); }
        }
        toast(tr(`${added} tests added`, `أُضيف ${added} فحصاً`), failed.length ? 'warning' : 'success');
        if (failed.length) console.warn('Standard tests not added:', failed);
        await reload();
      }
      const exportCsv = () => {
        const head = ['code', 'name', 'dept', 'group', 'unit', 'refLow', 'refHigh', 'refLowF', 'refHighF', 'refLowC', 'refHighC', 'refText', 'options', 'calculated'];
        downloadCsv('lab-tests', head, list.map((t) => [t.code, t.name, department(t), t.group, t.unit, t.refLow, t.refHigh, t.refLowF, t.refHighF, t.refLowC, t.refHighC, t.refText, (t.options || []).join(' | '), t.calculated ? 1 : 0]));
      };
      const tools = h('div.chips', { style: { gap: '8px' } },
        button(s.labAddCatalog, { kind: 'outlined', icon: 'playlist_add_rounded', small: true, onClick: async () => {
          if (!(await confirmDialog(s.labAddCatalog, s.labAddCatalogBody || ''))) return;
          try { const res = await api.post('/api/lab/tests/catalog', {}); toast(s.labCatalogAdded ? s.labCatalogAdded(res.added || 0) : String(res.added || 0), 'success'); reload(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
        } }),
        button(tr('Add standard tests', 'إضافة الفحوص القياسية'), { kind: 'outlined', icon: 'library_add_outlined', small: true, onClick: addStandard }),
        button(s.labExport, { kind: 'outlined', icon: 'file_download_outlined', small: true, disabled: !list.length, onClick: exportCsv }),
        button(s.labA4Settings, { kind: 'outlined', icon: 'tune_rounded', small: true, onClick: () => L.go('settings', { section: 'a4' }) }));

    const search = h('input.box', { type: 'search', placeholder: tr('Search code or name…', 'ابحث بالرمز أو الاسم...'), value: q });
    search.addEventListener('input', () => { q = search.value; paintTable(); });
    const dsel = h('select.box', h('option', { value: '' }, tr('All departments', 'كل الأقسام')), LAB_DEPARTMENTS.map((d) => h('option', { value: d }, deptLabel(d))));
    dsel.value = dept;
    dsel.onchange = () => { dept = dsel.value; paintTable(); };
    const tableHost = h('div');
    const paintTable = () => {
      const qq = q.trim().toLowerCase();
      const shown = list.filter((t) => (!dept || department(t) === dept) && (!qq || [t.code, t.name, t.group].some((v) => String(v || '').toLowerCase().includes(qq))));
      put(tableHost, table([tr('Code', 'الرمز'), tr('Test (EN / AR)', 'الفحص'), tr('Dept / panel', 'القسم / المجموعة'), tr('Unit', 'الوحدة'), tr('Men', 'رجال'), tr('Women', 'نساء'), tr('Children', 'أطفال'), tr('Critical limits', 'الحدود الحرجة'), ''],
        shown.map((t) => ({ cls: t.active ? 'click' : 'click lis-row-dim', onclick: () => edit(t), cells: [
          h('b.lab-code', { dir: 'ltr' }, (t.code || '—').toUpperCase()),
          h('div', h('b', { dir: 'auto' }, t.name), nameAr(t) ? h('div.lis-sub', { dir: 'rtl' }, nameAr(t)) : null, t.calculated ? h('div.lis-sub.violet', tr('Worked out', 'محسوب')) : null),
          h('div', deptLabel(department(t)), h('div.lis-sub', t.group || '')),
          h('span', { dir: 'ltr' }, t.unit || ''),
          h('span', { dir: 'ltr' }, labRange(t.refLow, t.refHigh, t.refText) || '—'),
          h('span', { dir: 'ltr' }, t.refLowF != null || t.refHighF != null ? labRange(t.refLowF, t.refHighF) : '—'),
          h('span', { dir: 'ltr' }, t.refLowC != null || t.refHighC != null ? labRange(t.refLowC, t.refHighC) : '—'),
          (() => { const c = labCriticalOf(t); return c ? h('span.lis-sub.red', critText(c)) : '—'; })(),
          t.active ? '' : h('span.lis-badge.slate', s.inactive),
        ] })), { empty: tr('No tests', 'لا توجد فحوص') }));
    };
    put(host, card(tr(`Test catalog & reference ranges (${list.length})`, `دليل الفحوص والقيم المرجعية (${list.length})`), {
      sub: tr('Click a test to edit its ranges, critical limits and options', 'اضغط على الفحص لتعديل المدى والحدود الحرجة والخيارات'),
      actions: button(s.addLabTest, { icon: 'add_rounded', small: true, onClick: () => edit() }),
    }, tools, h('div.lis-toolbar', search, dsel), tableHost));
    paintTable();
  }
  draw();
  return host;
}
