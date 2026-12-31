// Starts the program: language, theme, hospital branding, split-screen sign-in,
// and the upgraded precision clinical workstation shell with Command Palette.
import { api, setSignedOutHandler, setSecurityHooks, APP_VERSION } from './api.js';
import { stepUpDialog, twoFactorDialog } from './security_dialogs.js';
import { initLanguage, setLanguage, s, isArabic } from './i18n.js';
import { state, loadBranding, loadAccess, hospitalName, logoUrl, applyTheme, can, themeMode, setThemeMode } from './state.js';
import { h, icon, clear, button, field, toast, dialog } from './ui.js';
import { groupsFor } from './nav.js';
import { SCREENS } from './screens/index.js';
import { store } from './store.js';
import { startNotifications, stopNotifications, unreadCount, onNotifications, showPanel } from './notifications.js';
import { resetPatients } from './patients_store.js';
import { openCommandPalette } from './command_palette.js';
import { startErrorReports } from './error_report.js';

const root = document.getElementById('app');
const tr = (en, ar) => (isArabic() ? ar : en);

let demoInfo = null;

async function probeHealth() {
  try {
    const hInfo = await api.get('/api/health');
    demoInfo = hInfo && hInfo.demo ? hInfo : null;
    return true;
  } catch {
    demoInfo = null;
    return false;
  }
}

let securityPageOpen = false;

// 1.33.0: on a plain-HTTP address, a small bar points to the secure one
// (the hospital certificate is trusted once per device: /secure.html).
async function secureHint() {
  if (location.protocol !== 'http:' || ['localhost', '127.0.0.1'].includes(location.hostname)) return;
  try { if (Number(store.get('https_hint_until') || 0) > Date.now()) return; } catch { /* storage blocked */ }
  let t;
  try { t = await (await fetch('/api/tls', { cache: 'no-store' })).json(); } catch { return; }
  if (!t || !t.https) return;
  const close = () => { bar.remove(); try { store.set('https_hint_until', String(Date.now() + 7 * 864e5)); } catch { /* ignore */ } };
  const bar = h('div', { role: 'status', style: { position: 'fixed', insetInline: '12px', bottom: '12px', zIndex: 9999, display: 'flex', gap: '10px', alignItems: 'center', flexWrap: 'wrap',
    background: '#fff7ed', color: '#7c2d12', border: '1px solid #fdba74', borderRadius: '12px', padding: '10px 14px', boxShadow: '0 6px 20px rgba(0,0,0,.12)', fontSize: '13.5px', maxWidth: '760px', marginInline: 'auto' } },
    icon('lock_open_rounded', 20, '#c2410c'),
    h('span', { style: { flex: 1, minWidth: '200px' } }, isArabic() ? 'هذا الاتصال غير مشفّر (http). استخدم العنوان الآمن لحماية كلمات المرور وبيانات المرضى.' : 'This connection is not encrypted (http). Use the secure address to protect passwords and patient data.'),
    h('a', { href: '/secure.html', style: { fontWeight: 700, color: '#c2410c' } }, isArabic() ? 'كيف؟' : 'How?'),
    h('button.icon-btn', { type: 'button', title: isArabic() ? 'لاحقاً' : 'Later', onclick: close }, icon('close_rounded', 18)));
  document.body.append(bar);
}

async function boot() {
  startErrorReports();
  initLanguage();
  applyTheme();
  secureHint();
  setSignedOutHandler(() => {
    if (state.user) {
      state.user = null;
      toast(s.sessionExpired, 'warning');
      showLogin();
    }
  });
  // 1.30.0: the server asks for the password again before dangerous
  // actions, for the code at sign-in, and (Admin, when required) for
  // two-step sign-in to be set up.
  setSecurityHooks({
    stepUp: (params) => stepUpDialog(params),
    twoFactor: twoFactorDialog,
    twoFactorSetup: () => {
      if (securityPageOpen) return;
      securityPageOpen = true;
      openScreen('my-security', { onClose: () => { securityPageOpen = false; } });
    },
  });
  const [, reached] = await Promise.all([loadBranding(), probeHealth()]);
  // 1.37.0: a copy of the program that is not served by the hospital
  // server (Firebase Hosting) asks for the server's secure address once.
  if (!reached && api.base === location.origin && !['localhost', '127.0.0.1'].includes(location.hostname)) {
    await changeServer({ firstRun: true });
    await Promise.all([loadBranding(), probeHealth()]);
  }
  document.title = `${hospitalName()} · ${s.appName}`;
  if (api.token) {
    try {
      state.user = await api.get('/api/me');
      await loadAccess();
      return showShell();
    } catch { /* token no longer valid */ }
  }
  showLogin();
}

function toggleTheme(onDone) {
  const isDark = document.documentElement.dataset.theme === 'dark';
  setThemeMode(isDark ? 'light' : 'dark');
  if (onDone) onDone();
}

function toggleLanguage(onDone) {
  setLanguage(isArabic() ? 'en' : 'ar');
  if (onDone) onDone();
}

// ------------------------------------------------------------ sign-in
const DEMO_ROLES = [
  { u: 'admin', role: 'Admin', ic: 'admin_panel_settings_outlined' },
  { u: 'nurse', role: 'Nurse', ic: 'local_hospital_outlined' },
  { u: 'doctor', role: 'Doctor', ic: 'medical_services_outlined' },
  { u: 'lab', role: 'Lab', ic: 'biotech_outlined' },
  { u: 'pharmacy', role: 'Pharmacist', ic: 'local_pharmacy_outlined' },
  { u: 'billing', role: 'Billing', ic: 'point_of_sale_outlined' },
  { u: 'reception', role: 'Reception', ic: 'people_outline' },
  { u: 'theatre', role: 'Theatre', ic: 'masks_outlined' },
  { u: 'writer', role: 'Writer', ic: 'mail_outline_rounded' },
  { u: 'insurance', role: 'Insurance', ic: 'health_and_safety_outlined' },
  { u: 'radiology', role: 'Radiology', ic: 'medical_information_outlined' },
  { u: 'display', role: 'Display', ic: 'tv_outlined' },
];

function brandPanel() {
  const logo = logoUrl();
  const pillars = [
    [tr('Clinical Ward & Nursing', 'الأجنحة ومحطة التمريض'), tr('Real-time doses, vitals & allergy safety checks', 'الجرعات والعلامات الحيوية وفحص الحساسية')],
    [tr('Surgery & Diagnostics', 'العمليات والمختبر والأشعة'), tr('OR scheduling, panic lab values & radiology worklists', 'جدول العمليات والقيم الحرجة وقوائم الأشعة')],
    [tr('Pharmacy & Blood Bank', 'الصيدلية ومصرف الدم'), tr('Rx billing, stock matrices & crossmatch tracking', 'الوصفات والفواتير ومخزون الدم والمطابقة')],
    [tr('Billing & Administration', 'الحسابات والكتب الرسمية'), tr('Cash shifts, health insurance & official A4 letters', 'صناديق النقد والضمان الصحي والكتب الرسمية')],
  ];
  const heroImg = h('img', {
    src: 'assets/images/clinic_architecture_hero.jpg',
    alt: tr('Modern clinical atrium architecture', 'تصميم معماري حديث للمستشفى'),
    referrerPolicy: 'no-referrer',
    onerror: (e) => { e.currentTarget.style.display = 'none'; },
  });
  return h('div.auth-panel',
    h('div.auth-panel-bg', heroImg),
    h('div.auth-panel-scrim'),
    h('div.auth-panel-inner',
      h('div.auth-brand',
        h('div.auth-logo', logo ? h('img', { src: logo, alt: '' }) : icon('local_hospital_rounded', 30, 'var(--brand)')),
        h('h1.auth-name', hospitalName()),
        h('div.auth-app', s.appName),
        h('div.auth-rule'),
        h('div.auth-tag', s.authTagline),
        h('div.auth-pillars', pillars.map(([title, sub]) => h('div',
          h('div.auth-pillar-title', title),
          h('div.auth-pillar-sub', sub))))),
      h('div.auth-foot',
        h('span.auth-version', s.versionLabel(APP_VERSION)),
        h('span', tr('Unified Hospital Operations', 'نظام إدارة تدفق المرضى الموحد')))));
}

function showLogin(message) {
  document.title = `${hospitalName()} · ${s.appName}`;
  clear(root);
  let busy = false;
  const user = field(s.username, { prefix: 'person_outline_rounded', autocomplete: 'username' });
  let obscure = true;
  const eye = h('button.icon-btn.field-suffix', { type: 'button', title: s.showPassword }, icon('visibility_outlined', 20));
  const pass = field(s.password, { type: 'password', prefix: 'lock_outline_rounded', suffix: eye, autocomplete: 'current-password' });
  eye.onclick = () => {
    obscure = !obscure;
    pass.input.type = obscure ? 'password' : 'text';
    clear(eye).append(icon(obscure ? 'visibility_outlined' : 'visibility_off_outlined', 20));
    eye.title = obscure ? s.showPassword : s.hidePassword;
  };
  const err = h('div.auth-error', { hidden: !message }, icon('error_outline_rounded', 20), h('span', message || ''));
  const submit = button(s.signIn, { type: 'submit' });

  async function doLogin(u, p) {
    if (busy) return;
    if (!u || !p) return;
    busy = true;
    submit.disabled = true;
    err.hidden = true;
    try {
      state.user = await api.login(u, p);
      await loadAccess();
      showShell();
    } catch (ex) {
      // 1.38.1: a 404 (or no JSON answer) means this address is not the
      // hospital server, e.g. the copy on Firebase with no server address
      // set: say so and ask for the address instead of "HTTP 404".
      const notServer = ex.status === 404 || (ex.status && !ex.code);
      err.lastChild.textContent = notServer ? s.notTheServer(api.base) : ex.message;
      err.hidden = false;
      if (notServer) changeServer({ firstRun: api.base === location.origin, again: true });
    } finally {
      busy = false;
      submit.disabled = false;
    }
  }

  const demoSection = demoInfo ? h('div.auth-demo',
    h('div.auth-demo-head',
      h('span', tr('Quick workspace preview by role', 'دخول سريع لتجربة الواجهة حسب القسم')),
      h('span.muted', { style: { fontWeight: 500, fontSize: '11.5px' } }, tr('One-click sign in', 'نقرة واحدة'))),
    h('div.auth-demo-grid', DEMO_ROLES.map((r) => h('button.demo-role-btn', {
      type: 'button',
      onclick: () => {
        user.input.value = r.u;
        pass.input.value = 'demo1234';
        doLogin(r.u, 'demo1234');
      },
    }, icon(r.ic, 16), h('span', s.roleLabel(r.role)))))) : null;

  const form = h('form.card.auth-card', {
    onsubmit: (e) => {
      e.preventDefault();
      doLogin(user.input.value.trim(), pass.input.value);
    },
  },
  h('div.auth-card-head',
    h('h1', s.signInToContinue),
    h('div.auth-card-sub', tr('Enter your hospital workstation credentials', 'أدخل بيانات الدخول الخاصة بمحطة عملك'))),
  user, pass, err, submit,
  h('button.btn.btn-text', { type: 'button', onclick: changeServer }, icon('dns_outlined', 18), h('span', s.changeServerAddress)),
  demoSection);

  const isDark = document.documentElement.dataset.theme === 'dark';
  const topControls = h('div.auth-top-controls',
    h('button.auth-lang-btn', {
      type: 'button',
      title: isDark ? tr('Light mode', 'الوضع الفاتح') : tr('Dark mode', 'الوضع الداكن'),
      onclick: () => toggleTheme(() => showLogin()),
    }, icon(isDark ? 'light_mode_rounded' : 'dark_mode_rounded', 18)),
    h('button.auth-lang-btn', {
      type: 'button',
      onclick: () => toggleLanguage(() => showLogin()),
    }, icon('translate_rounded', 17), isArabic() ? 'English' : 'العربية'));

  root.append(
    h('div.auth',
      brandPanel(),
      h('div.auth-main', topControls, form)));
  user.input.focus();
}

async function changeServer({ firstRun = false, again = false } = {}) {
  const f = field(s.serverAddress || 'Server address', { value: firstRun ? '' : api.base, placeholder: 'https://192.168.1.10:8443' });
  const ok = await dialog({
    title: s.changeServerAddress,
    content: () => h('div', firstRun ? h('p.muted', { style: { marginTop: 0 } }, s.hostedServerHint) : null, f),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
  });
  if (!ok) return;
  api.setServer(f.input.value);
  if (firstRun && !again) return;
  await Promise.all([loadBranding(), probeHealth()]);
  showLogin();
}

// ------------------------------------------------------------ the main screen
const ui = { groups: [], tabs: [], current: 0, lastPage: {}, small: false, mobileOpen: false, cleanup: null, timer: null };

export function showShell() {
  const user = state.user;
  if (user.mustChangePassword) return openScreen('change-password', { forced: true });
  document.title = `${hospitalName()} · ${s.appName}`;
  if (user.role === 'Display') return renderStandalone('display');
  ui.groups = groupsFor(user)
    .map((g) => ({ ...g, tabs: g.tabs.filter((t) => !t.feature || can(t.feature)) }))
    .filter((g) => g.tabs.length);
  ui.tabs = ui.groups.flatMap((g) => g.tabs);
  ui.small = store.get(`rail.${user.username}`) === '1' || window.innerWidth < 1200;
  ui.mobileOpen = false;
  startNotifications();
  const landing = ui.tabs.findIndex((t) => !t.homeOf && !t.push);
  ui.current = landing < 0 ? 0 : landing;
  renderShell();
}

const groupOf = (t) => ui.groups.find((g) => g.tabs.includes(t));

export function selectTab(i) {
  const t = ui.tabs[i];
  if (!t) return;
  ui.mobileOpen = false;
  if (t.push) return openScreen(t.screen, t.params);
  ui.current = i;
  ui.lastPage[groupOf(t).id] = i;
  renderShell();
}

export function selectGroup(id) {
  const g = ui.groups.find((x) => x.id === id);
  if (!g) return;
  ui.mobileOpen = false;
  const last = ui.lastPage[g.id];
  if (last != null && g.tabs.includes(ui.tabs[last])) return selectTab(last);
  const first = g.tabs.find((t) => !t.push && !t.homeOf) || g.tabs.find((t) => !t.push) || g.tabs[0];
  selectTab(ui.tabs.indexOf(first));
}

function sideCategoryOf(groupId) {
  if (groupId === 'admin') return 'command';
  if (['patients', 'floor', 'clinic', 'theatre'].includes(groupId)) return 'clinical';
  if (['lab', 'imaging', 'blood', 'pharmacy'].includes(groupId)) return 'diagnostics';
  return 'operations';
}

function sideCategoryLabel(cat) {
  return {
    command: tr('Command', 'الإدارة'),
    clinical: tr('Clinical & Wards', 'السريري والأجنحة'),
    diagnostics: tr('Diagnostics & Rx', 'التشخيص والصيدلية'),
    operations: tr('Finance & Records', 'المالية والوثائق'),
  }[cat];
}

function sideItems() {
  const single = ui.groups.length === 1;
  if (single) {
    return ui.groups[0].tabs.map((t) => ({
      id: 'page-' + ui.tabs.indexOf(t),
      label: t.title,
      icon: ui.tabs.indexOf(t) === ui.current ? t.selectedIcon : t.icon,
      on: ui.tabs.indexOf(t) === ui.current,
      badge: t.badge || 0,
      go: () => selectTab(ui.tabs.indexOf(t)),
    }));
  }
  const cur = groupOf(ui.tabs[ui.current]);
  return ui.groups.map((g) => ({
    id: g.id,
    cat: sideCategoryOf(g.id),
    label: g.title,
    icon: g.icon,
    on: g === cur,
    badge: g.tabs.reduce((n, t) => n + (t.badge || 0), 0),
    go: () => selectGroup(g.id),
  }));
}

function launchPalette() {
  openCommandPalette({
    groups: ui.groups,
    tabs: ui.tabs,
    selectTab,
    selectGroup,
    openScreen,
    onToggleTheme: () => toggleTheme(() => renderShell()),
    onToggleLang: () => toggleLanguage(() => renderShell()),
    onSignOut: signOut,
  });
}

function renderShell() {
  if (ui.cleanup) { try { ui.cleanup(); } catch { /* ignore */ } ui.cleanup = null; }
  clearInterval(ui.timer);
  clear(root);
  const user = state.user;
  const page = ui.tabs[ui.current];
  const current = page && groupOf(page);
  const single = ui.groups.length === 1;
  const logo = logoUrl();
  const isDark = document.documentElement.dataset.theme === 'dark';

  // Sidebar items (categorized when Admin/multi-department for effortless scan)
  const items = sideItems();
  const useGroups = !single && items.length >= 6;
  const navNodes = [];
  let lastCat = null;

  const renderNavBtn = (it) => h(`button.side-item${it.on ? '.on' : ''}`, {
    type: 'button',
    onclick: it.go,
    title: ui.small ? it.label : null,
  },
  icon(it.icon, 20),
  h('span.label', it.label),
  it.badge > 0 ? h('span.side-chip', it.badge > 99 ? '99+' : it.badge) : null);

  for (const it of items) {
    if (useGroups && it.cat !== lastCat) {
      lastCat = it.cat;
      navNodes.push(h('div.side-group-label', sideCategoryLabel(it.cat)));
    }
    navNodes.push(renderNavBtn(it));
  }

  const backdrop = h(`div.side-backdrop${ui.mobileOpen ? '.open' : ''}`, {
    onclick: () => { ui.mobileOpen = false; side.classList.remove('mobile-open'); backdrop.classList.remove('open'); },
  });

  const side = h(`aside.side${ui.small ? '.small' : ''}${ui.mobileOpen ? '.mobile-open' : ''}`,
    h('div.side-head',
      h('div.side-logo', logo ? h('img', { src: logo, alt: '' }) : icon('local_hospital_rounded', 20)),
      ui.small ? null : h('div', { style: { flex: 1, minWidth: 0 } },
        h('div.side-name', hospitalName()),
        h('div.side-sub', s.appName)),
      h('button.side-fold', {
        type: 'button',
        title: ui.small ? s.shellUnfold : s.shellFold,
        onclick: () => { ui.small = !ui.small; store.set(`rail.${user.username}`, ui.small ? '1' : '0'); renderShell(); },
      }, icon(ui.small ? 'menu_rounded' : 'menu_open_rounded', 19))),
    h('nav.side-list', { 'aria-label': tr('Hospital departments', 'أقسام المستشفى') }, navNodes),
    h('div.side-foot',
      h('button.side-account', { type: 'button', title: s.account, onclick: (e) => accountMenu(e.currentTarget) },
        h('span.avatar', (user.username[0] || '?').toUpperCase()),
        h('div', { style: { minWidth: 0, flex: 1 } },
          h('div.who.ellipsis', user.username),
          h('div.role.ellipsis', s.roleLabel(user.role)))),
      h('div.side-foot-actions',
        h('button.side-foot-btn', { type: 'button', title: s.settings, onclick: () => openScreen('settings') },
          icon('tune_rounded', 17), h('span', s.settings)),
        h('button.side-foot-btn', { type: 'button', title: s.signOut, onclick: signOut },
          icon('logout_rounded', 17), h('span', s.signOut)))));

  // Clean 3-zone contextual top bar + integrated underline sub-tabs
  const bandTabs = current && current.tabs.length > 1 && !single ? current.tabs : [];
  const clock = h('span.band-clock');
  const tick = () => {
    const d = new Date();
    clock.textContent = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  };
  tick();
  ui.timer = setInterval(tick, 15000);

  const addPatient = (user.role === 'Reception' || user.role === 'Admin') && !user.preview && current?.id === 'patients' && !page?.ownFab;
  const showDeptCrumb = current && current.title && page && current.title !== page.title;

  const band = h(`header.band${bandTabs.length ? '.with-tabs' : ''}`,
    h('div.band-head',
      h('div.band-crumb',
        h('button.band-icon.mobile-menu-btn', {
          type: 'button',
          title: tr('Open menu', 'فتح القائمة'),
          onclick: () => { ui.mobileOpen = true; side.classList.add('mobile-open'); backdrop.classList.add('open'); },
        }, icon('menu_rounded', 20)),
        current?.icon ? h('span.band-dept-ic', { 'aria-hidden': 'true' }, icon(current.icon, 17)) : null,
        showDeptCrumb ? [
          h('span.band-crumb-dept', current.title),
          h('span.band-crumb-sep', '/'),
        ] : null,
        h('span.band-crumb-page', page ? page.title : hospitalName())),
      h('div.band-trail',
        state.online ? null : h('span', { title: s.offlineTooltip, style: { color: 'var(--warning)', display: 'inline-flex' } }, icon('cloud_off_rounded', 19)),
        h('button.search-pill', {
          type: 'button',
          title: `${s.search} (Ctrl+K)`,
          onclick: launchPalette,
        }, icon('search_rounded', 17), h('span', tr('Search patients, screens…', 'ابحث عن مريض أو شاشة...')), h('span.kbd', 'Ctrl K')),
        addPatient ? button(s.newPatient, { kind: 'primary', small: true, icon: 'person_add_alt_1_rounded', onClick: () => openScreen('patient-form') }) : null,
        h('button.band-icon', {
          type: 'button',
          title: isDark ? tr('Switch to Light Mode', 'التبديل للوضع الفاتح') : tr('Switch to Dark Mode', 'التبديل للوضع الداكن'),
          onclick: () => toggleTheme(() => renderShell()),
        }, icon(isDark ? 'light_mode_rounded' : 'dark_mode_rounded', 19)),
        h('button.band-lang-btn', {
          type: 'button',
          title: isArabic() ? 'English' : 'العربية',
          onclick: () => toggleLanguage(() => renderShell()),
        }, isArabic() ? 'EN' : 'ع'),
        bell(),
        clock)),
    bandTabs.length ? h('div.band-tabs-row',
      h('div.band-tabs', bandTabs.map((t) => h(`button.band-tab${ui.tabs.indexOf(t) === ui.current ? '.on' : ''}`, {
        type: 'button',
        dataset: { screen: t.screen },
        onclick: () => selectTab(ui.tabs.indexOf(t)),
      }, icon(t.icon, 17), h('span', t.label), t.badge > 0 ? h('span.count', t.badge > 99 ? '99+' : t.badge) : null)))) : null);

  const pageEl = h('main.page');
  // Counts a screen puts on its department's tabs (setTabCount).
  for (const [screen, n] of tabCounts) setTabCount(screen, n);
  const main = h('div.main',
    user.preview ? h('div.preview-banner', icon('visibility_outlined', 18), h('span', { style: { flex: 1 } }, s.previewBanner(s.roleLabel(user.role))), button(s.exitPreview, { kind: 'text', onClick: async () => { await api.logout(); window.close(); } })) : null,
    band, pageEl);
  root.append(h('div.shell', { dataset: { dept: current?.id || 'admin' } }, backdrop, side, main));

  if (!page) { pageEl.append(h('div.empty', s.noScreensForAccount)); return; }
  mountScreen(page.screen, pageEl, { ...page.params, tab: page, group: current });
}

async function mountScreen(name, el, params) {
  const loader = SCREENS[name] || SCREENS.todo;
  try {
    const mod = await loader();
    ui.cleanup = await mod.render(el, { params: params || {}, name, selectTab, selectGroup, openScreen, groups: ui.groups, tabs: ui.tabs }) || null;
  } catch (e) {
    console.error(e);
    el.append(h('div.empty', icon('error_outline_rounded', 32), String(e.message || e)));
  }
}

// ---- Pages opened on top (patient record, forms, settings, admin tools) ----
const stack = [];
export function openScreen(name, params = {}) {
  const layer = h('div.layer');
  Object.assign(layer.style, { position: 'fixed', inset: 0, background: 'var(--adv-canvas, var(--background))', zIndex: 50 + stack.length, display: 'flex', flexDirection: 'column', overflow: 'auto' });
  const entry = { layer, cleanup: null };
  stack.push(entry);
  document.body.append(layer);
  const close = (result) => {
    if (entry.cleanup) try { entry.cleanup(); } catch { /* ignore */ }
    layer.remove();
    stack.splice(stack.indexOf(entry), 1);
    if (params.onClose) params.onClose(result);
  };
  const loader = SCREENS[name] || SCREENS.todo;
  loader().then(async (mod) => {
    entry.cleanup = await mod.render(layer, { params, name, close, openScreen, selectTab, selectGroup, layer: true }) || null;
  }).catch((e) => { console.error(e); layer.append(h('div.empty', String(e.message || e))); });
  return close;
}

function renderStandalone(name) {
  clear(root);
  const el = h('div', { style: { height: '100vh' } });
  root.append(el);
  mountScreen(name, el, { onSignOut: signOut });
}

function accountMenu(anchor) {
  document.querySelectorAll('.menu.account-menu').forEach((m) => m.remove());
  const user = state.user;
  const item = (ic, label, fn) => h('button.menu-item', { type: 'button', onclick: () => { menu.remove(); fn(); } }, icon(ic, 19), h('span', label));
  const menu = h('div.menu.account-menu',
    h('div.menu-head', h('b', user.username), h('div.muted', s.roleLabel(user.role))),
    item('tune_rounded', s.settings, () => openScreen('settings')),
    item('lock_reset_rounded', s.changePassword, () => openScreen('change-password')),
    item('shield_outlined', isArabic() ? 'أمان حسابي (التحقق بخطوتين والأجهزة)' : 'My security (2-step sign-in, devices)', () => openScreen('my-security')),
    item('menu_book_outlined', isArabic() ? 'دليل الموظف (الأمان)' : 'Staff guide (security)', () => window.open('/guide.html', '_blank', 'noopener')),
    ['Admin', 'Billing'].includes(user.role) ? item('point_of_sale_outlined', s.myShift, () => openScreen('my-shift')) : null,
    user.role === 'Admin' ? item('admin_panel_settings_outlined', s.adminTools, () => openScreen('admin-tools')) : null,
    item('logout_rounded', s.signOut, signOut));
  const r = anchor.getBoundingClientRect();
  Object.assign(menu.style, {
    bottom: Math.max(12, window.innerHeight - r.top + 8) + 'px',
    [document.dir === 'rtl' ? 'right' : 'left']: (document.dir === 'rtl' ? Math.max(12, window.innerWidth - r.right) : Math.max(12, r.left)) + 'px',
  });
  document.body.append(menu);
  setTimeout(() => document.addEventListener('click', function off(e) { if (!menu.contains(e.target)) { menu.remove(); document.removeEventListener('click', off); } }), 0);
}

let bellStop = null;
function bell() {
  const b = h('button.band-icon', { type: 'button', title: s.notifications, onclick: () => showPanel(b, openScreen) });
  const draw = () => {
    const n = unreadCount();
    b.replaceChildren(icon(n > 0 ? 'notifications_active_outlined' : 'notifications_outlined', 19), n > 0 ? h('span.count', n > 99 ? '99+' : n) : '');
  };
  if (bellStop) bellStop();
  bellStop = onNotifications(draw);
  draw();
  return b;
}

export async function signOut() {
  stopNotifications();
  // 1.31.0: this device's alerts belong to the person signing out.
  try { const { disablePush } = await import('./push.js'); await disablePush(); } catch { /* ignore */ }
  resetPatients();
  await api.logout();
  state.user = null;
  while (stack.length) { const e = stack.pop(); e.layer.remove(); }
  showLogin();
}

export function rerender() {
  if (state.user) renderShell(); else showLogin();
}

document.addEventListener('keydown', (e) => {
  if (!state.user || stack.length) return;
  if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
    e.preventDefault();
    launchPalette();
  }
  if (e.key === 'F2' && !state.user.preview) {
    if (['Reception', 'Admin'].includes(state.user.role)) { e.preventDefault(); openScreen('patient-form'); }
    if (state.user.role === 'Insurance') { e.preventDefault(); openScreen('ins-case-form'); }
  }
});

let resizeTimer;
window.addEventListener('resize', () => {
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => { if (state.user && !stack.length) renderShell(); }, 250);
});

boot();

// A count on a band tab, set by the screen that knows it (the pharmacy's
// prescriptions, drugs and patients). Kept so a redrawn shell shows it too.
const tabCounts = new Map();
export function setTabCount(screen, n) {
  tabCounts.set(screen, n);
  for (const b of document.querySelectorAll(`.band-tab[data-screen="${CSS.escape(screen)}"]`)) {
    let c = b.querySelector('.count');
    if (!(n > 0)) { c?.remove(); continue; }
    if (!c) { c = document.createElement('span'); c.className = 'count'; b.append(c); }
    c.textContent = n > 999 ? '999+' : String(n);
  }
}
