// 1.30.0: the security layer's two small dialogs. The server decides
// everything; these only collect what it asks for.
//  - step-up: "enter your password again" (and the 6-digit code when the
//    account uses two-step sign-in) before a dangerous action;
//  - the authenticator code at sign-in.
import { api } from './api.js';
import { isArabic } from './i18n.js';
import { h, button, field, dialog, icon } from './ui.js';

const tr = (en, ar) => (isArabic() ? ar : en);

function codeField(label) {
  const f = field(label, { autocomplete: 'one-time-code', dir: 'ltr' });
  f.input.inputMode = 'numeric';
  f.input.maxLength = 6;
  f.input.style.letterSpacing = '4px';
  return f;
}

/** Re-enter the password (+ code). Resolves true once the server accepted it. */
export function stepUpDialog(params = {}) {
  const pass = field(tr('Your password', 'كلمة المرور'), { type: 'password', autocomplete: 'current-password' });
  const code = params.twoFactor ? codeField(tr('Code from the authenticator app', 'الرمز من تطبيق المصادقة')) : null;
  const err = h('div', { style: { color: 'var(--surgery)', fontSize: '13px', minHeight: '18px' } });
  let busy = false;
  return dialog({
    title: tr('Confirm it is you', 'تأكيد الهوية'),
    content: (close) => {
      const go = () => submit(close);
      pass.input.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); go(); } });
      code?.input.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); go(); } });
      return h('div', { style: { display: 'grid', gap: '12px', minWidth: 'min(360px, 80vw)' } },
        h('div', { style: { display: 'flex', gap: '10px', alignItems: 'flex-start', color: 'var(--text-muted)', fontSize: '13.5px' } },
          icon('shield_outlined', 22, 'var(--brand)'),
          h('span', tr(`This action is protected. Enter your password${params.twoFactor ? ' and the code' : ''} again; it stays unlocked for ${params.minutes || 5} minutes.`,
            `هذا الإجراء محمي. أدخل كلمة المرور${params.twoFactor ? ' والرمز' : ''} مرة أخرى؛ يبقى مفتوحاً ${params.minutes || 5} دقائق.`))),
        pass, code, err);
    },
    actions: (close) => [
      button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(false) }),
      button(tr('Confirm', 'تأكيد'), { onClick: () => submit(close) }),
    ],
  });
  async function submit(close) {
    if (busy || !pass.input.value) return;
    busy = true;
    err.textContent = '';
    try {
      await api.post('/api/security/step-up', { password: pass.input.value, ...(code ? { code: code.input.value.trim() } : {}) }, { retried: true });
      close(true);
    } catch (e) {
      err.textContent = e.message;
    } finally {
      busy = false;
    }
  }
}

/** The code at sign-in: { code } or { recoveryCode }, or null if cancelled. */
export function twoFactorDialog() {
  const last = twoFactorDialog.lastError;
  twoFactorDialog.lastError = null;
  let recovery = false;
  const code = codeField(tr('6-digit code', 'الرمز من 6 أرقام'));
  const rec = field(tr('Recovery code', 'رمز الاسترداد'), { dir: 'ltr', autocomplete: 'off' });
  rec.hidden = true;
  const toggle = h('button.btn.btn-text', { type: 'button' }, tr('Use a recovery code instead', 'استخدم رمز استرداد بدلاً من ذلك'));
  toggle.onclick = () => {
    recovery = !recovery;
    code.hidden = recovery;
    rec.hidden = !recovery;
    toggle.textContent = recovery ? tr('Use the app code', 'استخدم رمز التطبيق') : tr('Use a recovery code instead', 'استخدم رمز استرداد بدلاً من ذلك');
    (recovery ? rec : code).input.focus();
  };
  const answer = () => (recovery ? (rec.input.value.trim() ? { recoveryCode: rec.input.value.trim() } : null) : (code.input.value.trim() ? { code: code.input.value.trim() } : null));
  return dialog({
    title: tr('Two-step sign-in', 'التحقق بخطوتين'),
    content: (close) => {
      for (const f of [code, rec]) f.input.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); const a = answer(); if (a) close(a); } });
      return h('div', { style: { display: 'grid', gap: '12px', minWidth: 'min(360px, 80vw)' } },
        h('div', { style: { color: 'var(--text-muted)', fontSize: '13.5px' } },
          tr('Open the authenticator app on your phone and type the code shown for this hospital.', 'افتح تطبيق المصادقة على هاتفك واكتب الرمز الظاهر لهذا المستشفى.')),
        last ? h('div', { style: { color: 'var(--surgery)', fontSize: '13px' } }, last) : null,
        code, rec, toggle);
    },
    actions: (close) => [
      button(tr('Cancel', 'إلغاء'), { kind: 'text', onClick: () => close(null) }),
      button(tr('Continue', 'متابعة'), { onClick: () => { const a = answer(); if (a) close(a); } }),
    ],
  }).then((v) => v || null);
}
