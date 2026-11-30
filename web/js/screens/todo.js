// A page that is not in the HTML program yet.
import { h, icon, button } from '../ui.js';
import { isArabic } from '../i18n.js';

export function render(el, ctx) {
  const ar = isArabic();
  el.append(h('div.empty', { style: { minHeight: '60vh' } },
    h('div.empty-icon', icon('construction_rounded', 34)),
    h('div.empty-title', ar ? 'هذه الصفحة قيد البناء في نسخة المتصفح' : 'This page is still being built in the browser version'),
    h('div.empty-hint', ar ? 'هذه الصفحة غير متوفرة بعد. راجع مدير النظام.' : 'This page is not available yet. Ask the system administrator.'),
    ctx.close ? button(ar ? 'رجوع' : 'Back', { kind: 'outlined', icon: 'arrow_back_rounded', onClick: () => ctx.close() }) : null));
}
