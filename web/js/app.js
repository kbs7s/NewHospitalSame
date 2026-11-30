// Starts the program: language, colours, the hospital's branding, then
// the sign-in page or the main screen for the signed-in role.
import { api, setSignedOutHandler, APP_VERSION } from './api.js';
import { initLanguage, setLanguage, s, isArabic } from './i18n.js';
import { state, loadBranding, loadAccess, hospitalName, logoUrl, applyTheme, can } from './state.js';
import { h, icon, clear, button, field, toast, dialog } from './ui.js';
import { groupsFor } from './nav.js';
import { SCREENS } from './screens/index.js';
import { store } from './store.js';
import { startNotifications, stopNotifications, unreadCount, onNotifications, showPanel } from './notifications.js';
import { resetPatients } from './patients_store.js';

const root = document.getElementById('app');

async function boot() {
  initLanguage();
  applyTheme();
  setSignedOutHandler(() => { if (state.user) { state.user = null; toast(s.sessionExpired, 'warning'); showLogin(); } });
  await loadBranding();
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

// ------------------------------------------------------------ sign-in
function langToggle(onChange) {
  return h('button.pill-btn', {
    type: 'button',
    onclick: () => { setLanguage(isArabic() ? 'en' : 'ar'); onChange(); },
  }, icon('translate_rounded', 18), isArabic() ? 'English' : 'العربية');
}

function brandHeader() {
  const logo = logoUrl();
  return h('div.auth-brand',
    h('div.auth-logo', logo ? h('img', { src: logo, alt: '' }) : icon('local_hospital_rounded', 34, 'var(--brand)')),
    h('h1.auth-name', hospitalName()),
    h('div.auth-app', s.appName),
    h('div.auth-rule'),
    h('div.auth-tag', s.authTagline));
}

function showLogin(message) {
  document.title = `${hospitalName()} · ${s.appName}`;
  clear(root);
  let busy = false;
  const user = field(s.username, { prefix: 'person_outline_rounded', autocomplete: 'username' });
  let obscure = true;
  const eye = h('button.icon-btn.field-suffix', { type: 'button', title: s.showPassword }, icon('visibility_outlined', 22));
  const pass = field(s.password, { type: 'password', prefix: 'lock_outline_rounded', suffix: eye, autocomplete: 'current-password' });
  eye.onclick = () => {
    obscure = !obscure;
    pass.input.type = obscure ? 'password' : 'text';
    clear(eye).append(icon(obscure ? 'visibility_outlined' : 'visibility_off_outlined', 22));
    eye.title = obscure ? s.showPassword : s.hidePassword;
  };
  const err = h('div.auth-error', { hidden: !message }, icon('error_outline_rounded', 20), h('span', message || ''));
  const submit = button(s.signIn, { type: 'submit' });
  const form = h('form.card.auth-card', {
    onsubmit: async (e) => {
      e.preventDefault();
      if (busy) return;
      const u = user.input.value.trim();
      const p = pass.input.value;
      if (!u || !p) return;
      busy = true;
      submit.disabled = true;
      err.hidden = true;
      try {
        state.user = await api.login(u, p);
        await loadAccess();
        showShell();
      } catch (ex) {
        err.lastChild.textContent = ex.message;
        err.hidden = false;
      } finally {
        busy = false;
        submit.disabled = false;
      }
    },
  },
  h('h1', s.signInToContinue), user, pass, err, submit,
  h('button.btn.btn-text', { type: 'button', onclick: changeServer }, icon('dns_outlined', 18), h('span', s.changeServerAddress)));
  root.append(
    h('div.auth',
      h('div.auth-panel', brandHeader(), h('div.auth-version', s.versionLabel(APP_VERSION))),
      h('div.auth-main', form)),
    h('div.auth-lang', langToggle(() => showLogin())));
  user.input.focus();
}

async function changeServer() {
  const f = field(s.serverAddress || 'Server address', { value: api.base });
  const ok = await dialog({
    title: s.changeServerAddress,
    content: () => f,
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
  });
  if (!ok) return;
  api.setServer(f.input.value);
  await loadBranding();
  showLogin();
}

// ------------------------------------------------------------ the main screen
const ui = { groups: [], tabs: [], current: 0, lastPage: {}, small: false, cleanup: null, timer: null };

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
  // Notifications for every role, on the same 10-second refresh.
  startNotifications();
  const landing = ui.tabs.findIndex((t) => !t.homeOf && !t.push);
  ui.current = landing < 0 ? 0 : landing;
  renderShell();
}

const groupOf = (t) => ui.groups.find((g) => g.tabs.includes(t));

export function selectTab(i) {
  const t = ui.tabs[i];
  if (!t) return;
  if (t.push) return openScreen(t.screen, t.params);
  ui.current = i;
  ui.lastPage[groupOf(t).id] = i;
  renderShell();
}

export function selectGroup(id) {
  const g = ui.groups.find((x) => x.id === id);
  if (!g) return;
  const last = ui.lastPage[g.id];
  if (last != null && g.tabs.includes(ui.tabs[last])) return selectTab(last);
  const first = g.tabs.find((t) => !t.push && !t.homeOf) || g.tabs.find((t) => !t.push) || g.tabs[0];
  selectTab(ui.tabs.indexOf(first));
}

function sideItems() {
  const single = ui.groups.length === 1;
  if (single) {
    return ui.groups[0].tabs.map((t) => ({ id: 'page-' + ui.tabs.indexOf(t), label: t.title, icon: ui.tabs.indexOf(t) === ui.current ? t.selectedIcon : t.icon, on: ui.tabs.indexOf(t) === ui.current, badge: t.badge || 0, go: () => selectTab(ui.tabs.indexOf(t)) }));
  }
  const cur = groupOf(ui.tabs[ui.current]);
  return ui.groups.map((g) => ({ id: g.id, label: g.title, icon: g.icon, on: g === cur, badge: g.tabs.reduce((n, t) => n + (t.badge || 0), 0), go: () => selectGroup(g.id) }));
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

  // The side panel.
  const item = (it) => h(`button.side-item${it.on ? '.on' : ''}`, { type: 'button', onclick: it.go, title: ui.small ? it.label : null },
    icon(it.icon), h('span.label', it.label), it.badge > 0 ? h('span.side-chip', it.badge > 99 ? '99+' : it.badge) : null);
  const side = h(`aside.side${ui.small ? '.small' : ''}`,
    h('div.side-head',
      h('div.side-logo', logo ? h('img', { src: logo, alt: '' }) : icon('local_hospital_rounded', 24)),
      ui.small ? null : h('div', { style: { flex: 1, minWidth: 0 } }, h('div.side-name', hospitalName()), h('div.side-sub', s.shellSystem)),
      h('button.side-fold', {
        type: 'button', title: ui.small ? s.shellUnfold : s.shellFold,
        onclick: () => { ui.small = !ui.small; store.set(`rail.${user.username}`, ui.small ? '1' : '0'); renderShell(); },
      }, icon(ui.small ? 'menu_rounded' : 'menu_open_rounded', 20))),
    h('div.side-line'),
    h('nav.side-list', sideItems().map(item)),
    h('div.side-line'),
    h('div', { style: { height: '6px' } }),
    h('button.side-account', { type: 'button', title: s.account, onclick: (e) => accountMenu(e.currentTarget) },
      h('span.avatar', (user.username[0] || '?').toUpperCase()),
      h('div', h('div.who', user.username), h('div.role', s.roleLabel(user.role)))),
    item({ label: s.settings, icon: 'tune_rounded', go: () => openScreen('settings') }),
    item({ label: s.signOut, icon: 'logout_rounded', go: signOut }),
    h('div', { style: { height: '6px' } }),
    h('div.side-line'),
    h('div.side-status', { title: `${state.online ? s.shellConnected : s.shellOffline} · ${s.shellVersion(APP_VERSION)}` },
      h('div.side-status-row', h(`span.side-dot${state.online ? '' : '.off'}`), h('span', state.online ? s.shellConnected : s.shellOffline)),
      h('div.side-version', s.shellVersion(APP_VERSION))));

  // The department's band: hospital, department, page, its tabs.
  const bandTabs = current && current.tabs.length > 1 && !single ? current.tabs : [];
  const canSearch = !['Writer', 'Theatre', 'Pharmacist'].includes(user.role);
  const clock = h('span');
  const tick = () => { const d = new Date(); clock.textContent = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`; };
  tick();
  ui.timer = setInterval(tick, 15000);
  const trailing = [
    state.online ? null : h('span', { title: s.offlineTooltip, style: { color: 'var(--warning)' } }, icon('cloud_off_rounded', 20)),
    canSearch ? (window.innerWidth < 1600
      ? h('button.band-icon', { type: 'button', title: `${s.search} (Ctrl+K)`, onclick: () => openScreen('search') }, icon('search_rounded', 20))
      : h('button.search-pill', { type: 'button', onclick: () => openScreen('search') }, icon('search_rounded', 18), h('span', s.shellSearchHint), h('span.kbd', 'Ctrl K'))) : null,
    window.innerWidth >= 1200 ? h('span.band-info', icon('calendar_today_outlined'), s.longDate(new Date())) : null,
    h('span.band-info', icon('schedule_rounded'), clock),
    bell(),
  ];
  const addPatient = (user.role === 'Reception' || user.role === 'Admin') && !user.preview && current?.id === 'patients' && !page?.ownFab;
  const band = h(`header.band${bandTabs.length ? '.with-tabs' : ''}`,
    h('div.band-head',
      h('div.side-logo.band-logo', logo ? h('img', { src: logo, alt: '' }) : icon('local_hospital_rounded', 26)),
      h('div.band-titles',
        h('div.band-hospital', h('b', hospitalName()), current && current.title && current.title !== page.title ? h('span.band-dept', current.title) : null),
        h('div.band-page', icon(page ? page.icon : 'circle', 14), h('span', page ? page.title : ''))),
      addPatient ? button(s.newPatient, { kind: 'white', icon: 'person_add_alt_1_rounded', onClick: () => openScreen('patient-form') }) : null,
      bandTabs.length ? null : h('div.band-trail', trailing)),
    bandTabs.length ? [
      h('div.band-rule'),
      h('div.band-tabs-row',
        h('div.band-tabs', bandTabs.map((t) => h(`button.band-tab${ui.tabs.indexOf(t) === ui.current ? '.on' : ''}`, { type: 'button', onclick: () => selectTab(ui.tabs.indexOf(t)) },
          icon(t.icon), h('span', t.label), t.badge > 0 ? h('span.count', t.badge > 99 ? '99+' : t.badge) : null))),
        h('div.band-trail', trailing)),
    ] : null);

  const pageEl = h('main.page');
  const main = h('div.main',
    user.preview ? h('div.preview-banner', icon('visibility_outlined', 18), h('span', { style: { flex: 1 } }, s.previewBanner(s.roleLabel(user.role))), button(s.exitPreview, { kind: 'text', onClick: async () => { await api.logout(); window.close(); } })) : null,
    band, pageEl);
  root.append(h('div.shell', side, main));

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
  Object.assign(layer.style, { position: 'fixed', inset: 0, background: 'var(--background)', zIndex: 50 + stack.length, display: 'flex', flexDirection: 'column', overflow: 'auto' });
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

// The account menu (_AccountMenu): settings, password, shift, admin tools, sign out.
function accountMenu(anchor) {
  const user = state.user;
  const item = (ic, label, fn) => h('button.menu-item', { type: 'button', onclick: () => { menu.remove(); fn(); } }, icon(ic, 20), h('span', label));
  const menu = h('div.menu.account-menu',
    h('div.menu-head', h('b', user.username), h('div.muted', s.roleLabel(user.role))),
    item('tune_rounded', s.settings, () => openScreen('settings')),
    item('lock_reset_rounded', s.changePassword, () => openScreen('change-password')),
    ['Admin', 'Billing'].includes(user.role) ? item('point_of_sale_outlined', s.myShift, () => openScreen('my-shift')) : null,
    user.role === 'Admin' ? item('admin_panel_settings_outlined', s.adminTools, () => openScreen('admin-tools')) : null,
    item('logout_rounded', s.signOut, signOut));
  const r = anchor.getBoundingClientRect();
  Object.assign(menu.style, { bottom: window.innerHeight - r.top + 6 + 'px', [document.dir === 'rtl' ? 'right' : 'left']: (document.dir === 'rtl' ? window.innerWidth - r.right : r.left) + 'px' });
  document.body.append(menu);
  setTimeout(() => document.addEventListener('click', function off(e) { if (!menu.contains(e.target)) { menu.remove(); document.removeEventListener('click', off); } }), 0);
}

// The bell with the unread count (NotificationBell, tinted on the band).
let bellStop = null;
function bell() {
  const b = h('button.band-icon', { type: 'button', title: s.notifications, onclick: () => showPanel(b, openScreen) });
  const draw = () => {
    const n = unreadCount();
    b.replaceChildren(icon(n > 0 ? 'notifications_active_outlined' : 'notifications_outlined', 20), n > 0 ? h('span.count', n > 99 ? '99+' : n) : '');
  };
  if (bellStop) bellStop();
  bellStop = onNotifications(draw);
  draw();
  return b;
}

export async function signOut() {
  stopNotifications();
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
  if (e.ctrlKey && e.key.toLowerCase() === 'k' && !['Theatre', 'Pharmacist'].includes(state.user.role)) {
    e.preventDefault();
    openScreen(state.user.role === 'Insurance' ? 'ins-search' : 'search');
  }
  if (e.key === 'F2' && !state.user.preview) {
    if (['Reception', 'Admin'].includes(state.user.role) && groupOf(ui.tabs[ui.current])?.id === 'patients') { e.preventDefault(); openScreen('patient-form'); }
    if (state.user.role === 'Insurance') { e.preventDefault(); openScreen('ins-case-form'); }
  }
});

let resizeTimer;
window.addEventListener('resize', () => { clearTimeout(resizeTimer); resizeTimer = setTimeout(() => { if (state.user && !stack.length) renderShell(); }, 250); });

boot();
