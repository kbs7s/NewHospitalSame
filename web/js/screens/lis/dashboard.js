// The LIS "Main clinical laboratory operations center": quick actions, the
// twelve counts, tests by department, the sample pipeline, the last 7 days,
// the active orders with their turnaround, and the department workload.
import { api } from '../../api.js';
import { h, put, icon, spinner } from '../../ui.js';
import { department } from '../../lab_model.js';
import { tr, card, table, statusBadge, priorityBadge, deptLabel, sampleTests, when } from './common.js';

const dayOf = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const parse = (v) => (v ? new Date(String(v).replace(' ', 'T') + (/[zZ]|[+-]\d\d:?\d\d$/.test(String(v)) ? '' : 'Z')) : null);

export function page(L) {
  const host = h('div.lis-stack', spinner());
  (async () => {
    const [S, samples] = await Promise.all([api.get('/api/lis/summary'), api.get('/api/lis/samples', { limit: '400' })]);
    const tests = L.tests;
    const bs = S.byStatus || {};
    const kpi = (label, value, tone, ic, go) => h(`button.lis-kpi.${tone}`, { type: 'button', onclick: go ? () => L.go(go) : null, disabled: !go },
      h('div', h('div.lis-kpi-label', label), h('div.lis-kpi-value', String(value ?? 0))), h('span.lis-kpi-icon', icon(ic, 20)));

    // Tests by department, from the samples' ordered tests.
    const byId = new Map(tests.map((t) => [String(t.id), t]));
    const deptCount = new Map();
    for (const smp of samples) for (const id of [...new Set([...(smp.tests || []).map(String), ...Object.keys(smp.results || {})])]) {
      const t = byId.get(id); if (!t) continue;
      deptCount.set(department(t), (deptCount.get(department(t)) || 0) + 1);
    }
    const maxDept = Math.max(1, ...deptCount.values());
    const deptBars = h('div.lis-bars', [...deptCount.entries()].sort((a, b) => b[1] - a[1]).map(([d, n]) => h('div.lis-bar-row',
      h('div.lis-bar-label', h('span', deptLabel(d)), h('b', tr(`${n} tests`, `${n} فحص`))),
      h('div.lis-bar', h('span', { style: { width: `${(n / maxDept) * 100}%` } })))));

    // The pipeline: samples per status.
    const pipeline = ['Ordered', 'Accepted', 'Processing', 'Completed'];
    const maxP = Math.max(1, ...pipeline.map((k) => bs[k] || 0));
    const pipe = h('div.lis-columns', pipeline.map((k) => h('div.lis-col',
      h('b', String(bs[k] || 0)), h(`div.lis-col-bar.${k.toLowerCase()}`, { style: { height: `${Math.max(4, ((bs[k] || 0) / maxP) * 100)}%` } }), h('span', statusBadge(k)))));

    // The last 7 days: samples registered per day.
    const days = [...Array(7)].map((_, i) => { const d = new Date(); d.setDate(d.getDate() - (6 - i)); return dayOf(d); });
    const perDay = days.map((d) => samples.filter((x) => x.day === d).length);
    const testsPerDay = days.map((d) => samples.filter((x) => x.day === d).reduce((a, x) => a + (x.tests || []).length, 0));
    const maxD = Math.max(1, ...testsPerDay);
    const week = h('div.lis-columns', days.map((d, i) => h('div.lis-col', { title: `${d}: ${perDay[i]} / ${testsPerDay[i]}` },
      h('b', String(testsPerDay[i])), h('div.lis-col-bar.week', { style: { height: `${Math.max(4, (testsPerDay[i] / maxD) * 100)}%` } }),
      h('span.muted', { dir: 'ltr' }, d.slice(5)), h('span.faint', tr(`${perDay[i]} samples`, `${perDay[i]} عينة`)))));

    // Active orders with their turnaround (from collection).
    const target = { STAT: 60, Urgent: 120, Routine: 240 };
    const active = samples.filter((x) => !x.legacy && !['Completed', 'Stored', 'Rejected'].includes(x.status))
      .sort((a, b) => ['STAT', 'Urgent', 'Routine'].indexOf(a.priority) - ['STAT', 'Urgent', 'Routine'].indexOf(b.priority) || a.id - b.id);
    const tat = (x) => {
      const from = parse(x.collectedAt || x.createdAt);
      if (!from) return '—';
      const mins = Math.round(((parse(x.releasedAt) || new Date()) - from) / 60000);
      const over = mins > (target[x.priority] || 240);
      return h(`span.lis-tat${over ? '.over' : ''}`, mins < 60 ? `${mins} ${tr('min', 'د')}` : `${(mins / 60).toFixed(1)} ${tr('h', 'س')}`);
    };
    const orders = table(
      [tr('Sample / barcode', 'العينة / الباركود'), tr('Patient', 'المريض'), tr('Priority', 'الأولوية'), tr('Tests', 'الفحوص'), tr('Status & TAT', 'الحالة وزمن الإنجاز'), ''],
      [...active, ...samples.filter((x) => x.status === 'Completed' && !x.legacy).slice(0, 4)].slice(0, 12).map((x) => {
        const ts = sampleTests(x, tests);
        return [
          h('div', h('b.lis-mono', { dir: 'ltr' }, x.sampleId), h('div.lis-sub.lis-mono', { dir: 'ltr' }, x.barcode || '')),
          h('div', h('b', x.patientName), x.nameAr ? h('div.lis-sub', { dir: 'rtl' }, x.nameAr) : null),
          priorityBadge(x.priority),
          h('div', h('b', tr(`${ts.length} assays`, `${ts.length} فحص`)), h('div.lis-sub.ellipsis', { style: { maxWidth: '240px' } }, ts.map((t) => (t.code || t.name).toUpperCase()).join(', '))),
          h('div', statusBadge(x.status), h('div.lis-sub', tr('TAT ', 'الزمن ')), tat(x)),
          h('div.lis-row-acts', h('button.lis-mini.blue', { type: 'button', onclick: () => L.go('ws', { sample: x.id }) }, tr('Results', 'النتائج')),
            h('button.lis-mini', { type: 'button', onclick: () => L.go('a4', { sample: x.id }) }, tr('Report', 'التقرير'))),
        ];
      }), { empty: tr('No active orders', 'لا توجد طلبات نشطة') });


    put(host,
      card(tr('Main clinical laboratory operations center', 'مركز عمليات المختبر السريري الرئيسي'), {
        sub: tr('Live from the server: every department, sample and turnaround', 'بيانات مباشرة من الخادم لكل الأقسام والعينات وزمن الإنجاز'),
      }, h('div.lis-quick',
        h('button.lis-btn.blue', { type: 'button', onclick: () => L.go('patients') }, icon('person_add_alt_outlined', 18), tr('Register patient & tube label', 'تسجيل مريض وملصق الأنبوب')),
        h('button.lis-btn.green', { type: 'button', onclick: () => L.go('ws') }, icon('science_outlined', 18), tr('Write results', 'كتابة النتائج')),
        h('button.lis-btn.dark', { type: 'button', onclick: () => L.go('a4') }, icon('print_outlined', 18), tr('Print A4 report', 'طباعة تقرير A4')))),
      h('div.lis-kpis',
        kpi(tr('Registered patients', 'المرضى المسجلون'), S.patients, 'blue', 'people_outline', 'patients'),
        kpi(tr('Total samples', 'إجمالي العينات'), S.samples, 'indigo', 'qr_code_2_rounded', 'archive'),
        kpi(tr('Ward orders waiting', 'طلبات الردهات المنتظرة'), bs.Ordered, 'amber', 'schedule_rounded', 'ws'),
        kpi(tr('Samples waiting for results', 'عينات بانتظار النتائج'), (bs.Accepted || 0) + (bs.Received || 0) + (bs.Collected || 0), 'green', 'task_alt_rounded', 'ws'),
        kpi(tr('Results partly written', 'نتائج غير مكتملة'), bs.Processing, 'sky', 'science_outlined', 'ws'),
        kpi(tr('QC rejects today', 'رفض ضبط الجودة اليوم'), S.qcRejected, 'violet', 'multiline_chart_rounded', 'qc'),
        kpi(tr('Completed reports', 'تقارير مكتملة'), bs.Completed, 'green', 'description_outlined', 'archive'),
        kpi(tr('Critical values (LL/HH)', 'القيم الحرجة (LL/HH)'), S.criticalOpen, 'red', 'notification_important_outlined', 'critical'),
        kpi(tr('Reagents low / expired', 'كواشف ناقصة'), S.lowStock, 'red', 'inventory_outlined', 'stock'),
        kpi(tr('STAT / urgent open', 'عاجل / STAT مفتوح'), S.statOpen, 'amber', 'bolt_rounded', 'ws'),
        kpi(tr('Tests ordered (open)', 'فحوص مطلوبة (مفتوحة)'), S.testsOpen, 'sky', 'checklist_rounded', 'ws'),
        kpi(tr('Results still to write', 'نتائج لم تُكتب بعد'), S.testsInPipeline, 'slate', 'hourglass_top_rounded', 'ws')),
      h('div.lis-grid3',
        card(tr('Tests by department', 'الفحوص حسب القسم'), { sub: tr('Live distribution', 'توزيع مباشر') }, deptCount.size ? deptBars : h('div.lis-sub', tr('No tests yet', 'لا توجد فحوص بعد'))),
        card(tr('Sample & result pipeline', 'مسار العينات والنتائج'), { sub: tr('Workflow stages', 'مراحل العمل') }, pipe),
        card(tr('7-day test volume', 'حجم الفحوص خلال 7 أيام'), { sub: tr('Daily throughput', 'الإنتاجية اليومية') }, week)),
      h('div.lis-grid-main',
        card(tr('Active laboratory orders & turnaround (TAT)', 'الطلبات النشطة وزمن الإنجاز'), {
          actions: h('button.lis-link', { type: 'button', onclick: () => L.go('ws') }, tr('Open workstation →', 'فتح محطة العمل ←')),
        }, orders),
        card(tr('Department workload', 'عبء العمل حسب القسم'), null,
          deptCount.size ? deptBars.cloneNode(true) : h('div.lis-sub', '—'),
          S.lowStock ? h('div.lis-warn', icon('inventory_outlined', 16), tr(`${S.lowStock} reagent(s) at or below minimum stock`, `${S.lowStock} من الكواشف عند الحد الأدنى أو أقل`)) : null,
          S.unmatched ? h('div.lis-warn', icon('settings_input_component_outlined', 16), tr(`${S.unmatched} analyzer result(s) held unmatched`, `${S.unmatched} نتيجة جهاز غير مطابقة بانتظار المراجعة`)) : null)),
      h('div.lis-sub', { style: { textAlign: 'end' } }, tr(`Updated ${when(new Date().toISOString())}`, `آخر تحديث ${when(new Date().toISOString())}`)));
  })().catch((e) => put(host, h('div.empty', String(e.message || e))));
  return host;
}
