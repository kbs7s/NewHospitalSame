// The A4 report generator (the sample's report as it prints, marked
// preliminary until every result is released) and the patient archive &
// trends.
import { api } from '../../api.js';
import { h, put, toast, spinner, icon } from '../../ui.js';
import { labSettings } from '../../lab_model.js';
import { labA4Content, printLabA4 } from '../../print/lab.js';
import { openTrend } from '../lab_trend.js';
import { printLabLabel } from '../../print/lab_label.js';
import { tr, card, table, select, statusBadge, a4Rows, ageText, sampleTests, when } from './common.js';

// The report's language (English or Arabic), remembered on this PC.
const LANG_KEY = 'pf.labReportLang';
export const reportLang = () => { try { return localStorage.getItem(LANG_KEY) === 'ar' ? 'ar' : 'en'; } catch { return 'en'; } };
const setReportLang = (v) => { try { localStorage.setItem(LANG_KEY, v); } catch { /* this tab only */ } };

export function a4Args(smp, L, includeEmpty, lang = reportLang()) {
  const st = labSettings({ ...L.a4.raw, includeEmpty });
  const pending = !smp.legacy && sampleTests(smp, L.tests).some((t) => String(smp.results?.[t.id] ?? '').trim() && smp.stages?.[t.id]?.stage !== 'released');
  const remarks = [
    pending ? (lang === 'ar' ? 'تقرير أولي: لم تُحفظ كل النتائج بعد.' : 'PRELIMINARY REPORT: not all results are saved yet.') : null,
    smp.interpretation, smp.notes,
  ].filter(Boolean).join('\n');
  return {
    patientName: smp.patientName || '—', pid: smp.patientCode || smp.pid || '', age: ageText(smp) || null, profile: smp.gender, doctor: smp.doctor || null,
    lang, sampleId: smp.sampleId || null, date: new Date(smp.releasedAt ? String(smp.releasedAt).replace(' ', 'T') + 'Z' : smp.day || Date.now()), orders: a4Rows(smp, L.tests), settings: st, remarks,
  };
}

export function reportPage(L) {
  let samples = null;
  let smp = null;
  let includeEmpty = L.a4.includeEmpty;
  const host = h('div.lis-stack', spinner());

  function draw() {
    const pick = select([['', samples == null ? '…' : tr('-- Choose a sample --', '-- اختر العينة --')], ...(samples || []).map((x) => [String(x.id), `${x.sampleId || x.id} — ${x.patientName} · ${x.day}`])], smp ? String(smp.id) : '');
    pick.onchange = async () => { try { smp = await api.get(`/api/lis/samples/${pick.value}`); } catch { smp = null; } draw(); };
    const inc = h('input', { type: 'checkbox' });
    inc.checked = includeEmpty;
    inc.onchange = () => { includeEmpty = inc.checked; draw(); };
    const langSel = select([['en', tr('Report in English', 'التقرير بالإنكليزية')], ['ar', tr('Report in Arabic', 'التقرير بالعربية')]], reportLang());
    langSel.onchange = () => { setReportLang(langSel.value); draw(); };
    const top = card(tr('A4 report generator', 'مولّد تقرير A4'), { sub: tr('The report as it prints, with the lab\'s header, ranges, flags and signatories', 'التقرير كما يُطبع مع ترويسة المختبر والمدى والعلامات والتواقيع') },
      h('div.lis-toolbar', pick, langSel, h('label.lis-check-inline', inc, h('span', tr('Include tests without a result', 'تضمين الفحوص بدون نتيجة'))),
        smp ? h('button.lis-btn.dark', { type: 'button', onclick: () => printLabA4(a4Args(smp, L, includeEmpty)) }, icon('print_outlined', 18), tr('Print A4 report', 'طباعة تقرير A4')) : null,
        smp ? h('button.lis-btn.outline', { type: 'button', onclick: () => L.go('ws', { sample: smp.id }) }, tr('Back to entry', 'العودة للإدخال')) : null,
        h('button.lis-btn.outline', { type: 'button', onclick: () => L.go('settings', { section: 'a4' }) }, tr('A4 settings', 'إعدادات A4'))));
    if (!smp) return put(host, top);
    const args = a4Args(smp, L, includeEmpty);
    const c = labA4Content(args);
    const sheet = h('div.a4-sheet', { dir: args.lang === 'ar' ? 'rtl' : 'ltr', style: { padding: c.margin.map((m) => `${m}mm`).join(' ') } }, c.watermark, h('div', { style: { position: 'relative' } }, c.content));
    put(host, top, h('div.a4-scroll', sheet));
  }

  (async () => {
    try { samples = (await api.get('/api/lis/samples', { limit: '300' })).filter((x) => x.status !== 'Rejected'); } catch { samples = []; }
    if (L.params.sample) { try { smp = await api.get(`/api/lis/samples/${L.params.sample}`); } catch { /* none */ } }
    draw();
  })();
  draw();
  return host;
}

export function archivePage(L) {
  let rows = null;
  let q = '';
  let day = '';
  const host = h('div.lis-stack', spinner());
  const load = async () => {
    try { rows = await api.get('/api/lis/samples', { q: q || null, day: day || null, limit: '500' }); } catch (e) { rows = []; toast(e.message, 'error'); }
    draw();
  };
  const del = async (x) => {
    const { confirmDialog } = await import('../../ui.js');
    if (!(await confirmDialog(tr('Delete this report?', 'حذف هذا التقرير؟'), `${x.patientName} · ${x.sampleId || ''}`, { ok: tr('Delete', 'حذف'), danger: true }))) return;
    try { await api.del(`/api/lab/reports/${x.id}`); load(); } catch (e) { toast(e.message, 'error'); }
  };
  function draw() {
    const search = h('input.box', { type: 'search', placeholder: tr('Search patient, sample, barcode, phone…', 'ابحث بالمريض أو العينة أو الباركود أو الهاتف...'), value: q });
    search.addEventListener('keydown', (e) => { if (e.key === 'Enter') { q = search.value.trim(); load(); } });
    const dayIn = h('input.box', { type: 'date', value: day });
    dayIn.onchange = () => { day = dayIn.value; load(); };
    put(host, card(rows ? tr(`Patient archive & trends (${rows.length})`, `أرشيف المرضى والمنحنيات (${rows.length})`) : tr('Patient archive & trends', 'أرشيف المرضى والمنحنيات'), {
      sub: tr('Every sample and report, with each patient\'s results over time', 'كل العينات والتقارير مع نتائج كل مريض عبر الزمن'),
    }, h('div.lis-toolbar', search, dayIn, h('button.lis-mini', { type: 'button', onclick: () => { q = search.value.trim(); load(); } }, tr('Search', 'بحث'))),
    rows == null ? spinner() : table(
      [tr('Sample', 'العينة'), tr('Patient', 'المريض'), tr('Date', 'التاريخ'), tr('Tests', 'الفحوص'), tr('Status', 'الحالة'), tr('Actions', 'الإجراءات')],
      rows.map((x) => [
        h('div', h('b.lis-mono', { dir: 'ltr' }, x.sampleId || '—'), x.barcode ? h('div.lis-sub.lis-mono', { dir: 'ltr' }, x.barcode) : null),
        h('div', h('b', x.patientName), h('div.lis-sub', [ageText(x), x.doctor].filter(Boolean).join(' · '))),
        h('div', { dir: 'ltr' }, x.day, x.releasedAt ? h('div.lis-sub', when(x.releasedAt)) : null),
        h('div.lis-sub.ellipsis', { style: { maxWidth: '260px' } }, sampleTests(x, L.tests).map((t) => (t.code || t.name).toUpperCase()).join(', ')),
        statusBadge(x.status),
        h('div.lis-row-acts',
          h('button.lis-mini.blue', { type: 'button', onclick: () => L.go('a4', { sample: x.id }) }, tr('Report', 'التقرير')),
          !x.legacy ? h('button.lis-mini', { type: 'button', onclick: () => L.go('ws', { sample: x.id }) }, tr('Results', 'النتائج')) : null,
          h('button.lis-mini', { type: 'button', title: tr('Results over time', 'النتائج عبر الزمن'), onclick: () => openTrend({ pid: x.pid, name: x.patientName, gender: x.gender, tests: L.tests }) }, icon('timeline_outlined', 16)),
          h('button.lis-mini', { type: 'button', title: tr('Tube label', 'ملصق الأنبوب'), onclick: () => printLabLabel({ sampleId: x.sampleId || '', patientName: x.patientName, pid: x.patientCode || x.pid || '', day: x.day, tests: x.specimen || '' }) }, icon('label_outline', 16)),
          h('button.lis-mini', { type: 'button', title: tr('Print', 'طباعة'), onclick: () => printLabA4(a4Args(x, L, L.a4.includeEmpty)) }, icon('print_outlined', 16)),
          h('button.lis-mini.red', { type: 'button', title: tr('Delete', 'حذف'), onclick: () => del(x) }, icon('delete_outline_rounded', 16))),
      ]), { empty: tr('No reports', 'لا توجد تقارير') })));
  }
  draw();
  load();
  return host;
}
