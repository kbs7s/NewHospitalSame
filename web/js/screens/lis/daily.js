// The lab's daily / period report: for any days, the samples, patients and
// tests, the departments and the most-asked tests, the critical values,
// what was invoiced and collected, and a line per day. Prints on A4 and
// exports to Excel (CSV).
import { api } from '../../api.js';
import { h, put, toast, spinner, icon } from '../../ui.js';
import { money, hospitalName, logoUrl } from '../../state.js';
import { department } from '../../lab_model.js';
import { downloadCsv } from '../../csv.js';
import * as H from '../../print/house.js';
import { printFlow, PAPER } from '../../print/engine.js';
import { tr, card, table, input, deptLabel, sampleTests } from './common.js';

const pad = (n) => String(n).padStart(2, '0');
const ymd = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const utcDay = (v) => { if (!v) return ''; const d = new Date(String(v).replace(' ', 'T') + (/[zZ]$/.test(String(v)) ? '' : 'Z')); return Number.isNaN(d.getTime()) ? '' : ymd(d); };

/** The figures of a period from its samples and critical values. */
function figures(samples, criticals, tests) {
  const live = samples.filter((x) => x.status !== 'Rejected');
  const byDept = new Map();
  const byTest = new Map();
  const byDay = new Map();
  let testCount = 0;
  let invoiced = 0;
  let collected = 0;
  for (const x of live) {
    const ts = sampleTests(x, tests);
    testCount += ts.length;
    for (const t of ts) {
      byDept.set(department(t), (byDept.get(department(t)) || 0) + 1);
      const k = t.id;
      const cur = byTest.get(k) || { t, n: 0 };
      cur.n++;
      byTest.set(k, cur);
    }
    const amount = x.invoiceId ? x.invoiceTotal || 0 : x.fee || 0;
    const paid = x.invoiceId ? x.invoicePaid || 0 : x.paid ? x.fee || 0 : 0;
    if (x.invoiceId && x.invoiceStatus === 'cancelled') continue;
    invoiced += amount;
    collected += paid;
    const d = byDay.get(x.day) || { samples: 0, tests: 0, amount: 0, paid: 0 };
    d.samples++; d.tests += ts.length; d.amount += amount; d.paid += paid;
    byDay.set(x.day, d);
  }
  return {
    samples: live.length,
    rejected: samples.length - live.length,
    patients: new Set(live.map((x) => x.labPatientId ?? x.patientName)).size,
    tests: testCount,
    done: live.filter((x) => ['Completed', 'Stored'].includes(x.status)).length,
    critical: criticals.length,
    invoiced, collected, outstanding: invoiced - collected,
    byDept: [...byDept.entries()].sort((a, b) => b[1] - a[1]),
    byTest: [...byTest.values()].sort((a, b) => b.n - a.n),
    byDay: [...byDay.entries()].sort((a, b) => a[0].localeCompare(b[0])),
  };
}

export function page(L) {
  let from = ymd(new Date());
  let to = from;
  let data = null;
  const host = h('div.lis-stack');
  const out = h('div.lis-stack');

  async function load() {
    put(out, spinner());
    try {
      const [samples, crit] = await Promise.all([
        api.get('/api/lis/samples', { from, to, limit: '5000', brief: '1' }),
        api.get('/api/lis/critical', { all: '1' }).catch(() => []),
      ]);
      const criticals = crit.filter((c) => { const d = utcDay(c.detectedAt); return d >= from && d <= to; });
      data = { samples, criticals, f: figures(samples, criticals, L.tests) };
    } catch (e) { data = null; toast(e.message, 'error'); }
    paint();
  }

  const period = () => (from === to ? from : `${from} → ${to}`);

  function print() {
    if (!data) return;
    const F = data.f;
    const s = H.hs(PAPER.a4);
    const accent = H.CLINICAL;
    const ar = document.documentElement.dir === 'rtl';
    const lab = L.a4.raw?.labName || hospitalName();
    printFlow([
      H.header({ hospital: lab, logo: logoUrl(), badge: tr('Lab report for the period', 'تقرير المختبر للفترة'), sub: period(), refs: [period()], accent, s }),
      H.card([[tr('Samples', 'العينات'), String(F.samples)], [tr('Patients', 'المرضى'), String(F.patients)], [tr('Tests', 'الفحوص'), String(F.tests)],
        [tr('Completed', 'مكتملة'), String(F.done)], [tr('Critical values', 'قيم حرجة'), String(F.critical)], [tr('Rejected', 'مرفوضة'), String(F.rejected)],
        [tr('Invoiced', 'المفوتر'), money(F.invoiced)], [tr('Collected', 'المحصّل'), money(F.collected)], [tr('Outstanding', 'غير المدفوع'), money(F.outstanding)]], s, { cols: 3 }),
      H.title(tr('Per day', 'حسب اليوم'), s, accent),
      H.table({ headers: [tr('Day', 'اليوم'), tr('Samples', 'العينات'), tr('Tests', 'الفحوص'), tr('Invoiced', 'المفوتر'), tr('Collected', 'المحصّل')], widths: ['1.4fr', '1fr', '1fr', '1.4fr', '1.4fr'], centered: [1, 2], accent, s,
        rows: F.byDay.map(([d, x]) => [d, String(x.samples), String(x.tests), money(x.amount), money(x.paid)]),
        foot: [tr('Total', 'المجموع'), String(F.samples), String(F.tests), money(F.invoiced), money(F.collected)] }),
      H.title(tr('Per department', 'حسب القسم'), s, accent),
      H.table({ headers: [tr('Department', 'القسم'), tr('Tests', 'الفحوص')], widths: ['3fr', '1fr'], centered: [1], accent, s, rows: F.byDept.map(([d, n]) => [deptLabel(d), String(n)]) }),
      H.title(tr('Tests', 'الفحوص'), s, accent),
      H.table({ headers: [tr('Code', 'الرمز'), tr('Test', 'الفحص'), tr('Count', 'العدد')], widths: ['1fr', '3fr', '1fr'], centered: [2], accent, s,
        rows: F.byTest.slice(0, 60).map(({ t, n }) => [(t.code || '').toUpperCase(), t.name, String(n)]) }),
    ], { size: PAPER.a4, margin: 12, title: `lab-report-${from}-${to}`, rtl: ar });
  }

  function csv() {
    if (!data) return;
    downloadCsv(`lab-${from}-${to}`, [tr('Sample', 'العينة'), tr('Day', 'اليوم'), tr('Patient', 'المريض'), tr('Tests', 'الفحوص'), tr('Status', 'الحالة'), tr('Invoice', 'الفاتورة'), tr('Amount', 'المبلغ'), tr('Paid', 'المدفوع')],
      data.samples.map((x) => [x.sampleId, x.day, x.patientName, sampleTests(x, L.tests).map((t) => (t.code || t.name).toUpperCase()).join(' '), x.status, x.invoiceNumber || '', x.invoiceId ? x.invoiceTotal : x.fee ?? '', x.invoiceId ? x.invoicePaid : x.paid ? x.fee ?? '' : 0]));
  }

  function paint() {
    if (!data) return put(out, h('div.lis-sub', '—'));
    const F = data.f;
    const kpi = (label, value, tone) => h(`div.lis-kpi.${tone}`, h('div', h('div.lis-kpi-label', label), h('div.lis-kpi-value', String(value))));
    put(out,
      h('div.lis-kpis',
        kpi(tr('Samples', 'العينات'), F.samples, 'indigo'), kpi(tr('Patients', 'المرضى'), F.patients, 'blue'), kpi(tr('Tests', 'الفحوص'), F.tests, 'sky'),
        kpi(tr('Completed', 'مكتملة'), F.done, 'green'), kpi(tr('Critical values', 'قيم حرجة'), F.critical, 'red'), kpi(tr('Rejected', 'مرفوضة'), F.rejected, 'slate')),
      h('div.lis-kpis',
        kpi(tr('Invoiced', 'المفوتر'), money(F.invoiced), 'blue'), kpi(tr('Collected', 'المحصّل'), money(F.collected), 'green'), kpi(tr('Outstanding', 'غير المدفوع'), money(F.outstanding), 'amber')),
      h('div.lis-grid2',
        card(tr('Per day', 'حسب اليوم'), null, table([tr('Day', 'اليوم'), tr('Samples', 'العينات'), tr('Tests', 'الفحوص'), tr('Invoiced', 'المفوتر'), tr('Collected', 'المحصّل')],
          F.byDay.map(([d, x]) => [h('span.lis-mono', { dir: 'ltr' }, d), String(x.samples), String(x.tests), h('span.lis-mono', { dir: 'ltr' }, money(x.amount)), h('span.lis-mono', { dir: 'ltr' }, money(x.paid))]), { empty: tr('No samples in this period', 'لا توجد عينات في هذه الفترة') })),
        card(tr('Per department', 'حسب القسم'), null, table([tr('Department', 'القسم'), tr('Tests', 'الفحوص')], F.byDept.map(([d, n]) => [deptLabel(d), h('b', String(n))]), { empty: '—' }))),
      card(tr('Tests asked for', 'الفحوص المطلوبة'), null, table([tr('Code', 'الرمز'), tr('Test', 'الفحص'), tr('Count', 'العدد')],
        F.byTest.slice(0, 60).map(({ t, n }) => [h('b.lab-code', { dir: 'ltr' }, (t.code || '').toUpperCase()), h('span', { dir: 'auto' }, t.name), h('b', String(n))]), { empty: '—' })));
  }

  const fromIn = input(from, { type: 'date' });
  const toIn = input(to, { type: 'date' });
  fromIn.onchange = () => { from = fromIn.value || from; if (to < from) { to = from; toIn.value = to; } load(); };
  toIn.onchange = () => { to = toIn.value || to; if (to < from) { from = to; fromIn.value = from; } load(); };
  const quick = (label, f) => h('button.lis-chip', { type: 'button', onclick: () => { [from, to] = f(); fromIn.value = from; toIn.value = to; load(); } }, label);
  const today = () => { const d = ymd(new Date()); return [d, d]; };
  const yesterday = () => { const d = new Date(); d.setDate(d.getDate() - 1); return [ymd(d), ymd(d)]; };
  const week = () => { const d = new Date(); const s = new Date(d); s.setDate(d.getDate() - 6); return [ymd(s), ymd(d)]; };
  const month = () => { const d = new Date(); return [ymd(new Date(d.getFullYear(), d.getMonth(), 1)), ymd(d)]; };
  put(host,
    card(tr('Daily & period lab report', 'التقرير اليومي ولفترة'), { sub: tr('Samples, tests, departments, critical values and money for any days', 'العينات والفحوص والأقسام والقيم الحرجة والمبالغ لأي فترة') },
      h('div.lis-toolbar', fromIn, toIn, quick(tr('Today', 'اليوم'), today), quick(tr('Yesterday', 'أمس'), yesterday), quick(tr('Last 7 days', 'آخر 7 أيام'), week), quick(tr('This month', 'هذا الشهر'), month),
        h('span', { style: { flex: 1 } }),
        h('button.lis-btn.dark', { type: 'button', onclick: print }, icon('print_outlined', 18), tr('Print A4', 'طباعة A4')),
        h('button.lis-btn.outline', { type: 'button', onclick: csv }, icon('file_download_outlined', 18), tr('Excel (CSV)', 'Excel (CSV)')))),
    out);
  load();
  return host;
}
