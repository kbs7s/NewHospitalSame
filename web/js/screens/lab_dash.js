// The lab's operations dashboard (the BioMed LIS "Main dashboard"): what is
// waiting, today's work and turnaround, abnormal and critical results, the
// load by department, and the last 7 days. Everything comes from the
// server's lab orders and saved reports.
import { api } from '../api.js';
import { isArabic } from '../i18n.js';
import { h, put, icon, button, spinner } from '../ui.js';
import { kpiGrid, kpi, dashCard, dashTable, dashTag, topBars, appAlert } from '../dash.js';
import { today } from '../kit.js';
import { department, rangeFor, labFlagFull, isCritical } from '../lab_model.js';

const t = (en, ar) => (isArabic() ? ar : en);
const deptName = (d) => ({ Hematology: t('Hematology', 'أمراض الدم'), Hormones: t('Hormones', 'الهرمونات'), Chemistry: t('Chemistry', 'الكيمياء') }[d] || d);
const dayOf = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const parseTime = (v) => (v ? new Date(String(v).replace(' ', 'T') + (/[zZ]|[+-]\d\d:?\d\d$/.test(String(v)) ? '' : 'Z')) : null);

/**
 * tests: the catalog; requests: open orders (status 'ordered').
 * on: { start(orders), openReport(rep), trend(rep), page(i) }
 */
export function labDashboard({ tests, requests, on }) {
  const host = h('div.page-pad', { style: { paddingBottom: '96px', display: 'flex', flexDirection: 'column', gap: '12px' } }, spinner());
  const byId = new Map((tests || []).map((x) => [String(x.id), x]));

  (async () => {
    const days = [...Array(7)].map((_, i) => { const d = new Date(); d.setDate(d.getDate() - (6 - i)); return dayOf(d); });
    const [week, resulted] = await Promise.all([
      Promise.all(days.map((d) => api.get('/api/lab/reports', { day: d }).catch(() => []))),
      api.page('/api/lab/orders', { status: 'resulted' }, 0, 200).then((p) => p.items).catch(() => []),
    ]);
    const todays = week[6] || [];

    // Every result of today's reports with its flag.
    const results = [];
    for (const rep of todays) {
      for (const [id, value] of Object.entries(rep.results || {})) {
        const test = byId.get(String(id));
        if (!test || !String(value).trim()) continue;
        results.push({ rep, test, value, flag: labFlagFull(test, value, rangeFor(rep.gender || 'Male', test)) });
      }
    }
    const abnormal = results.filter((r) => r.flag && r.flag !== 'N');
    const critical = results.filter((r) => isCritical(r.flag));

    // Turnaround of the orders answered today (ordered → resulted), in minutes.
    const tat = resulted
      .map((o) => ({ a: parseTime(o.orderedAt), b: parseTime(o.resultedAt) }))
      .filter(({ a, b }) => a && b && !Number.isNaN(a) && !Number.isNaN(b) && dayOf(b) === today())
      .map(({ a, b }) => (b - a) / 60000).filter((m) => m >= 0).sort((x, y) => x - y);
    const median = tat.length ? tat[Math.floor(tat.length / 2)] : null;
    const tatText = median == null ? '—' : median < 60 ? `${Math.round(median)} ${t('min', 'د')}` : `${(median / 60).toFixed(1)} ${t('h', 'س')}`;

    // Waiting requests by patient, urgent first.
    const waiting = new Map();
    for (const o of requests) { if (!waiting.has(o.pid)) waiting.set(o.pid, []); waiting.get(o.pid).push(o); }
    const waitingList = [...waiting.values()].sort((a, b) => Number(b.some((o) => o.priority === 'urgent')) - Number(a.some((o) => o.priority === 'urgent'))
      || String(a[0].orderedAt).localeCompare(String(b[0].orderedAt)));
    const urgent = requests.filter((o) => o.priority === 'urgent').length;

    const load = new Map();
    for (const r of results) load.set(department(r.test), (load.get(department(r.test)) || 0) + 1);

    const maxDay = Math.max(1, ...week.map((x) => x.length));
    const weekBars = h('div', { style: { display: 'flex', alignItems: 'flex-end', gap: '10px', height: '150px', padding: '8px 4px 0' } },
      week.map((list, i) => h('div', { style: { flex: 1, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: '4px', height: '100%', justifyContent: 'flex-end' } },
        h('b', { style: { fontSize: '12px' } }, String(list.length)),
        h('div', { title: `${days[i]}: ${list.length}`, style: { width: '100%', maxWidth: '42px', height: `${Math.max(3, (list.length / maxDay) * 100)}%`, borderRadius: '6px 6px 2px 2px', background: i === 6 ? 'var(--brand)' : 'color-mix(in srgb, var(--brand) 35%, var(--surface))' } }),
        h('span.muted', { dir: 'ltr', style: { fontSize: '11px' } }, days[i].slice(5)))));

    const flagTone = (f) => (isCritical(f) ? 'surgery' : f === 'H' || f === 'L' || f === 'A' ? 'warning' : 'success');

    // put() skips the nulls (replaceChildren would print "null").
    put(host,
      critical.length ? appAlert({
        kind: 'error', icon: 'notification_important_rounded',
        title: t(`${critical.length} critical result(s) today`, `${critical.length} نتيجة حرجة اليوم`),
        text: t('Critical (panic) values must be phoned to the treating doctor and recorded on the report.', 'يجب إبلاغ الطبيب المعالج هاتفياً بالقيم الحرجة وتسجيل ذلك في التقرير.'),
      }) : null,
      kpiGrid([
        kpi({ value: waiting.size, label: t('Patients waiting', 'مرضى بالانتظار'), detail: t(`${requests.length} tests requested`, `${requests.length} فحص مطلوب`), onClick: () => on.page(0) }),
        kpi({ value: urgent, label: t('Urgent requests', 'طلبات عاجلة'), detail: urgent ? t('Do these first', 'تُنجز أولاً') : t('None', 'لا يوجد') }),
        kpi({ value: todays.length, label: t('Reports today', 'تقارير اليوم'), detail: t(`${results.length} results`, `${results.length} نتيجة`), onClick: () => on.page(3) }),
        kpi({ value: tatText, label: t('Median turnaround', 'متوسط زمن الإنجاز'), detail: t(`${tat.length} requests answered today`, `${tat.length} طلب أُنجز اليوم`) }),
        kpi({ value: abnormal.length, label: t('Abnormal results', 'نتائج غير طبيعية'), detail: t('Today', 'اليوم') }),
        kpi({ value: critical.length, label: t('Critical results', 'نتائج حرجة'), detail: critical.length ? t('Check they were reported', 'تأكد من الإبلاغ') : t('None today', 'لا يوجد اليوم') }),
      ]),
      h('div.lab-cols',
        h('div.lab-main',
          dashCard({
            title: t('Waiting requests', 'الطلبات المنتظرة'), icon: 'assignment_outlined', iconColor: 'var(--warning)',
            child: dashTable({
              columns: [t('Patient', 'المريض'), t('Tests', 'الفحوص'), t('Doctor', 'الطبيب'), ''], flex: [3, 5, 2, 1.4],
              empty: t('Nothing waiting', 'لا يوجد طلبات منتظرة'),
              rows: waitingList.slice(0, 12).map((list) => ({
                cells: [
                  h('div', h('b', list[0].patientName || list[0].pid), list.some((o) => o.priority === 'urgent') ? h('div', dashTag(t('Urgent', 'عاجل'), 'surgery')) : null),
                  h('span.muted', { style: { fontSize: '12.5px' } }, list.map((o) => o.testName).join('، ')),
                  h('span.muted', list.map((o) => o.patientDoctor).find(Boolean) || ''),
                  button(t('Start', 'ابدأ'), { kind: 'tonal', small: true, icon: 'science_outlined', onClick: () => on.start(list) }),
                ],
              })),
            }),
          }),
          dashCard({
            title: t('Critical and abnormal results today', 'النتائج الحرجة وغير الطبيعية اليوم'), icon: 'warning_amber_rounded', iconColor: 'var(--surgery)',
            child: dashTable({
              columns: [t('Patient', 'المريض'), t('Test', 'الفحص'), t('Result', 'النتيجة'), t('Flag', 'العلامة'), ''], flex: [3, 3, 2, 1, 1.6],
              empty: t('No abnormal results today', 'لا توجد نتائج غير طبيعية اليوم'),
              rows: abnormal.sort((a, b) => Number(isCritical(b.flag)) - Number(isCritical(a.flag))).slice(0, 15).map((r) => ({
                cells: [
                  h('b', r.rep.patientName || r.rep.pid || ''),
                  h('span', r.test.name),
                  h('b', { dir: 'ltr', style: { color: isCritical(r.flag) ? 'var(--surgery)' : 'inherit' } }, `${r.value} ${r.test.unit || ''}`),
                  dashTag(r.flag, flagTone(r.flag)),
                  h('div', { style: { display: 'flex', gap: '2px' } },
                    button(t('Open', 'فتح'), { kind: 'text', small: true, onClick: () => on.openReport(r.rep) }),
                    r.rep.pid || r.rep.patientName ? button('', { kind: 'text', small: true, icon: 'timeline_outlined', title: t('Trend', 'المنحنى'), onClick: () => on.trend(r.rep, r.test.id) }) : null),
                ],
              })),
            }),
          })),
        h('div.lab-side',
          dashCard({ title: t('Results by department today', 'النتائج حسب القسم اليوم'), icon: 'donut_small_outlined', child: topBars([...load.entries()].map(([d, n]) => [deptName(d), n]), t('No results yet today', 'لا توجد نتائج اليوم بعد')) }),
          dashCard({ title: t('Reports, last 7 days', 'التقارير خلال 7 أيام'), icon: 'bar_chart_rounded', child: weekBars }),
          dashCard({
            title: t('Quick actions', 'إجراءات سريعة'), icon: 'bolt_rounded',
            child: h('div', { style: { display: 'flex', flexDirection: 'column', gap: '8px', paddingTop: '4px' } },
              button(t('New report', 'تقرير جديد'), { icon: 'add_rounded', onClick: () => on.page(0, true) }),
              button(t('Archive and trends', 'الأرشيف والمنحنيات'), { kind: 'outlined', icon: 'inventory_2_outlined', onClick: () => on.page(3) }),
              button(t('Test catalog', 'دليل الفحوص'), { kind: 'outlined', icon: 'checklist_rounded', onClick: () => on.page(2) })),
          }))),
    );
  })().catch((e) => host.replaceChildren(h('div.empty', icon('error_outline_rounded', 28), String(e.message || e))));
  return host;
}
