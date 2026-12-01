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

// 1.30.0: the security layer's answers.
const SECURITY_ERRORS = {
  step_up_required: ['Enter your password again to do this.', 'أدخل كلمة المرور مرة أخرى لإتمام هذا الإجراء.'],
  two_factor_setup_required: ['Set up two-step sign-in (authenticator app) to continue.', 'فعّل التحقق بخطوتين (تطبيق المصادقة) للمتابعة.'],
  two_factor_invalid: ['The code is wrong or expired.', 'الرمز غير صحيح أو منتهي.'],
  two_factor_challenge_expired: ['The sign-in took too long. Sign in again.', 'انتهت مهلة الدخول. سجّل الدخول مرة أخرى.'],
  rate_limited: (p) => [`Too many requests. Try again in ${p.retryAfterSeconds ?? 60} seconds.`, `طلبات كثيرة جداً. حاول بعد ${p.retryAfterSeconds ?? 60} ثانية.`],
  ip_throttled: (p) => [`Too many failed sign-ins from this device. Try again in ${p.minutes ?? 15} minutes.`, `محاولات دخول فاشلة كثيرة من هذا الجهاز. حاول بعد ${p.minutes ?? 15} دقيقة.`],
  lockdown: ['Emergency lockdown: this change is stopped for now. Clinical work continues. Ask the Admin.', 'إغلاق طارئ: هذا التعديل متوقف الآن. العمل السريري مستمر. راجع المدير.'],
  origin_not_allowed: ['Requests from another web site are not allowed.', 'غير مسموح بالطلبات من موقع آخر.'],
  idempotency_key_required: ['Reload the page (the server was updated) and try again.', 'أعد تحميل الصفحة (تم تحديث الخادم) ثم حاول مجدداً.'],
  idempotency_key_reused: ['This request was already sent with different data. Reload and try again.', 'أُرسل هذا الطلب سابقاً ببيانات مختلفة. أعد التحميل وحاول مجدداً.'],
  password_too_short: (p) => [`The password must be at least ${p.min ?? 8} characters.`, `يجب ألا تقل كلمة المرور عن ${p.min ?? 8} أحرف.`],
  too_short: (p) => [`The new password must be at least ${p.min ?? 8} characters.`, `يجب ألا تقل كلمة المرور الجديدة عن ${p.min ?? 8} أحرف.`],
  safety_backup_failed: ['A safety backup could not be made, so nothing was deleted. Check the backup folder.', 'تعذر عمل نسخة احتياطية للأمان، لذلك لم يُحذف شيء. تحقق من مجلد النسخ.'],
  break_glass_reason_required: ['Write why you need emergency access (at least 10 characters).', 'اكتب سبب الحاجة للوصول الطارئ (10 أحرف على الأقل).'],
  break_glass_not_allowed: ['Emergency access is not available for this account.', 'الوصول الطارئ غير متاح لهذا الحساب.'],
  backup_tampered: ['This backup was changed or damaged after it was made, or the key is wrong.', 'هذه النسخة تغيّرت أو تلفت بعد إنشائها، أو أن المفتاح غير صحيح.'],
  backup_key_missing: ['The key for this encrypted backup is not on this server. Import the saved keyring in the Security Center.', 'مفتاح هذه النسخة المشفرة غير موجود على هذا الخادم. استورد ملف المفاتيح المحفوظ من مركز الأمان.'],
};

export function errorText(code, params, fallback) {
  const sec = SECURITY_ERRORS[code];
  if (sec) {
    const [en, ar] = typeof sec === 'function' ? sec(params || {}) : sec;
    return arabic ? ar : en;
  }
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
