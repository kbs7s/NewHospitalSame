// The lab department as the BioMed LIS program ("BioMed Main Clinical
// LIS"): one grouped menu with fourteen pages, everything kept on the
// server (/api/lis and /api/lab). Core operations: dashboard, patient
// registration, samples & barcodes, the result-entry workstation,
// validation & approval, the critical results log. Specialised: cultures &
// AST, the A4 report, the archive & trends. Quality and admin: Westgard QC,
// analyzers & HIS orders, the test catalog, reagents & billing, settings,
// permissions & audit.
import { api } from '../api.js';
import { s } from '../i18n.js';
import { h, put, icon, iconButton, spinner, toast } from '../ui.js';
import { labSettings } from '../lab_model.js';
import { state } from '../state.js';
import { tr } from './lis/common.js';

const PAGES = {
  dash: () => import('./lis/dashboard.js'),
  patients: () => import('./lis/patients.js'),
  samples: () => import('./lis/samples.js'),
  ws: () => import('./lis/workstation.js'),
  verify: () => import('./lis/verify.js'),
  critical: () => import('./lis/critical.js'),
  micro: () => import('./lis/micro.js'),
  a4: () => import('./lis/report.js'),
  archive: () => import('./lis/report.js'),
  qc: () => import('./lis/qc.js'),
  analyzers: () => import('./lis/analyzers.js'),
  catalog: () => import('./lis/catalog.js'),
  stock: () => import('./lis/stock.js'),
  settings: () => import('./lis/admin.js'),
};
// Pages opened by number before 1.28 (admin's "Lab tests" opens the catalog).
const OLD = { 0: 'ws', 1: 'a4', 2: 'catalog', 3: 'archive', 4: 'settings', 5: 'dash' };

export function render(el, ctx) {
  let page = OLD[ctx.params?.page] || ctx.params?.page || 'dash';
  if (!PAGES[page]) page = 'dash';
  let params = {};
  let tests = null;
  let a4 = labSettings({});
  let lis = { approvers: [], verifiers: [], canRelease: true, canVerify: true };
  let summary = null;
  let loadError = null;
  let cleanup = null;
  let seq = 0;

  const alertHost = h('div');
  const navHost = h('nav.lab-nav', { 'aria-label': tr('Lab', 'المختبر') });
  const body = h('div.lab-content');
  if (ctx.layer) el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.deptLab)));
  el.append(h('div.lis-root', alertHost, h('div.lab-shell', navHost, body)));

  async function loadSummary() {
    try { summary = await api.get('/api/lis/summary'); } catch { /* keep */ }
    drawNav(); drawAlert();
  }
  async function loadAll() {
    try {
      const [t, st, ls] = await Promise.all([
        api.get('/api/lab/tests', { includeInactive: 'true' }),
        api.get('/api/lab/settings').catch(() => ({})),
        api.get('/api/lis/settings').catch(() => null),
      ]);
      tests = t; a4 = labSettings(st); if (ls) lis = ls;
      loadError = null;
    } catch (e) { loadError = e.message; }
    await loadSummary();
    drawPage();
  }

  const L = {
    get tests() { return tests; },
    get a4() { return a4; },
    set a4(v) { a4 = v; },
    get lis() { return lis; },
    set lis(v) { lis = v; },
    get summary() { return summary; },
    get params() { return params; },
    user: state.user,
    ctx,
    go(id, p = {}) { page = id; params = p; drawNav(); drawPage(); body.scrollTop = 0; el.closest('.page')?.scrollTo?.({ top: 0 }); },
    refreshSummary: loadSummary,
    async reloadTests() { try { tests = await api.get('/api/lab/tests', { includeInactive: 'true' }); } catch { /* keep */ } },
  };

  function drawAlert() {
    const n = summary?.criticalOpen || 0;
    put(alertHost, n ? h('div.lis-alert',
      icon('notification_important_rounded', 20),
      h('b', tr(`Critical panic value alert: ${n} result(s) not yet read back to a clinician`, `تنبيه قيمة حرجة: ${n} نتيجة حرجة لم يُبلَّغ عنها الطبيب بعد`)),
      h('button', { type: 'button', onclick: () => L.go('critical') }, tr('Open the critical log', 'فتح سجل القيم الحرجة'))) : null);
  }

  function drawNav() {
    const S = summary || {};
    const b = (n, tone) => (n ? h(`span.lab-nav-badge.${tone}`, String(n)) : null);
    const open = (S.byStatus ? ['Ordered', 'Collected', 'Received', 'Accepted', 'Processing'].reduce((a, k) => a + (S.byStatus[k] || 0), 0) : 0);
    const groups = [
      [tr('Core operations', 'العمليات الأساسية'), [
        ['dash', tr('Main dashboard', 'لوحة التحكم الرئيسية'), 'space_dashboard_outlined', h('span.lab-nav-live', tr('Live', 'مباشر'))],
        ['patients', tr('Patient registration', 'تسجيل المرضى'), 'person_add_alt_outlined', b(S.patients, 'slate')],
        ['samples', tr('Samples & barcodes', 'العينات والباركود'), 'qr_code_2_rounded', b(open, 'blue')],
        ['ws', tr('Result entry workstation', 'محطة إدخال النتائج'), 'science_outlined', b(S.byStatus?.Processing, 'amber')],
        ['verify', tr('Validation & approval', 'التحقق والاعتماد'), 'fact_check_outlined', b(S.pendingVerification, 'violet')],
        ['critical', tr('Critical results log', 'سجل النتائج الحرجة'), 'notification_important_outlined', b(S.criticalOpen, 'red')],
      ]],
      [tr('Specialised & reports', 'التخصصي والتقارير'), [
        ['micro', tr('Microbiology & AST', 'الأحياء المجهرية والحساسية'), 'coronavirus_outlined', null],
        ['a4', tr('A4 report generator', 'مولّد تقرير A4'), 'description_outlined', null],
        ['archive', tr('Patient archive & trends', 'أرشيف المرضى والمنحنيات'), 'inventory_2_outlined', null],
      ]],
      [tr('Quality, analyzers & admin', 'الجودة والأجهزة والإدارة'), [
        ['qc', tr('Quality control (Westgard)', 'ضبط الجودة (Westgard)'), 'multiline_chart_rounded', b(S.qcRejected, 'red')],
        ['analyzers', tr('Analyzers & HIS hub', 'الأجهزة وربط المستشفى'), 'settings_input_component_outlined', b(S.unmatched, 'amber')],
        ['catalog', tr('Test catalog & ranges', 'دليل الفحوص والقيم المرجعية'), 'checklist_rounded', null],
        ['stock', tr('Reagents & billing', 'الكواشف والحسابات'), 'inventory_outlined', b(S.lowStock, 'red')],
        ['settings', tr('Settings, roles & audit', 'الإعدادات والصلاحيات والتدقيق'), 'admin_panel_settings_outlined', null],
      ]],
    ];
    const scan = h('input.box.dense', { type: 'search', placeholder: tr('Scan sample barcode…', 'امسح باركود العينة...'), dir: 'ltr' });
    scan.addEventListener('keydown', async (e) => {
      if (e.key !== 'Enter' || !scan.value.trim()) return;
      const code = scan.value.trim();
      try {
        const hits = await api.get('/api/lis/samples', { q: code, limit: '5' });
        const exact = hits.find((x) => x.sampleId === code || x.barcode === code) || hits[0];
        if (!exact) return toast(tr(`No sample ${code}`, `لا توجد عينة ${code}`), 'error');
        scan.value = '';
        L.go('ws', { sample: exact.id });
      } catch (err) { toast(s.couldNotLoad(err.message), 'error'); }
    });
    put(navHost, h('label.lis-scan', icon('qr_code_scanner_rounded', 18), scan),
      groups.map(([title, items]) => h('div.lab-nav-group',
        h('div.lab-nav-title', title),
        items.map(([id, label, ic, badge]) => h(`button.lab-nav-item${page === id ? '.on' : ''}`, { type: 'button', 'aria-current': page === id ? 'page' : null, onclick: () => L.go(id) },
          icon(ic, 19), h('span.lab-nav-label', label), badge)))));
  }

  async function drawPage() {
    const my = ++seq;
    if (cleanup) { try { cleanup(); } catch { /* ignore */ } cleanup = null; }
    if (tests == null) return put(body, loadError ? h('div.empty', s.couldNotLoad(loadError)) : spinner());
    put(body, spinner());
    try {
      const mod = await PAGES[page]();
      if (my !== seq) return;
      const fn = page === 'archive' ? mod.archivePage : page === 'a4' ? mod.reportPage : mod.page;
      const out = fn(L);
      const node = out?.el || out;
      cleanup = out?.cleanup || null;
      put(body, h('div.lis-page', node));
    } catch (e) {
      console.error(e);
      if (my === seq) put(body, h('div.empty', s.couldNotLoad(e.message)));
    }
  }

  drawNav();
  drawPage();
  loadAll();
  const timer = setInterval(() => { if (!document.hidden) loadSummary(); }, 30000);
  return () => { clearInterval(timer); if (cleanup) cleanup(); };
}
