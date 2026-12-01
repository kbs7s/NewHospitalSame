// Instant Command Palette (Ctrl+K / Cmd+K): searches patients, accessible
// hospital departments & screens, and quick workstation actions.
import { api } from './api.js';
import { s, isArabic } from './i18n.js';
import { h, icon } from './ui.js';
import { state, themeMode } from './state.js';
import { patientStatus, roomText } from './patient_status.js';

const tr = (en, ar) => (isArabic() ? ar : en);

export function openCommandPalette({
  groups = [],
  tabs = [],
  selectTab,
  selectGroup,
  openScreen,
  onToggleTheme,
  onToggleLang,
  onSignOut,
}) {
  // Prevent duplicates.
  if (document.querySelector('.cmd-back')) return;

  const prev = document.activeElement;
  let query = '';
  let patients = [];
  let searching = false;
  let activeIndex = 0;
  let debounce = null;
  let reqId = 0;

  const canSearchPatients = state.user && !['Writer', 'Theatre', 'Pharmacist'].includes(state.user.role);
  const canAddPatient = state.user && ['Reception', 'Admin'].includes(state.user.role) && !state.user.preview;

  const input = h('input.cmd-input', {
    type: 'text',
    placeholder: tr('Search patients, departments, or actions…', 'ابحث عن مريض أو قسم أو إجراء سريع...'),
    autocomplete: 'off',
  });
  const listEl = h('div.cmd-list');
  const box = h('div.cmd-box', { role: 'dialog', 'aria-modal': 'true', 'aria-label': tr('Command palette', 'البحث والأوامر السريعة') },
    h('div.cmd-input-row',
      icon('search_rounded', 21),
      input,
      h('span.cmd-kbd', 'ESC')),
    listEl,
    h('div.cmd-foot',
      h('span', h('span.cmd-kbd', '↑↓'), ' ', tr('Navigate', 'تنقل'), '  ·  ', h('span.cmd-kbd', '↵'), ' ', tr('Open', 'فتح')),
      h('span', state.user ? `${state.user.username} · ${s.roleLabel(state.user.role)}` : '')));

  const back = h('div.cmd-back', box);

  const close = () => {
    clearTimeout(debounce);
    back.remove();
    document.removeEventListener('keydown', onKey, true);
    if (prev && prev.focus) prev.focus();
  };

  back.addEventListener('mousedown', (e) => { if (e.target === back) close(); });

  function buildItems() {
    const q = query.trim().toLowerCase();
    const sections = [];

    // 1. Live patient matches
    if (canSearchPatients && q.length >= 1) {
      const pItems = patients.map((p) => {
        const st = patientStatus(p);
        return {
          ic: 'person_outline_rounded',
          title: p.pName || s.unnamedPatient,
          sub: [p.pid, p.doctorName ? s.drName(p.doctorName) : null, roomText(p)].filter(Boolean).join(' · '),
          meta: st.label,
          run: () => openScreen('patient', { pid: p.pid }),
        };
      });
      if (searching && !pItems.length) {
        sections.push({ title: tr('Patients', 'المرضى'), loading: true, items: [] });
      } else if (pItems.length) {
        sections.push({ title: tr('Patients', 'المرضى'), items: pItems });
      }
    }

    // 2. Quick Actions
    const actions = [
      canAddPatient ? {
        ic: 'person_add_alt_1_rounded',
        title: s.newPatient,
        sub: tr('Register a new patient admission', 'تسجيل دخول مريض جديد'),
        meta: 'F2',
        keywords: 'new patient register admit تسجيل مريض جديد',
        run: () => openScreen('patient-form'),
      } : null,
      canSearchPatients ? {
        ic: 'manage_search_rounded',
        title: tr('Full patient search', 'البحث الشامل عن المرضى'),
        sub: tr('Search by phone, doctor, or file ID', 'البحث برقم الهاتف أو الطبيب أو رقم الملف'),
        keywords: 'search patient find بحث مريض',
        run: () => openScreen(state.user?.role === 'Insurance' ? 'ins-search' : 'search'),
      } : null,
      {
        ic: themeMode() === 'dark' ? 'light_mode_rounded' : 'dark_mode_rounded',
        title: themeMode() === 'dark' ? tr('Switch to Light Mode', 'التبديل للوضع الفاتح') : tr('Switch to Dark Mode', 'التبديل للوضع الداكن'),
        sub: tr('Toggle clinical display theme', 'تغيير مظهر الشاشة'),
        keywords: 'theme dark light mode مظهر داكن فاتح',
        run: () => onToggleTheme?.(),
      },
      {
        ic: 'translate_rounded',
        title: isArabic() ? 'Switch language to English' : 'تغيير اللغة إلى العربية',
        sub: tr('Instant bilingual interface switch', 'تبديل فوري للغة الواجهة'),
        keywords: 'language english arabic لغة عربي انكليزي',
        run: () => onToggleLang?.(),
      },
      {
        ic: 'tune_rounded',
        title: s.settings,
        sub: tr('Appearance, language & server connection', 'المظهر واللغة وإعدادات الخادم'),
        keywords: 'settings preferences اعدادات',
        run: () => openScreen('settings'),
      },
      {
        ic: 'logout_rounded',
        title: s.signOut,
        sub: tr('End current workstation session', 'إنهاء الجلسة الحالية'),
        keywords: 'logout sign out exit تسجيل خروج',
        run: () => onSignOut?.(),
      },
    ].filter(Boolean);

    const matchedActions = q
      ? actions.filter((a) => `${a.title} ${a.sub} ${a.keywords || ''}`.toLowerCase().includes(q))
      : actions.slice(0, 4);

    if (matchedActions.length) {
      sections.push({ title: tr('Quick actions', 'إجراءات سريعة'), items: matchedActions });
    }

    // 3. Accessible Departments & Screens
    const navItems = [];
    for (const g of groups) {
      for (const t of g.tabs) {
        const idx = tabs.indexOf(t);
        const label = t.title || t.label;
        const text = `${g.title} ${label} ${t.label || ''}`.toLowerCase();
        if (!q || text.includes(q)) {
          navItems.push({
            ic: t.icon || g.icon || 'chevron_right_rounded',
            title: label,
            sub: g.title !== label ? g.title : tr('Department workspace', 'قسم عمل'),
            run: () => {
              if (t.push) openScreen(t.screen, t.params);
              else if (idx >= 0) selectTab(idx);
              else selectGroup(g.id);
            },
          });
        }
      }
    }
    if (navItems.length) {
      sections.push({ title: tr('Departments & screens', 'الأقسام والشاشات'), items: navItems.slice(0, q ? 12 : 8) });
    }

    return sections;
  }

  let flatItems = [];

  function draw() {
    const sections = buildItems();
    flatItems = sections.flatMap((sec) => sec.items);
    if (activeIndex >= flatItems.length) activeIndex = Math.max(0, flatItems.length - 1);

    let cursor = 0;
    const nodes = [];
    for (const sec of sections) {
      nodes.push(h('div.cmd-section', sec.title));
      if (sec.loading) {
        nodes.push(h('div.muted', { style: { padding: '8px 12px', fontSize: '12.5px' } }, tr('Searching patients…', 'جارٍ البحث عن المرضى...')));
      }
      for (const it of sec.items) {
        const idx = cursor++;
        const btn = h(`button.cmd-item${idx === activeIndex ? '.active' : ''}`, {
          type: 'button',
          onmouseenter: () => { activeIndex = idx; updateActive(); },
          onclick: () => { close(); it.run(); },
        },
        h('span.cmd-item-ic', icon(it.ic, 18)),
        h('span.cmd-item-text',
          h('div.cmd-item-title', it.title),
          it.sub ? h('div.cmd-item-sub', it.sub) : null),
        it.meta ? h('span.cmd-item-meta', it.meta) : null);
        btn.dataset.cmdIdx = String(idx);
        nodes.push(btn);
      }
    }

    if (!nodes.length) {
      nodes.push(h('div.empty', { style: { padding: '32px 16px' } },
        icon('search_off_rounded', 28, 'var(--text-faint)'),
        h('div.muted', tr('No matching patients, screens, or actions', 'لا توجد نتائج مطابقة'))));
    }
    listEl.replaceChildren(...nodes);
  }

  function updateActive() {
    listEl.querySelectorAll('.cmd-item').forEach((el) => {
      const on = Number(el.dataset.cmdIdx) === activeIndex;
      el.classList.toggle('active', on);
      if (on) el.scrollIntoView({ block: 'nearest' });
    });
  }

  function onKey(e) {
    if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(); return; }
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      if (flatItems.length) { activeIndex = (activeIndex + 1) % flatItems.length; updateActive(); }
      return;
    }
    if (e.key === 'ArrowUp') {
      e.preventDefault();
      if (flatItems.length) { activeIndex = (activeIndex - 1 + flatItems.length) % flatItems.length; updateActive(); }
      return;
    }
    if (e.key === 'Enter') {
      const chosen = flatItems[activeIndex];
      if (chosen) { e.preventDefault(); close(); chosen.run(); }
    }
  }

  input.addEventListener('input', () => {
    query = input.value;
    activeIndex = 0;
    clearTimeout(debounce);
    const q = query.trim();
    if (canSearchPatients && q.length >= 1) {
      searching = true;
      draw();
      const id = ++reqId;
      debounce = setTimeout(async () => {
        try {
          const res = await api.page('/api/patients/search', { q, stay: 'all' }, 0, 6);
          if (id !== reqId) return;
          patients = res.items || [];
        } catch {
          if (id !== reqId) return;
          patients = [];
        }
        searching = false;
        draw();
      }, 180);
    } else {
      patients = [];
      searching = false;
      draw();
    }
  });

  document.addEventListener('keydown', onKey, true);
  document.body.append(back);
  draw();
  setTimeout(() => input.focus(), 0);
}
