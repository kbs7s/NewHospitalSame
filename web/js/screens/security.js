// 1.30.0: "My security" (every account: two-step sign-in, my devices,
// emergency access) and the Admin's Security Center (the real state of
// every protection, lockdown, keys, restore test, the security log and
// the policy). Everything shown comes from the server; nothing here
// decides anything on its own.
import { api } from '../api.js';
import { isArabic, fmtDateTime } from '../i18n.js';
import { h, put, icon, button, field, toast, dialog, confirmDialog, spinner, badge } from '../ui.js';
import { stepUpDialog } from '../security_dialogs.js';
import { qrSvg } from '../qr.js';
import { adminPage } from './admin.js';
import { downloadCsv } from '../csv.js';

const tr = (en, ar) => (isArabic() ? ar : en);
const when = (v) => (v ? fmtDateTime(String(v).includes('T') || /[zZ]$/.test(v) ? v : String(v).replace(' ', 'T') + 'Z') : '—');

export function render(el, ctx) {
  return ctx.name === 'security-center' ? center(el, ctx) : mine(el, ctx);
}

const box = (title, sub, ...children) => h('div.card', { style: { padding: '18px', marginBottom: '14px' } },
  h('div', { style: { display: 'flex', alignItems: 'center', gap: '10px', marginBottom: sub ? '4px' : '12px' } }, h('b', { style: { fontSize: '16px' } }, title)),
  sub ? h('div.muted', { style: { fontSize: '13px', marginBottom: '12px' } }, sub) : null,
  ...children);
const row = (...c) => h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } }, ...c);

function browserName(ua) {
  if (!ua) return '—';
  const m = ua.match(/(Edg|Chrome|Firefox|Safari)\/[\d.]+/);
  const os = /Windows/.test(ua) ? 'Windows' : /Android/.test(ua) ? 'Android' : /iPhone|iPad/.test(ua) ? 'iOS' : /Mac OS/.test(ua) ? 'macOS' : /Linux/.test(ua) ? 'Linux' : '';
  return [m ? m[1].replace('Edg', 'Edge') : 'App', os].filter(Boolean).join(' · ');
}

function devicesTable(list, onRevoke, { showUser } = {}) {
  if (!list.length) return h('div.muted', '—');
  return h('div', { style: { overflowX: 'auto' } }, h('table.data-table', { style: { width: '100%' } },
    h('thead', h('tr', showUser ? h('th', tr('User', 'المستخدم')) : null, h('th', tr('Device', 'الجهاز')), h('th', tr('Address', 'العنوان')), h('th', tr('Signed in', 'دخل')), h('th', tr('Last seen', 'آخر نشاط')), h('th', ''))),
    h('tbody', list.map((x) => h('tr',
      showUser ? h('td', h('b', x.username), h('div.muted', { style: { fontSize: '12px' } }, x.role)) : null,
      h('td', browserName(x.userAgent), x.current ? h('span', { style: { marginInlineStart: '6px' } }, badge(tr('This device', 'هذا الجهاز'), 'success')) : null,
        x.breakGlassUntil ? h('span', { style: { marginInlineStart: '6px' } }, badge(tr('Emergency access', 'وصول طارئ'), 'surgery')) : null),
      h('td', { dir: 'ltr' }, x.ip || '—'),
      h('td', when(x.createdAt)),
      h('td', when(x.lastSeen)),
      h('td', x.current ? '' : button(tr('Sign out', 'تسجيل خروج'), { kind: 'text', small: true, onClick: () => onRevoke(x) })))))));
}

// ------------------------------------------------------------------ My security
function mine(el, ctx) {
  const body = adminPage(el, ctx, tr('My security', 'أمان حسابي'), { maxWidth: 820 });
  body.style.padding = '20px 16px 80px';
  const host = h('div');
  body.append(host);

  async function load() {
    put(host, spinner());
    let me;
    try { me = await api.get('/api/security/me'); } catch (e) { put(host, h('div.empty', e.message)); return; }
    put(host, twoFactorBox(me), await alertsBox(), devicesBox(me), me.breakGlassAllowed ? breakGlassBox(me) : null);
  }

  function twoFactorBox(me) {
    const sub = me.twoFactor
      ? tr(`On since ${when(me.twoFactorSince)}. Recovery codes left: ${me.recoveryCodesLeft}.`, `مفعّل منذ ${when(me.twoFactorSince)}. رموز الاسترداد المتبقية: ${me.recoveryCodesLeft}.`)
      : tr('Off. With it on, a stolen password alone cannot open your account: sign-in also needs a code from an app on your phone (Google or Microsoft Authenticator, FreeOTP…).',
        'غير مفعّل. عند تفعيله لا تكفي كلمة المرور المسروقة لفتح حسابك: يحتاج الدخول أيضاً رمزاً من تطبيق على هاتفك (Google أو Microsoft Authenticator أو FreeOTP…).');
    return box(tr('Two-step sign-in', 'التحقق بخطوتين'), sub,
      me.twoFactorRequired && !me.twoFactor ? h('div', { style: { color: 'var(--surgery)', fontWeight: 700, marginBottom: '10px' } }, tr('Required for Admin accounts: set it up to continue.', 'مطلوب لحسابات المدير: فعّله للمتابعة.')) : null,
      me.twoFactor
        ? row(
          button(tr('New recovery codes', 'رموز استرداد جديدة'), { kind: 'outlined', icon: 'key_outlined', onClick: async () => { try { const r = await api.post('/api/security/2fa/recovery-codes'); await showCodes(r.recoveryCodes); load(); } catch (e) { toast(e.message, 'error'); } } }),
          me.twoFactorRequired ? null : button(tr('Turn off', 'إيقاف'), { kind: 'text', onClick: async () => {
            if (!await confirmDialog(tr('Turn off two-step sign-in?', 'إيقاف التحقق بخطوتين؟'), tr('Your password alone will open your account again.', 'ستكفي كلمة المرور وحدها لفتح حسابك مجدداً.'), { danger: true })) return;
            try { await api.post('/api/security/2fa/disable'); toast(tr('Two-step sign-in is off', 'تم إيقاف التحقق بخطوتين')); load(); } catch (e) { toast(e.message, 'error'); }
          } }))
        : button(tr('Turn on', 'تفعيل'), { icon: 'shield_outlined', onClick: setup }));
  }

  async function setup() {
    let data;
    try { data = await api.post('/api/security/2fa/setup'); } catch (e) { toast(e.message, 'error'); return; }
    const qr = h('div', { style: { background: '#fff', padding: '10px', borderRadius: '10px', width: 'fit-content', margin: '0 auto' } });
    qr.innerHTML = qrSvg(data.uri, '200px'); // our own SVG, built from the server's otpauth link
    const code = field(tr('Code shown in the app', 'الرمز الظاهر في التطبيق'), { dir: 'ltr', autocomplete: 'one-time-code' });
    code.input.inputMode = 'numeric';
    code.input.maxLength = 6;
    const err = h('div', { style: { color: 'var(--surgery)', fontSize: '13px', minHeight: '18px' } });
    const codes = await dialog({
      title: tr('Turn on two-step sign-in', 'تفعيل التحقق بخطوتين'),
      content: () => h('div', { style: { display: 'grid', gap: '12px', maxWidth: '420px' } },
        h('ol', { style: { margin: 0, paddingInlineStart: '20px', lineHeight: 1.7, fontSize: '13.5px' } },
          h('li', tr('Install an authenticator app on your phone.', 'ثبّت تطبيق مصادقة على هاتفك.')),
          h('li', tr('In the app, add an account and scan this code.', 'في التطبيق أضف حساباً وامسح هذا الرمز.')),
          h('li', tr('Type the 6-digit code the app shows.', 'اكتب الرمز المكون من 6 أرقام الذي يظهره التطبيق.'))),
        qr,
        h('div.muted', { style: { fontSize: '12px', textAlign: 'center' } }, tr('Cannot scan? Type this key in the app:', 'لا يمكن المسح؟ اكتب هذا المفتاح في التطبيق:'),
          h('div', { dir: 'ltr', style: { fontFamily: 'monospace', fontSize: '14px', color: 'var(--text)', marginTop: '4px', wordBreak: 'break-all' } }, data.secret.replace(/(.{4})/g, '$1 ').trim())),
        code, err),
      actions: (close) => [
        button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(null) }),
        button(tr('Turn on', 'تفعيل'), { onClick: async () => {
          try { const r = await api.post('/api/security/2fa/enable', { code: code.input.value.trim() }); close(r.recoveryCodes); } catch (e) { err.textContent = e.message; }
        } }),
      ],
    });
    if (!codes) return;
    await showCodes(codes);
    toast(tr('Two-step sign-in is on', 'تم تفعيل التحقق بخطوتين'), 'success');
    load();
  }

  async function showCodes(codes) {
    const text = codes.join('\n');
    await dialog({
      title: tr('Your recovery codes', 'رموز الاسترداد'),
      content: () => h('div', { style: { display: 'grid', gap: '12px', maxWidth: '420px' } },
        h('div', { style: { color: 'var(--surgery)', fontSize: '13.5px', fontWeight: 600 } },
          tr('Keep these somewhere safe (printed, in a locked drawer). Each one signs you in once if you lose your phone. They are shown only now.',
            'احفظها في مكان آمن (مطبوعة في درج مقفل). كل رمز يُدخلك مرة واحدة إذا فقدت هاتفك. تظهر الآن فقط.')),
        h('div', { dir: 'ltr', style: { display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '6px 16px', fontFamily: 'monospace', fontSize: '15px', padding: '12px', background: 'var(--surface-2, #f3f4f6)', borderRadius: '8px' } },
          codes.map((c) => h('span', c)))),
      actions: (close) => [
        button(tr('Copy', 'نسخ'), { kind: 'text', onClick: async () => { try { await navigator.clipboard.writeText(text); toast(tr('Copied', 'تم النسخ')); } catch { toast(tr('Copy did not work: write them down', 'تعذر النسخ: اكتبها يدوياً'), 'error'); } } }),
        button(tr('I saved them', 'حفظتها'), { onClick: () => close(true) }),
      ],
    });
  }

  // 1.31.0: phone/browser alerts through Firebase (no patient details).
  async function alertsBox() {
    let cfg = { enabled: false };
    try { cfg = await api.get('/api/push/config'); } catch { /* older server */ }
    if (!cfg.enabled) return null;
    const push = await import('../push.js');
    const block = push.pushBlocker();
    const on = push.pushOnHere();
    return box(tr('Alerts on this device', 'التنبيهات على هذا الجهاز'),
      tr('Get an alert even when PatientFlow is closed ("New lab result", "Patient arrived"). Alerts never show a patient\'s name or details.',
        'استلم تنبيهاً حتى لو كان PatientFlow مغلقاً («نتيجة مختبر جديدة»، «وصول مريض»). لا تظهر في التنبيه أسماء المرضى أو تفاصيلهم.'),
      block ? h('div', { style: { color: 'var(--surgery)', fontSize: '13.5px' } }, block)
        : on ? row(badge(tr('On', 'مفعّل'), 'success'), button(tr('Turn off', 'إيقاف'), { kind: 'text', onClick: async () => { await push.disablePush(); load(); } }))
          : button(tr('Turn on alerts', 'تفعيل التنبيهات'), { icon: 'notifications_active_outlined', onClick: async () => {
            try { await push.enablePush(); toast(tr('Alerts are on for this device', 'تم تفعيل التنبيهات لهذا الجهاز'), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
          } }));
  }

  function devicesBox(me) {
    return box(tr('My devices', 'أجهزتي'), tr('Where your account is signed in now. Sign out a device you do not recognise, then change your password.', 'الأجهزة التي حسابك مسجل فيها الآن. سجّل خروج أي جهاز لا تعرفه ثم غيّر كلمة المرور.'),
      devicesTable(me.sessions, async (x) => { try { await api.del(`/api/security/sessions/${x.id}`); toast(tr('Signed out', 'تم تسجيل الخروج')); load(); } catch (e) { toast(e.message, 'error'); } }));
  }

  function breakGlassBox(me) {
    const active = me.breakGlassUntil && new Date(me.breakGlassUntil) > new Date();
    if (!active) {
      const reason = field(tr('Why do you need it? (written to the log, Admin is told)', 'لماذا تحتاجه؟ (يُسجَّل ويُبلَّغ المدير)'), { multiline: true, rows: 2 });
      const pid = field(tr('Patient number (if known)', 'رقم المريض (إن وُجد)'), { dir: 'ltr' });
      return box(tr('Emergency access (break-glass)', 'الوصول الطارئ'),
        tr('In an emergency you can read any patient\'s record for 30 minutes. Every record you open is logged with your reason.', 'في الطوارئ يمكنك قراءة ملف أي مريض لمدة 30 دقيقة. كل ملف تفتحه يُسجَّل مع السبب.'),
        h('div', { style: { display: 'grid', gap: '10px' } }, reason, pid,
          row(button(tr('Start emergency access', 'بدء الوصول الطارئ'), { kind: 'danger', icon: 'emergency_outlined', onClick: async () => {
            try { await api.post('/api/security/break-glass', { reason: reason.input.value, pid: pid.input.value }); toast(tr('Emergency access for 30 minutes', 'وصول طارئ لمدة 30 دقيقة'), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
          } }))));
    }
    const pidIn = field(tr('Patient number', 'رقم المريض'), { dir: 'ltr' });
    const out = h('div');
    const open = async () => {
      const p = pidIn.input.value.trim();
      if (!p) return;
      put(out, spinner());
      try { put(out, record(await api.get(`/api/patients/${encodeURIComponent(p)}`))); } catch (e) { put(out, h('div.muted', e.message)); }
    };
    pidIn.input.addEventListener('keydown', (e) => { if (e.key === 'Enter') open(); });
    return box(tr('Emergency access is ON', 'الوصول الطارئ مفعّل'),
      tr(`Until ${when(me.breakGlassUntil)}. Read only; every record you open is logged.`, `حتى ${when(me.breakGlassUntil)}. قراءة فقط؛ كل ملف تفتحه يُسجَّل.`),
      row(pidIn, button(tr('Open record', 'فتح الملف'), { onClick: open }),
        button(tr('End now', 'إنهاء الآن'), { kind: 'text', onClick: async () => { await api.del('/api/security/break-glass'); load(); } })),
      out);
  }

  load();
}

/** A patient record as plain label/value lines (no screen of its own). */
function record(p) {
  const skip = new Set(['photo', 'history']);
  const rows = Object.entries(p || {}).filter(([k, v]) => !skip.has(k) && v != null && v !== '' && typeof v !== 'object');
  return h('div.card', { style: { padding: '12px', marginTop: '12px', display: 'grid', gridTemplateColumns: 'minmax(120px, 200px) 1fr', gap: '6px 14px', fontSize: '13.5px' } },
    rows.flatMap(([k, v]) => [h('span.muted', k), h('span', { dir: 'auto' }, String(v))]));
}

// ------------------------------------------------------------------ Security Center (Admin)
const STATUS = {
  protected: ['success', 'verified_user_outlined', () => tr('Protected', 'محمي')],
  warning: ['warning', 'warning_amber_rounded', () => tr('Warning', 'تحذير')],
  vulnerable: ['surgery', 'gpp_bad_outlined', () => tr('Vulnerable', 'معرّض للخطر')],
  not_configured: ['neutral', 'settings_outlined', () => tr('Not configured', 'غير مُعد')],
  not_tested: ['brand', 'help_outline_rounded', () => tr('Not tested', 'غير مُختبر')],
  not_applicable: ['neutral', 'remove_circle_outline_rounded', () => tr('Not applicable', 'لا ينطبق')],
};
const NAMES = {
  transport: ['Network encryption (HTTPS)', 'تشفير الشبكة (HTTPS)'],
  sessions: ['Sessions', 'جلسات الدخول'],
  two_factor: ['Two-step sign-in', 'التحقق بخطوتين'],
  passwords: ['Passwords', 'كلمات المرور'],
  brute_force: ['Password guessing', 'تخمين كلمات المرور'],
  rate_limit: ['Request limits', 'حدود الطلبات'],
  step_up: ['Re-confirm dangerous actions', 'تأكيد الإجراءات الخطرة'],
  idempotency: ['Duplicate / replayed payments', 'الدفعات المكررة أو المعادة'],
  headers: ['Browser protections', 'حماية المتصفح'],
  cors: ['Other web sites', 'المواقع الأخرى'],
  backup_encryption: ['Backup encryption', 'تشفير النسخ الاحتياطية'],
  backups: ['Backups', 'النسخ الاحتياطية'],
  restore_test: ['Restore test', 'اختبار الاسترجاع'],
  audit_log: ['Security log', 'سجل الأمان'],
  lockdown: ['Emergency lockdown', 'الإغلاق الطارئ'],
  break_glass: ['Emergency access', 'الوصول الطارئ'],
  ai: ['AI services', 'خدمات الذكاء الاصطناعي'],
  dependencies: ['Software components', 'مكونات البرنامج'],
};

function center(el, ctx) {
  const body = adminPage(el, ctx, tr('Security Center', 'مركز الأمان'), { maxWidth: 1080 });
  body.style.padding = '20px 16px 80px';
  const host = h('div');
  body.append(host);

  async function load() {
    put(host, spinner());
    let st, settings, sessions, keys;
    try {
      [st, settings, sessions, keys] = await Promise.all([
        api.get('/api/security/status'), api.get('/api/security/settings'),
        api.get('/api/security/sessions', { all: '1' }), api.get('/api/security/keys')]);
    } catch (e) { put(host, h('div.empty', e.message)); return; }
    const logHost = h('div');
    put(host, lockdownBox(st.lockdown), statusBox(st), actionsBox(keys), settingsBox(settings),
      box(tr('Signed-in devices', 'الأجهزة المسجلة'), tr(`${sessions.length} active.`, `${sessions.length} نشطة.`),
        devicesTable(sessions, async (x) => { try { await api.del(`/api/security/sessions/${x.id}`); load(); } catch (e) { toast(e.message, 'error'); } }, { showUser: true }),
        h('div', { style: { marginTop: '10px' } }, button(tr('Sign out everyone else', 'تسجيل خروج الجميع عداي'), { kind: 'outlined', onClick: async () => {
          if (!await confirmDialog(tr('Sign out every other device?', 'تسجيل خروج كل الأجهزة الأخرى؟'), tr('Everyone signs in again. Use it if a password may be stolen.', 'سيدخل الجميع مجدداً. استخدمه إذا كان هناك احتمال سرقة كلمة مرور.'), { danger: true })) return;
          try { const r = await api.post('/api/security/sessions/revoke-all'); toast(tr(`${r.signedOut} signed out`, `تم تسجيل خروج ${r.signedOut}`)); load(); } catch (e) { toast(e.message, 'error'); }
        } }))),
      twoFactorResetBox(),
      box(tr('Security log', 'سجل الأمان'), tr('Append-only and hash-chained: sign-ins, accounts, money, backups, settings, emergency access.', 'لا يمكن تعديله ومترابط بالبصمات: الدخول والحسابات والأموال والنسخ والإعدادات والوصول الطارئ.'), logHost));
    auditLog(logHost);
  }

  function lockdownBox(ld) {
    if (ld) {
      return h('div.card', { style: { padding: '16px', marginBottom: '14px', border: '2px solid var(--surgery)', background: 'color-mix(in srgb, var(--surgery) 8%, transparent)' } },
        row(icon('lock_outlined', 26, 'var(--surgery)'), h('div', { style: { flex: 1 } },
          h('b', { style: { fontSize: '16px', color: 'var(--surgery)' } }, tr('EMERGENCY LOCKDOWN IS ON', 'الإغلاق الطارئ مفعّل')),
          h('div.muted', tr(`Since ${when(ld.at)} by ${ld.by}: ${ld.reason}`, `منذ ${when(ld.at)} بواسطة ${ld.by}: ${ld.reason}`)),
          h('div.muted', { style: { fontSize: '12.5px' } }, tr('Money, accounts, settings and deletes are stopped for everyone but Admin. Clinical work continues.', 'الأموال والحسابات والإعدادات والحذف متوقفة للجميع عدا المدير. العمل السريري مستمر.'))),
        button(tr('End lockdown', 'إنهاء الإغلاق'), { onClick: async () => { try { await api.post('/api/security/lockdown', { on: false }); load(); } catch (e) { toast(e.message, 'error'); } } })));
    }
    return null;
  }

  function statusBox(st) {
    const items = st.items;
    const count = (k) => items.filter((i) => i.status === k).length;
    return box(tr('Protections', 'الحمايات'), tr(`Checked ${when(st.checkedAt)} · server ${st.version} · ${st.counts.failedSignIns24h} failed sign-ins in 24 h`, `فُحص ${when(st.checkedAt)} · الخادم ${st.version} · ${st.counts.failedSignIns24h} محاولة دخول فاشلة خلال 24 ساعة`),
      row(...Object.keys(STATUS).filter((k) => count(k)).map((k) => badge(`${STATUS[k][2]()}: ${count(k)}`, STATUS[k][0], STATUS[k][1]))),
      h('div', { style: { display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(300px, 1fr))', gap: '10px', marginTop: '12px' } },
        items.map((i) => {
          const [tone, ic, label] = STATUS[i.status] || STATUS.not_tested;
          const name = NAMES[i.id] ? tr(...NAMES[i.id]) : i.id;
          return h('div.card', { style: { padding: '12px', boxShadow: 'none', border: '1px solid var(--border, #e5e7eb)' }, dataset: { status: i.status, item: i.id } },
            row(h('b', { style: { flex: 1 } }, name), badge(label(), tone, ic)),
            h('div', { dir: 'auto', style: { fontSize: '12.5px', color: 'var(--text-muted)', marginTop: '6px', lineHeight: 1.5 } }, i.detail));
        })));
  }

  function actionsBox(keys) {
    const fileIn = h('input', { type: 'file', accept: '.json,application/json', hidden: true });
    fileIn.onchange = async () => {
      const f = fileIn.files[0];
      if (!f) return;
      try { const r = await api.post('/api/security/keys/import', { text: await f.text() }); toast(tr(`Keys added: ${r.added.length}`, `المفاتيح المضافة: ${r.added.length}`), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
      fileIn.value = '';
    };
    const run = (label, ic, fn, kind = 'outlined') => button(label, { kind, icon: ic, onClick: async () => { try { await fn(); } catch (e) { toast(e.message, 'error'); } } });
    return box(tr('Checks and keys', 'الفحوص والمفاتيح'),
      tr(`Backup key: ${keys.current}${keys.exported ? ' (saved outside this PC)' : ' — NOT exported yet'} · ${keys.keys.length} key(s) kept for older backups.`,
        `مفتاح النسخ: ${keys.current}${keys.exported ? ' (محفوظ خارج هذا الحاسوب)' : ' — لم يُصدَّر بعد'} · ${keys.keys.length} مفتاح للنسخ الأقدم.`),
      row(
        run(tr('Run restore test', 'تشغيل اختبار الاسترجاع'), 'restore_rounded', async () => {
          const r = await api.post('/api/security/backup-test');
          toast(r.ok ? tr(`Restore test OK: ${r.name} in ${r.ms} ms`, `اختبار الاسترجاع ناجح: ${r.name} خلال ${r.ms} ms`) : tr(`Restore test FAILED: ${r.error}`, `فشل اختبار الاسترجاع: ${r.error}`), r.ok ? 'success' : 'error');
          load();
        }),
        run(tr('Verify security log', 'التحقق من سجل الأمان'), 'fact_check_outlined', async () => {
          const v = await api.get('/api/security/audit/verify');
          toast(v.ok ? tr(`Security log intact: ${v.count} rows`, `سجل الأمان سليم: ${v.count} سطر`) : tr(`TAMPERING FOUND at row ${v.brokenAt}`, `تم اكتشاف تلاعب عند السطر ${v.brokenAt}`), v.ok ? 'success' : 'error');
          load();
        }),
        run(tr('Export backup keys', 'تصدير مفاتيح النسخ'), 'key_outlined', async () => {
          if (!await confirmDialog(tr('Export the backup keys?', 'تصدير مفاتيح النسخ؟'), tr('Save the file on a USB stick kept in a safe, NOT in the backup folder. Without it, encrypted backups cannot be opened on another PC. Anyone with the file and a backup can read the data.', 'احفظ الملف على ذاكرة USB في خزنة، وليس في مجلد النسخ. بدونه لا يمكن فتح النسخ المشفرة على حاسوب آخر. ومن يملك الملف ونسخة يمكنه قراءة البيانات.'))) return;
          const res = await api.request('POST', '/api/security/keys/export', { raw: true });
          if (!res.ok) throw new Error(`HTTP ${res.status}`);
          const blob = await res.blob();
          const a = h('a', { href: URL.createObjectURL(blob), download: 'patientflow-keyring.json' });
          document.body.append(a); a.click(); a.remove();
          setTimeout(() => URL.revokeObjectURL(a.href), 2000);
          load();
        }, keys.exported ? 'outlined' : 'primary'),
        run(tr('New backup key', 'مفتاح نسخ جديد'), 'autorenew_rounded', async () => {
          if (!await confirmDialog(tr('Make a new backup key?', 'إنشاء مفتاح نسخ جديد؟'), tr('New backups use it; older backups keep their key. Export the keys again afterwards.', 'النسخ الجديدة تستخدمه، والقديمة تبقى بمفتاحها. صدّر المفاتيح مجدداً بعد ذلك.'))) return;
          await api.post('/api/security/keys/rotate');
          load();
        }),
        run(tr('Import keys', 'استيراد مفاتيح'), 'upload_file_rounded', async () => fileIn.click()),
        fileIn,
        run(tr('Start lockdown', 'بدء الإغلاق الطارئ'), 'lock_outlined', startLockdown, 'danger')));
  }

  async function startLockdown() {
    const reason = field(tr('Reason (shown to staff)', 'السبب (يظهر للموظفين)'), { multiline: true, rows: 2 });
    const out = h('input', { type: 'checkbox' });
    const ok = await dialog({
      title: tr('Emergency lockdown', 'الإغلاق الطارئ'),
      content: () => h('div', { style: { display: 'grid', gap: '12px', maxWidth: '440px' } },
        h('div.muted', { style: { fontSize: '13.5px' } }, tr('Stops money, accounts, settings, letters and deletes for everyone but Admin. Patients, nursing, doctors, lab, imaging, blood, theatre and pharmacy dispensing carry on.', 'يوقف الأموال والحسابات والإعدادات والكتب والحذف للجميع عدا المدير. المرضى والتمريض والأطباء والمختبر والأشعة والدم والعمليات وصرف الأدوية تستمر.')),
        reason, h('label', { style: { display: 'flex', gap: '8px', alignItems: 'center' } }, out, tr('Also sign out every other device now', 'وتسجيل خروج كل الأجهزة الأخرى الآن'))),
      actions: (close) => [button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }), button(tr('Start lockdown', 'بدء الإغلاق'), { kind: 'danger', onClick: () => close(true) })],
    });
    if (!ok) return;
    await api.post('/api/security/lockdown', { on: true, reason: reason.input.value, signOutOthers: out.checked });
    load();
  }

  function settingsBox(v) {
    const num = (k, en, ar) => { const f = field(tr(en, ar), { type: 'number', value: v[k], dir: 'ltr' }); f.dataset.key = k; return f; };
    const chk = (k, en, ar) => { const c = h('input', { type: 'checkbox' }); c.checked = !!v[k]; c.dataset.key = k; return h('label', { style: { display: 'flex', gap: '8px', alignItems: 'center', fontSize: '14px' } }, c, tr(en, ar)); };
    const nums = [
      num('sessionIdleHours', 'Sign out after idle (hours)', 'خروج بعد خمول (ساعات)'),
      num('sessionAbsoluteHours', 'Longest session (hours)', 'أطول جلسة (ساعات)'),
      num('stepUpMinutes', 'Re-confirm lasts (minutes)', 'مدة التأكيد (دقائق)'),
      num('passwordMinLength', 'Shortest password', 'أقصر كلمة مرور'),
      num('loginIpMaxFailures', 'Failed sign-ins per device (15 min)', 'محاولات فاشلة لكل جهاز (15 دقيقة)'),
      num('rateUserPerMinute', 'Requests per account per minute', 'طلبات لكل حساب في الدقيقة'),
      num('rateIpPerMinute', 'Requests per device per minute', 'طلبات لكل جهاز في الدقيقة'),
    ];
    const checks = [
      chk('require2faAdmin', 'Admin accounts must use two-step sign-in', 'حسابات المدير يجب أن تستخدم التحقق بخطوتين'),
      chk('requireIdempotencyMoney', 'Money requests must carry a one-time key', 'طلبات الأموال يجب أن تحمل مفتاحاً لمرة واحدة'),
      chk('backupEncryption', 'Encrypt new backups', 'تشفير النسخ الجديدة'),
    ];
    const origins = field(tr('Other allowed web addresses (one per line, e.g. https://192.168.1.10:8443)', 'عناوين ويب أخرى مسموحة (سطر لكل عنوان)'), { multiline: true, rows: 2, value: (v.allowedOrigins || []).join('\n'), dir: 'ltr' });
    return box(tr('Policy', 'السياسة'), null,
      h('div', { style: { display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(230px, 1fr))', gap: '12px' } }, nums),
      h('div', { style: { display: 'grid', gap: '8px', margin: '14px 0' } }, checks), origins,
      h('div', { style: { marginTop: '12px' } }, button(tr('Save policy', 'حفظ السياسة'), { onClick: async () => {
        const out = { allowedOrigins: origins.input.value.split(/\s+/).map((x) => x.trim()).filter(Boolean) };
        for (const f of nums) out[f.dataset.key] = parseInt(f.input.value, 10);
        for (const c of checks) { const i = c.querySelector('input'); out[i.dataset.key] = i.checked; }
        try { await api.put('/api/security/settings', out); toast(tr('Saved', 'تم الحفظ'), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
      } })));
  }

  function twoFactorResetBox() {
    const who = field(tr('Username', 'اسم المستخدم'), { dir: 'ltr' });
    return box(tr('Lost phone', 'هاتف مفقود'), tr('Turns off two-step sign-in for one account and signs it out. The person sets it up again.', 'يوقف التحقق بخطوتين لحساب واحد ويسجل خروجه. يعيد الشخص إعداده.'),
      row(who, button(tr('Reset two-step sign-in', 'إعادة ضبط التحقق بخطوتين'), { kind: 'outlined', onClick: async () => {
        try {
          const users = await api.get('/api/users');
          const u = users.find((x) => x.username === who.input.value.trim());
          if (!u) throw new Error(tr('No such user', 'لا يوجد مستخدم بهذا الاسم'));
          if (!await confirmDialog(tr(`Reset two-step sign-in for ${u.username}?`, `إعادة ضبط التحقق بخطوتين لـ ${u.username}؟`), tr('Check it is really them (in person) first.', 'تأكد أولاً أنه الشخص نفسه (حضورياً).'), { danger: true })) return;
          await api.post(`/api/security/users/${u.id}/2fa/reset`);
          toast(tr('Done', 'تم'), 'success');
        } catch (e) { toast(e.message, 'error'); }
      } })));
  }

  // The export is a step-up action: on the first refusal ask for the
  // password, then try once more.
  async function exportAudit(mayAsk) {
    try {
      const res = await api.request('GET', '/api/security/audit/export', { raw: true });
      if (res.status === 403 && mayAsk) {
        const d = await res.json();
        if (d.code === 'step_up_required' && await stepUpDialog(d.params || {})) return exportAudit(false);
        if (d.code !== 'step_up_required') throw new Error(d.error);
        return;
      }
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const a = h('a', { href: URL.createObjectURL(await res.blob()), download: 'security-audit.json' });
      document.body.append(a); a.click(); a.remove();
    } catch (e) { toast(e.message, 'error'); }
  }

  async function auditLog(hostEl) {
    let action = '';
    const filter = h('select', { style: { padding: '6px 8px', borderRadius: '8px' } }, h('option', { value: '' }, tr('All actions', 'كل الإجراءات')));
    const list = h('div');
    const load2 = async () => {
      put(list, spinner());
      try {
        const rows = await api.get('/api/security/audit', { action, limit: '300' });
        if (!filter.dataset.filled) {
          const acts = ['LOGIN_SUCCESS', 'LOGIN_FAILED', 'ACCOUNT_LOCKED', 'LOGIN_THROTTLED', 'STEP_UP', '2FA_ENABLED', 'SESSION_REVOKED', 'MONEY_POST', 'USER_POST', 'USER_PUT', 'USER_DELETE', 'PERMISSION_PUT', 'PATIENT_DELETE', 'BACKUP_CREATED', 'BACKUP_AUTO', 'BACKUP_RESTORED', 'RESTORE_TEST', 'KEY_ROTATED', 'KEYRING_EXPORTED', 'LOCKDOWN_ON', 'LOCKDOWN_OFF', 'LOCKDOWN_BLOCKED', 'BREAK_GLASS_START', 'BREAK_GLASS_ACCESS', 'REPLAY_BLOCKED', 'ORIGIN_BLOCKED', 'RATE_LIMITED', 'SECURITY_SETTINGS'];
          for (const a of acts) filter.append(h('option', { value: a }, a));
          filter.dataset.filled = '1';
        }
        put(list, rows.length ? h('div', { style: { overflowX: 'auto', maxHeight: '420px' } }, h('table.data-table', { style: { width: '100%', fontSize: '12.5px' } },
          h('thead', h('tr', ['#', tr('Time', 'الوقت'), tr('Who', 'من'), tr('Address', 'العنوان'), tr('Action', 'الإجراء'), tr('Target', 'الهدف'), tr('Result', 'النتيجة'), tr('Detail', 'تفاصيل')].map((x) => h('th', x)))),
          h('tbody', rows.map((r) => h('tr', h('td', String(r.id)), h('td', when(r.at)), h('td', r.actor), h('td', { dir: 'ltr' }, r.ip || ''), h('td', h('b', r.action)), h('td', { dir: 'ltr' }, r.target || ''),
            h('td', r.outcome === 'ok' ? badge('ok', 'success') : badge(r.outcome, 'warning')), h('td', { dir: 'auto' }, r.detail ? JSON.stringify(r.detail) : '')))))) : h('div.muted', '—'));
      } catch (e) { put(list, h('div.muted', e.message)); }
    };
    filter.onchange = () => { action = filter.value; load2(); };
    put(hostEl, row(filter,
      button(tr('Export (JSON)', 'تصدير (JSON)'), { kind: 'text', icon: 'file_download_outlined', onClick: () => exportAudit(true) }),
      button(tr('Excel (CSV)', 'Excel (CSV)'), { kind: 'text', onClick: async () => {
        const rows = await api.get('/api/security/audit', { action, limit: '1000' });
        downloadCsv('security-log', ['#', 'at', 'actor', 'ip', 'action', 'target', 'outcome', 'detail'], rows.map((r) => [r.id, r.at, r.actor, r.ip || '', r.action, r.target || '', r.outcome, r.detail ? JSON.stringify(r.detail) : '']));
      } })), list);
    load2();
  }

  load();
  return null;
}

