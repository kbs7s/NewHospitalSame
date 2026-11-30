// English / Arabic. The texts are the app's own (strings.js is generated
// from app/lib/l10n/strings.dart); strings_extra.js adds the few the
// generator can't convert.
import { buildStrings } from './strings.js';
import { extraStrings } from './strings_extra.js';
import { serverErrorText } from './server_errors.js';
import { store } from './store.js';

let arabic = false;
export let s = null;

function make(ar) {
  const t = (en, a) => (ar ? a : en);
  const base = buildStrings(t, ar);
  const extra = extraStrings(t, ar, base);
  Object.defineProperties(base, Object.getOwnPropertyDescriptors(extra));
  base.isArabic = ar;
  return base;
}
function build() { s = make(arabic); }

let arabicSet = null;
/** The Arabic texts whatever the language (the Accounts papers print in Arabic, as S(true)). */
export const arabicStrings = () => (arabicSet ||= make(true));
let englishSet = null;
/** The texts of one language whatever the screen's (a letter prints in its own language). */
export const stringsFor = (ar) => (ar ? arabicStrings() : (englishSet ||= make(false)));

/** The saved choice, else the browser's language (as the app follows the device). */
export function initLanguage() {
  const saved = store.get('locale');
  arabic = saved ? saved === 'ar' : (navigator.language || '').toLowerCase().startsWith('ar');
  build();
  applyDir();
}

export function setLanguage(code) {
  store.set('locale', code);
  arabic = code === 'ar';
  build();
  applyDir();
}

export const isArabic = () => arabic;

function applyDir() {
  document.documentElement.lang = arabic ? 'ar' : 'en';
  document.documentElement.dir = arabic ? 'rtl' : 'ltr';
}

export function errorText(code, params, fallback) {
  return serverErrorText(code, params || {}, arabic) || fallback;
}

// ---- Numbers and dates, as the app writes them (Western digits) ----

export function fmtInt(n) {
  if (n == null || n === '') return '';
  return Math.round(Number(n)).toLocaleString('en-US');
}

export function pad2(n) { return String(n).padStart(2, '0'); }

export function parseServerDate(v) {
  if (!v) return null;
  if (v instanceof Date) return v;
  // parseServerTime (utils/time_format.dart): SQLite's "YYYY-MM-DD HH:MM[:SS]"
  // is UTC; an ISO time without a zone is the server PC's local time.
  const t = String(v).trim();
  const d = /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}(:\d{2})?$/.test(t) ? new Date(t.replace(' ', 'T') + 'Z') : new Date(t);
  return isNaN(d) ? null : d;
}

export function fmtDate(v) {
  const d = parseServerDate(v);
  return d ? `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}` : '';
}

export function fmtDateTime(v) {
  const d = parseServerDate(v);
  return d ? `${fmtDate(d)} ${pad2(d.getHours())}:${pad2(d.getMinutes())}` : '';
}

export function fmtTime(v) {
  const d = parseServerDate(v);
  return d ? `${pad2(d.getHours())}:${pad2(d.getMinutes())}` : '';
}
