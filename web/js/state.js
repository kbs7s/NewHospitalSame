// What the whole program shares: the signed-in user, the hospital's
// branding, this role's access switches, the theme.
import { api } from './api.js';
import { store } from './store.js';
import { buildPalette, applyPalette } from './palette.js';
import { isArabic } from './i18n.js';
import { footer } from './print/house.js';

export const state = {
  user: null,
  access: {},
  branding: {
    nameEn: 'Hospital', nameAr: 'المستشفى', brandColor: 'clinic', headerGradient: 'default',
    logoMime: null, logoBase64: null, currency: 'IQD', currencyDecimals: 0, footerText: '',
  },
  online: true,
  palette: null,
};

/** Admin may do everything; others what Admin's switches leave on. */
export const can = (feature) => state.user?.role === 'Admin' || state.access[feature] !== false;

export const hospitalName = () => (isArabic() ? state.branding.nameAr : state.branding.nameEn);

export function logoUrl() {
  const b = state.branding;
  return b.logoBase64 ? `data:${b.logoMime || 'image/png'};base64,${b.logoBase64}` : null;
}

export async function loadBranding() {
  try {
    const d = await api.get('/api/settings/branding');
    Object.assign(state.branding, d);
    store.set('branding', JSON.stringify(d));
  } catch {
    const cached = store.get('branding');
    if (cached) try { Object.assign(state.branding, JSON.parse(cached)); } catch { /* ignore */ }
  }
  // The hospital's address line at the foot of every print.
  footer.line = (state.branding.footerText || '').trim();
  applyTheme();
}

export async function loadAccess() {
  try {
    const r = await api.get('/api/access');
    state.access = Object.fromEntries(Object.entries(r.features || {}).map(([k, v]) => [k, v === true]));
  } catch (e) {
    if (e.status === 404) state.access = {};
  }
}

// ---- Light / dark: the saved choice, else the computer's ----
export const themeMode = () => store.get('theme') || 'system';
export function setThemeMode(m) { store.set('theme', m === 'system' ? null : m); applyTheme(); }
const media = window.matchMedia('(prefers-color-scheme: dark)');
media.addEventListener('change', () => applyTheme());

export function applyTheme() {
  const mode = themeMode();
  const dark = mode === 'dark' || (mode === 'system' && media.matches);
  state.palette = buildPalette(dark, state.branding.brandColor, state.branding.headerGradient);
  applyPalette(state.palette);
  const meta = document.querySelector('meta[name="theme-color"]');
  if (meta) meta.content = dark ? '#0F172A' : '#F1F5F9';
}

/** formatMoney (app/lib/utils/money.dart) */
export function money(amount, arabic = isArabic()) {
  const decimals = state.branding.currencyDecimals || 0;
  const currency = state.branding.currency || 'IQD';
  const negative = amount < 0;
  const v = Math.abs(Math.round(amount));
  const unit = 10 ** decimals;
  const whole = Math.floor(v / unit);
  const frac = v % unit;
  const grouped = String(whole).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const number = decimals === 0 ? grouped : `${grouped}.${String(frac).padStart(decimals, '0')}`;
  const symbol = arabic && currency === 'IQD' ? 'د.ع' : currency;
  return `${negative ? '-' : ''}${number} ${symbol}`;
}
