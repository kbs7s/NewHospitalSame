// Changing my password (app/lib/screens/change_password_screen.dart); the
// first sign-in with a given password must change it ("forced").
import { api } from '../api.js';
import { s } from '../i18n.js';
import { h, icon, iconButton, button, field, toast } from '../ui.js';
import { state } from '../state.js';
import { sectionCard } from './patient_detail.js';
import { signOut, showShell } from '../app.js';

export function render(el, ctx) {
  const forced = !!ctx.params.forced;
  const cur = field(s.currentPassword, { type: 'password', autocomplete: 'current-password' });
  const next = field(s.newPassword, { type: 'password', autocomplete: 'new-password' });
  const again = field(s.confirmNewPassword, { type: 'password', autocomplete: 'new-password' });
  const err = h('div', { style: { color: 'var(--surgery)', fontSize: '13px' }, hidden: true });
  let saving = false;
  const fail = (msg) => { err.textContent = msg; err.hidden = false; };

  const save = async () => {
    if (saving) return;
    err.hidden = true;
    if (!cur.input.value) return fail(s.required);
    if (next.input.value.length < 4) return fail(s.atLeast4Chars);
    if (next.input.value !== again.input.value) return fail(s.passwordsDoNotMatch);
    if (next.input.value === cur.input.value) return fail(s.newPasswordMustDiffer);
    saving = true;
    try {
      await api.post('/api/users/me/password', { currentPassword: cur.input.value, newPassword: next.input.value });
      toast(s.passwordChanged, 'success');
      if (forced) {
        state.user = { ...state.user, mustChangePassword: false };
        ctx.close();
        showShell();
      } else {
        ctx.close();
      }
    } catch (e) {
      fail(e.message);
    } finally {
      saving = false;
    }
  };
  for (const f of [cur, next, again]) f.input.addEventListener('keydown', (e) => { if (e.key === 'Enter') save(); });

  el.append(
    h('div.sheet-head',
      forced ? null : iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }),
      h('h1', forced ? s.mustChangePasswordTitle : s.changePassword),
      forced ? button(s.signOut, { kind: 'text', icon: 'logout_rounded', onClick: () => { ctx.close(); signOut(); } }) : null),
    h('div.settings-page',
      forced ? h('div.app-alert.alert-surgery', icon('shield_outlined', 20), h('div.app-alert-text', h('span.strong', s.mustChangePasswordBody))) : null,
      sectionCard({ title: s.changePassword, icon: 'lock_reset_rounded', children: h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } }, cur, next, again, err, button(s.changePassword, { onClick: save })) })));
  setTimeout(() => cur.input.focus(), 0);
}
