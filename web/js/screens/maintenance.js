// 1.38.0: Admin tools → Maintenance. Only the maintenance account (the
// first account of a new install) sees this page: the server, the
// database, the folders, the server log, a database check, and handing
// the maintenance account to another Admin. The other Admins cannot see
// or change the maintenance account.
import { api } from '../api.js';
import { isArabic, fmtDateTime } from '../i18n.js';
import { h, put, button, toast, spinner, badge, confirmDialog, select } from '../ui.js';
import { state } from '../state.js';
import { adminPage } from './admin.js';

const tr = (en, ar) => (isArabic() ? ar : en);
const mb = (b) => `${(b / (1024 * 1024)).toFixed(1)} MB`;

const box = (title, sub, ...children) => h('div.card', { style: { padding: '18px', marginBottom: '14px' } },
  h('b', { style: { fontSize: '16px', display: 'block', marginBottom: sub ? '4px' : '12px' } }, title),
  sub ? h('div.muted', { style: { fontSize: '13px', marginBottom: '12px', lineHeight: 1.6 } }, sub) : null,
  ...children);
const row = (...c) => h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } }, ...c);
const facts = (pairs) => h('div', { style: { display: 'grid', gridTemplateColumns: 'minmax(120px, max-content) 1fr', gap: '6px 16px', fontSize: '13.5px' } },
  pairs.flatMap(([k, v]) => [h('span.muted', k), h('span', { dir: 'ltr', style: { wordBreak: 'break-all', textAlign: 'start' } }, v ?? '—')]));

export function render(el, ctx) {
  const body = adminPage(el, ctx, tr('Maintenance', 'الصيانة'), { maxWidth: 900 });
  body.style.padding = '20px 16px 80px';
  const host = h('div');
  body.append(host);

  async function load() {
    put(host, spinner());
    if (!state.user?.maintenance) { put(host, await claimBox()); return; }
    let info;
    try { info = await api.get('/api/maintenance/info'); } catch (e) { put(host, h('div.empty', e.message)); return; }
    put(host, intro(), serverBox(info), dbBox(info), logBox(), await transferBox());
  }

  const intro = () => h('div.card', { style: { padding: '14px 18px', marginBottom: '14px', fontSize: '13.5px', lineHeight: 1.7, background: 'color-mix(in srgb, var(--brand) 6%, transparent)' } },
    tr('This is the maintenance account. It can do everything an Admin can, and the other Admins cannot see it, change its password, disable it or sign it out. What it does is still written to the security log.',
      'هذا حساب الصيانة. يستطيع كل ما يستطيعه المدير، ولا يستطيع المدراء الآخرون رؤيته أو تغيير كلمة مروره أو إيقافه أو إخراجه. ما يفعله يُسجَّل في سجل الأمان مثل الجميع.'));

  const serverBox = (i) => box(tr('Server', 'الخادم'), null, facts([
    [tr('Version', 'الإصدار'), i.server],
    [tr('Running since', 'يعمل منذ'), `${fmtDateTime(i.startedAt)} (${Math.floor(i.uptimeMinutes / 60)}h ${i.uptimeMinutes % 60}m)`],
    [tr('System', 'النظام'), `${i.os} · ${i.osVersion}`],
    [tr('Processors / memory', 'المعالجات / الذاكرة'), `${i.cpus} · ${i.memoryMb} MB`],
    ['Dart / SQLite', `${i.dart} · ${i.sqlite}`],
    [tr('Signed-in devices', 'الأجهزة المتصلة'), `${i.sessions} · ${tr('accounts', 'حسابات')}: ${i.users}`],
    [tr('Database file', 'ملف قاعدة البيانات'), `${i.database} (${mb(i.databaseBytes)}, WAL ${mb(i.walBytes)})`],
    [tr('Data folder', 'مجلد البيانات'), i.dataDir],
    [tr('Backups', 'النسخ الاحتياطية'), `${i.backupDir} · ${i.backups}${i.lastBackup ? ` · ${tr('newest', 'الأحدث')}: ${i.lastBackup}` : ''}`],
    [tr('Log folder', 'مجلد السجلات'), i.logDir],
  ]));

  function dbBox(i) {
    const out = h('div', { style: { marginTop: '10px', fontSize: '13.5px' } });
    const run = (path, done) => async () => {
      put(out, spinner());
      try { put(out, done(await api.post(path, {}))); } catch (e) { put(out, h('span', { style: { color: 'var(--danger)' } }, e.message)); }
    };
    const tables = h('details', { style: { marginTop: '12px', fontSize: '13px' } },
      h('summary', { style: { cursor: 'pointer' } }, tr(`Tables (${i.tables.length})`, `الجداول (${i.tables.length})`)),
      h('div', { style: { columns: '220px', marginTop: '8px' } }, i.tables.map((t) => h('div', { dir: 'ltr' }, `${t.name}: ${t.rows}`))));
    return box(tr('Database', 'قاعدة البيانات'),
      tr('The check only reads. Optimize updates SQLite\'s statistics and folds the WAL file into the database; both are safe while staff are working.',
        'الفحص للقراءة فقط. «تحسين» يحدّث إحصاءات SQLite ويدمج ملف WAL في قاعدة البيانات؛ كلاهما آمن أثناء عمل الموظفين.'),
      row(
        button(tr('Check the database', 'فحص قاعدة البيانات'), { icon: 'fact_check_outlined', onClick: run('/api/maintenance/check', (r) => h('div', badge(r.ok ? tr('Healthy', 'سليمة') : tr('Problems found', 'توجد مشاكل'), r.ok ? 'success' : 'danger'), ' ',
          `${r.ms} ms`, r.foreignKeyProblems ? ` · ${tr('broken links', 'روابط مكسورة')}: ${r.foreignKeyProblems}` : '', r.ok ? null : h('pre', { dir: 'ltr', style: { whiteSpace: 'pre-wrap', fontSize: '12px' } }, r.result.join('\n')))) }),
        button(tr('Optimize', 'تحسين'), { kind: 'outlined', icon: 'auto_fix_high_rounded', onClick: run('/api/maintenance/optimize', (r) => h('div', badge(tr('Done', 'تم'), 'success'), ` ${r.ms} ms`)) })),
      out, tables);
  }

  function logBox() {
    const pre = h('pre', { dir: 'ltr', style: { maxHeight: '420px', overflow: 'auto', fontSize: '12px', lineHeight: 1.5, background: 'var(--surface-2, rgba(0,0,0,.04))', padding: '10px', borderRadius: '8px', whiteSpace: 'pre-wrap', margin: 0 } }, '…');
    let lines = 300;
    const sel = select(tr('Lines', 'عدد الأسطر'), [[300, '300'], [1000, '1000'], [2000, '2000']], { value: lines, onChange: (v) => { lines = Number(v); show(); } });
    async function show() {
      pre.textContent = '…';
      try {
        const r = await api.get(`/api/maintenance/log?lines=${lines}`);
        pre.textContent = r.lines.length ? r.lines.join('\n') : tr('No server log here (the server writes only to its window).', 'لا يوجد سجل خادم هنا (الخادم يكتب في نافذته فقط).');
        pre.scrollTop = pre.scrollHeight;
      } catch (e) { pre.textContent = e.message; }
    }
    show();
    return box(tr('Server log', 'سجل الخادم'), tr('The newest lines of server.log. Passwords and tokens are never written to it.', 'أحدث أسطر server.log. لا تُكتب فيه كلمات المرور ولا رموز الدخول.'),
      row(sel, button(tr('Refresh', 'تحديث'), { kind: 'text', icon: 'refresh_rounded', onClick: show })), h('div', { style: { height: '10px' } }), pre);
  }

  async function transferBox() {
    let admins = [];
    try { admins = (await api.get('/api/users')).filter((u) => u.role === 'Admin' && u.id !== state.user.id); } catch { /* shown empty */ }
    if (!admins.length) {
      return box(tr('Hand over the maintenance account', 'تسليم حساب الصيانة'), tr('To hand it to another person, first create an Admin account for them in Users.', 'لتسليمه لشخص آخر، أنشئ له أولاً حساب مدير من «المستخدمون».'));
    }
    let to = admins[0].id;
    const sel = select(tr('Admin account', 'حساب المدير'), admins.map((u) => [u.id, u.username]), { value: to, onChange: (v) => { to = Number(v); } });
    return box(tr('Hand over the maintenance account', 'تسليم حساب الصيانة'),
      tr('The chosen Admin becomes the maintenance account; this account becomes an ordinary Admin that the others can see.', 'يصبح المدير المختار حساب الصيانة، ويصبح هذا الحساب مديراً عادياً يراه الآخرون.'),
      row(sel, button(tr('Hand over', 'تسليم'), { kind: 'outlined', icon: 'swap_horiz_rounded', onClick: async () => {
        const name = admins.find((u) => u.id === to)?.username;
        if (!await confirmDialog(tr(`Hand the maintenance account to ${name}?`, `تسليم حساب الصيانة إلى ${name}؟`), tr('Only that account can hand it back.', 'لا يستطيع إعادته إلا ذلك الحساب.'), { danger: true })) return;
        try { await api.post('/api/maintenance/transfer', { userId: to }); state.user = { ...state.user, maintenance: false }; toast(tr('Handed over', 'تم التسليم'), 'success'); ctx.close(); } catch (e) { toast(e.message, 'error'); }
      } })));
  }

  async function claimBox() {
    let st;
    try { st = await api.get('/api/maintenance/status'); } catch (e) { return h('div.empty', e.message); }
    if (st.exists) {
      return box(tr('Maintenance', 'الصيانة'), tr('This page is for the maintenance account only.', 'هذه الصفحة لحساب الصيانة فقط.'));
    }
    return box(tr('No maintenance account yet', 'لا يوجد حساب صيانة بعد'),
      tr('This database was made before the maintenance account existed. Make YOUR account the maintenance account: the other Admins will no longer see it or be able to change it. Do this only on the IT person\'s account.',
        'أُنشئت قاعدة البيانات هذه قبل وجود حساب الصيانة. اجعل حسابك أنت حساب الصيانة: لن يراه المدراء الآخرون ولن يستطيعوا تغييره. افعل ذلك فقط بحساب مسؤول التقنية.'),
      button(tr('Make my account the maintenance account', 'اجعل حسابي حساب الصيانة'), { icon: 'construction_rounded', onClick: async () => {
        if (!await confirmDialog(tr('Make this the maintenance account?', 'جعل هذا الحساب حساب الصيانة؟'), state.user?.username || '')) return;
        try { await api.post('/api/maintenance/claim', {}); state.user = { ...state.user, maintenance: true }; state.maintenanceFree = false; toast(tr('Done', 'تم'), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
      } }));
  }

  load();
}
