// The app's colours, worked out exactly as app/lib/theme/app_theme.dart
// does (Look, BrandPreset, AppPalette.build), and set as CSS variables.

const C = (hex) => {
  const v = parseInt(hex.replace('#', '').replace(/^0x/i, ''), 16);
  const s = hex.replace('#', '').replace(/^0x/i, '');
  return s.length === 8
    ? { a: ((v >>> 24) & 255) / 255, r: (v >>> 16) & 255, g: (v >>> 8) & 255, b: v & 255 }
    : { a: 1, r: (v >>> 16) & 255, g: (v >>> 8) & 255, b: v & 255 };
};
const WHITE = C('FFFFFF');
const BLACK = C('000000');

const lerp = (a, b, t) => ({
  a: a.a + (b.a - a.a) * t,
  r: Math.round(a.r + (b.r - a.r) * t),
  g: Math.round(a.g + (b.g - a.g) * t),
  b: Math.round(a.b + (b.b - a.b) * t),
});
const withAlpha = (c, a) => ({ ...c, a });
const alphaBlend = (fg, bg) => {
  const a = fg.a;
  if (a === 0) return bg;
  const inv = 1 - a;
  const outA = a + bg.a * inv;
  return {
    a: outA,
    r: Math.round((fg.r * a + bg.r * bg.a * inv) / outA),
    g: Math.round((fg.g * a + bg.g * bg.a * inv) / outA),
    b: Math.round((fg.b * a + bg.b * bg.a * inv) / outA),
  };
};
const lum = (c) => {
  const f = (v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); };
  return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
};
export const css = (c) => c.a >= 1 ? `rgb(${c.r},${c.g},${c.b})` : `rgba(${c.r},${c.g},${c.b},${+c.a.toFixed(3)})`;

const pair = (l, d) => ({ light: C(l), dark: C(d) });
const Look = {
  background: pair('F1F5F9', '0F172A'),
  surface: pair('FFFFFF', '1E293B'),
  surfaceAlt: pair('F8FAFC', '172033'),
  border: pair('E2E8F0', '334155'),
  divider: pair('F1F5F9', '273449'),
  text: pair('0F172A', 'F1F5F9'),
  textMuted: pair('64748B', '94A3B8'),
  textFaint: pair('94A3B8', '64748B'),
  fieldBorder: pair('CBD5E1', '475569'),
  nav: pair('FFFFFF', '1E293B'),
  navText: pair('475569', 'CBD5E1'),
  navDivider: pair('E2E8F0', '334155'),
  unpaid: pair('E11D48', 'FB7185'),
  header: { light: ['0F172A', '134E4A', '164E63'].map(C), dark: ['0B1220', '103F3B', '12404F'].map(C) },
  ocean: { light: ['0B1730', '1E3A8A', '1D4ED8'].map(C), dark: ['081122', '1A2F6E', '1E40AF'].map(C) },
  save: pair('2563EB', '3B82F6'),
  print: pair('059669', '10B981'),
  invoice: pair('B45309', 'D97706'),
  darkButton: pair('1E293B', '475569'),
  neutral: pair('F1F5F9', '334155'),
  neutralHover: pair('E2E8F0', '3E4C63'),
  neutralText: pair('334155', 'E2E8F0'),
};

const look = (o) => o && Object.fromEntries(Object.entries(o).map(([k, v]) => [k, C(v)]));
export const PRESETS = [
  { id: 'clinic', light: C('0D9488'), dark: C('2DD4BF'), lightLook: look({ brandAlt: '14B8A6' }) },
  {
    id: 'insurance', light: C('0B5A96'), dark: C('4AA3E8'),
    lightLook: look({
      background: 'F2F5F9', surface: 'FFFFFF', surfaceAlt: 'F5F8FB', border: 'DBE2EA', divider: 'E5EAF0',
      nav: '0A3D68', navText: 'C3D5E6', navActive: 'FFFFFF', navDivider: '1A4F7D', success: '1B7A3A',
      warning: '935D00', surgery: 'B3261E', brandAlt: '0E74C0',
    }),
    darkLook: look({
      background: '0F1620', surface: '18222F', surfaceAlt: '1E2A39', border: '283647', divider: '223042',
      nav: '0A1522', navText: '93A8BD', navActive: 'E6EEF6', navDivider: '16263A', brandAlt: '6CB6EE',
    }),
  },
  { id: 'teal', light: C('0D6E69'), dark: C('5CC0B8') },
  { id: 'blue', light: C('1F5FAD'), dark: C('7BAEF0') },
  { id: 'green', light: C('2B7A4B'), dark: C('72C796') },
  { id: 'indigo', light: C('4A4DB0'), dark: C('A3A6F2') },
  { id: 'maroon', light: C('8E2C48'), dark: C('E58AA5') },
  { id: 'slate', light: C('3E5566'), dark: C('9DB7CA') },
  {
    id: 'royal', light: C('6D28D9'), dark: C('A78BFA'), lightLook: look({ brandAlt: '7C3AED' }),
    header: { light: ['1E1B4B', '2E1065', '4C1D95'].map(C), dark: ['15123A', '240C52', '3B1677'].map(C) },
  },
];
export const presetById = (id) => PRESETS.find((p) => p.id === id) || PRESETS[0];

/** AppPalette.build */
export function buildPalette(isDark, brandId, gradient) {
  const preset = presetById(brandId);
  const dark = isDark;
  const own = (dark ? preset.darkLook : preset.lightLook) || {};
  const pick = (v, override) => override || (dark ? v.dark : v.light);
  const surface = pick(Look.surface, own.surface);
  const softOf = (c) => alphaBlend(withAlpha(c, dark ? 0.18 : 0.10), surface);
  const brand = dark ? preset.dark : preset.light;
  const surgery = own.surgery || (dark ? C('FB7185') : C('E11D48'));
  const floor = dark ? C('818CF8') : C('4F46E5');
  const warning = own.warning || (dark ? C('FBBF24') : C('B45309'));
  const success = own.success || (dark ? C('34D399') : C('047857'));
  const panel = own.nav || lerp(preset.light, BLACK, dark ? 0.45 : 0.22);
  const ownNav = own.nav;
  const ownSide = ownNav && lum(ownNav) < 0.3 ? ownNav : null;
  const picked = gradient === 'ocean' ? (dark ? Look.ocean.dark : Look.ocean.light) : null;
  const gradientOwn = picked || (preset.header ? (dark ? preset.header.dark : preset.header.light) : null);
  const clinic = preset.id === 'clinic' || gradientOwn != null;
  const header = gradientOwn || (dark ? Look.header.dark : Look.header.light);
  const side = (gradientOwn == null ? ownSide : null) ||
    (clinic ? header[0] : lerp(preset.light, dark ? C('0B1220') : C('0B1730'), dark ? 0.86 : 0.78));
  const plain = clinic && (ownSide == null || gradientOwn != null);
  const sideDeep = plain ? header[2] : lerp(side, BLACK, 0.28);
  const sideMid = plain ? header[1] : lerp(side, sideDeep, 0.5);
  const sideActive = ownSide ? (own.navActive || brand) : (dark ? C('E2E8F0') : C('F1F5F9'));
  const sideActiveInk = ownSide ? side : (clinic ? C('134E4A') : lerp(preset.light, BLACK, 0.25));
  const p = {
    isDark: dark,
    brand,
    onBrand: dark ? C('0C1315') : WHITE,
    brandStrong: dark ? lerp(preset.dark, WHITE, 0.15) : lerp(preset.light, BLACK, 0.22),
    brandSoft: softOf(brand),
    brandHover: lerp(brand, dark ? WHITE : BLACK, 0.14),
    background: pick(Look.background, own.background),
    surface,
    surfaceAlt: pick(Look.surfaceAlt, own.surfaceAlt),
    border: pick(Look.border, own.border),
    divider: pick(Look.divider, own.divider),
    text: pick(Look.text),
    textMuted: pick(Look.textMuted),
    textFaint: pick(Look.textFaint),
    surgery, surgerySoft: softOf(surgery),
    floor, floorSoft: softOf(floor),
    warning, warningSoft: softOf(warning),
    success, successSoft: softOf(success),
    nav: pick(Look.nav, own.nav),
    navText: pick(Look.navText, own.navText),
    navActive: own.navActive || brand,
    navDivider: pick(Look.navDivider, own.navDivider),
    unpaid: pick(Look.unpaid),
    brandAlt: own.brandAlt || brand,
    whatsapp: dark ? C('3CC174') : C('1C9E52'),
    navBadge: C('F2B134'),
    fieldBorder: pick(Look.fieldBorder, own.border),
    panel,
    panelText: own.navText || alphaBlend(withAlpha(WHITE, 0.8), panel),
    side, sideMid, sideDeep,
    sideText: ownSide ? (own.navText || C('C3D5E6'))
      : (clinic ? C('CCFBF1') : alphaBlend(withAlpha(WHITE, 0.74), side)),
    sideActive,
    sideActiveInk,
    sideChip: ownSide ? (own.brandAlt || brand) : (clinic ? C('4D14B8A6') : lerp(preset.light, WHITE, 0.08)),
    save: pick(Look.save), print: pick(Look.print), invoice: pick(Look.invoice), darkButton: pick(Look.darkButton),
    neutral: pick(Look.neutral), neutralHover: pick(Look.neutralHover), neutralText: pick(Look.neutralText),
  };
  p.sideActiveText = lum(p.sideActive) > 0.5 ? p.sideActiveInk : WHITE;
  p.softOf = (c, amount = 0.10) => alphaBlend(withAlpha(c, dark ? amount + 0.08 : amount), surface);
  p.softBorder = (c) => alphaBlend(withAlpha(c, dark ? 0.45 : 0.30), surface);
  return p;
}

const kebab = (s) => s.replace(/[A-Z]/g, (m) => '-' + m.toLowerCase());

/** Sets every colour as a CSS variable on <html>: --brand, --side-mid, … */
export function applyPalette(p) {
  const root = document.documentElement.style;
  for (const [k, v] of Object.entries(p)) {
    if (v && typeof v === 'object' && 'r' in v) root.setProperty('--' + kebab(k), css(v));
  }
  // Soft tints used by badges and chips.
  for (const k of ['brand', 'surgery', 'floor', 'warning', 'success', 'save', 'print', 'invoice', 'whatsapp', 'unpaid']) {
    root.setProperty(`--${k}-tint`, css(p.softOf(p[k])));
    root.setProperty(`--${k}-line`, css(p.softBorder(p[k])));
  }
  root.setProperty('--side-active-tint', css(p.softOf(p.sideActiveInk, 0.14)));
  root.setProperty('--band-tab-on', p.isDark ? '#5EEAD4' : css(p.sideActiveInk));
  document.documentElement.dataset.theme = p.isDark ? 'dark' : 'light';
}
