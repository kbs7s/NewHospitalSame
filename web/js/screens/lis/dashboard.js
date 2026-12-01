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
    const pipeline = ['Collected', 'Received', 'Accepted', 'Processing', 'Completed', 'Rejected'];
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

    const rejects = samples.filter((x) => x.status === 'Rejected');
    const reasons = new Map();
    for (const x of rejects) reasons.set(x.rejectReason || '—', (reasons.get(x.rejectReason || '—') || 0) + 1);

    put(host,
      card(tr('Main clinical laboratory operations center', 'مركز عمليات المختبر السريري الرئيسي'), {
        sub: tr('Live from the server: every department, sample, turnaround and verification queue', 'بيانات مباشرة من الخادم لكل الأقسام والعينات وزمن الإنجاز وقوائم التحقق'),
      }, h('div.lis-quick',
        h('button.lis-btn.blue', { type: 'button', onclick: () => L.go('patients') }, icon('person_add_alt_outlined', 18), tr('Register patient', 'تسجيل مريض')),
        h('button.lis-btn.indigo', { type: 'button', onclick: () => L.go('samples') }, icon('qr_code_2_rounded', 18), tr('New order / sample', 'طلب / عينة جديدة')),
        h('button.lis-btn.green', { type: 'button', onclick: () => L.go('ws') }, icon('science_outlined', 18), tr('Enter results', 'إدخال النتائج')),
        h('button.lis-btn.violet', { type: 'button', onclick: () => L.go('verify') }, icon('fact_check_outlined', 18), tr('Verify queue', 'قائمة التحقق')),
        h('button.lis-btn.dark', { type: 'button', onclick: () => L.go('a4') }, icon('print_outlined', 18), tr('Print A4 report', 'طباعة تقرير A4')))),
      h('div.lis-kpis',
        kpi(tr('Registered patients', 'المرضى المسجلون'), S.patients, 'blue', 'people_outline', 'patients'),
        kpi(tr('Total samples', 'إجمالي العينات'), S.samples, 'indigo', 'qr_code_2_rounded', 'samples'),
        kpi(tr('Awaiting collection', 'بانتظار السحب'), bs.Ordered, 'amber', 'schedule_rounded', 'samples'),
        kpi(tr('Samples accepted', 'عينات مقبولة'), (bs.Accepted || 0) + (bs.Received || 0) + (bs.Collected || 0), 'green', 'task_alt_rounded', 'samples'),
        kpi(tr('In processing', 'قيد التحليل'), bs.Processing, 'sky', 'science_outlined', 'ws'),
        kpi(tr('Awaiting verification', 'بانتظار التحقق'), S.pendingVerification, 'violet', 'fact_check_outlined', 'verify'),
        kpi(tr('Completed reports', 'تقارير مكتملة'), bs.Completed, 'green', 'description_outlined', 'archive'),
        kpi(tr('Critical values (LL/HH)', 'القيم الحرجة (LL/HH)'), S.criticalOpen, 'red', 'notification_important_outlined', 'critical'),
        kpi(tr('Rejected samples', 'عينات مرفوضة'), bs.Rejected, 'red', 'block_rounded', 'samples'),
        kpi(tr('STAT / urgent open', 'عاجل / STAT مفتوح'), S.statOpen, 'amber', 'bolt_rounded', 'samples'),
        kpi(tr('Tests ordered (open)', 'فحوص مطلوبة (مفتوحة)'), S.testsOpen, 'sky', 'checklist_rounded', 'ws'),
        kpi(tr('Tests in pipeline', 'فحوص قيد الإنجاز'), S.testsInPipeline, 'slate', 'hourglass_top_rounded', 'verify')),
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
          h('div.lis-sec-title', tr('Sample rejection reasons', 'أسباب رفض العينات')),
          rejects.length ? h('div.lis-reasons', [...reasons.entries()].map(([r, n]) => h('div', h('span', r), h('b', String(n)))))
            : h('div.lis-ok', tr('No rejected samples (100% pre-analytical acceptance).', 'لا توجد عينات مرفوضة (قبول 100% قبل التحليل).')),
          S.lowStock ? h('div.lis-warn', icon('inventory_outlined', 16), tr(`${S.lowStock} reagent(s) at or below minimum stock`, `${S.lowStock} من الكواشف عند الحد الأدنى أو أقل`)) : null,
          S.unmatched ? h('div.lis-warn', icon('settings_input_component_outlined', 16), tr(`${S.unmatched} analyzer result(s) held unmatched`, `${S.unmatched} نتيجة جهاز غير مطابقة بانتظار المراجعة`)) : null)),
      h('div.lis-sub', { style: { textAlign: 'end' } }, tr(`Updated ${when(new Date().toISOString())}`, `آخر تحديث ${when(new Date().toISOString())}`)));
  })().catch((e) => put(host, h('div.empty', String(e.message || e))));
  return host;
}
