// Settings (app/lib/screens/settings_screen.dart): language, light/dark,
// the server, about. The Windows-only parts (own windows, the print
// station) are not in the browser.
import { s, setLanguage } from '../i18n.js';
import { h, icon, iconButton } from '../ui.js';
import { themeMode, setThemeMode } from '../state.js';
import { api, APP_VERSION } from '../api.js';
import { store } from '../store.js';
import { rerender } from '../app.js';
import { sectionCard, infoRow } from './patient_detail.js';

export function render(el, ctx) {
  let health = null;
  let failed = false;
  const body = h('div.settings-page');
  el.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.settings)), body);

  const choice = (label, sub, selected, onClick) => h(`button.choice-tile${selected ? '.on' : ''}`, { type: 'button', onclick: onClick },
    h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', label), sub ? h('div.muted', { style: { fontSize: '12.5px' } }, sub) : null),
    icon(selected ? 'radio_button_checked_rounded' : 'radio_button_off_rounded', 24));
  const themeOpt = (ic, label, mode) => h(`button.theme-opt${themeMode() === mode ? '.on' : ''}`, { type: 'button', onclick: () => { setThemeMode(mode); draw(); } }, icon(ic, 26), h('b', label));

  const setLocale = (code) => {
    if (code == null) {
      store.set('locale', null);
      setLanguage((navigator.language || '').toLowerCase().startsWith('ar') ? 'ar' : 'en');
      store.set('locale', null);
    } else {
      setLanguage(code);
    }
    rerender();
    el.querySelector('.sheet-head h1').textContent = s.settings;
    draw();
  };

  function draw() {
    const saved = store.get('locale');
    const uptime = (x) => s.uptimeText(Math.floor(x / 86400), Math.floor((x % 86400) / 3600), Math.floor((x % 3600) / 60));
    body.replaceChildren(
      sectionCard({
        title: s.language, icon: 'translate_rounded',
        children: [
          choice('العربية', 'Arabic', saved === 'ar', () => setLocale('ar')),
          choice('English', 'الإنجليزية', saved === 'en', () => setLocale('en')),
          choice(s.sameAsDevice, null, saved == null, () => setLocale(null)),
        ],
      }),
      sectionCard({
        title: s.appearance, icon: 'palette_outlined',
        children: [
          h('div.theme-row', themeOpt('light_mode_rounded', s.themeLight, 'light'), themeOpt('dark_mode_rounded', s.themeDark, 'dark'), themeOpt('brightness_auto_rounded', s.themeSystem, 'system')),
          h('div.faint', { style: { fontSize: '12.5px', marginTop: '8px' } }, s.appearanceHint),
        ],
      }),
      sectionCard({ title: s.connection, icon: 'dns_outlined', children: [infoRow(s.serverAddress, api.base)] }),
      sectionCard({
        title: s.aboutTitle, icon: 'info_outline_rounded',
        children: [
          infoRow(s.appVersionLabel, APP_VERSION),
          health ? [
            infoRow(s.serverVersionLabel, health.version ?? '-'),
            typeof health.uptimeSeconds === 'number' ? infoRow(s.serverUptimeLabel, uptime(health.uptimeSeconds)) : null,
            infoRow(s.databaseLabel, health.database === true ? s.databaseOk : s.databaseDown),
          ] : failed ? h('div', { style: { color: 'var(--surgery)', fontSize: '13px' } }, s.offlineTooltip) : null,
        ],
      }));
  }

  draw();
  api.get('/api/health').then((r) => { health = r; draw(); }).catch(() => { failed = true; draw(); });
}
