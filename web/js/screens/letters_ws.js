// The letters workspace, laid out as the HTML letters program ("نظام الكتب
// والمراسلات الرسمية"): one page with five tabs — the dashboard, writing a
// letter (form + live A4 preview), the full A4 preview with zoom, the
// archive with filters, and the settings & templates. Everything is kept
// on the server, as in the rest of Patient Flow.
import { api } from '../api.js';
import { s, isArabic } from '../i18n.js';
import { h, put, icon, button, iconButton, toast, spinner, emptyState, confirmDialog, dialog } from '../ui.js';
import { askReason } from '../kit.js';
import { fmtDateTime } from '../i18n.js';
import { state } from '../state.js';
import { appAlert } from '../dash.js';
import { downloadCsv } from '../csv.js';
import { printPages, PAPER, page as printPage } from '../print/engine.js';
import { letterPreviewPage, printLetter } from '../print/letter.js';
import {
  LETTER_TYPES, typeIcon, canEditLetter, letterTone, letterStatusText, printedDate, loadLetterSettings, printChoices,
} from '../letters.js';
import { outgoingPage, templateFields, templateUsesSex } from './letters.js';

const tr = (en, ar) => (isArabic() ? ar : en);
const pad2 = (n) => String(n).padStart(2, '0');
const ymd = (d) => `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
const dmy = (d) => `${pad2(d.getDate())}/${pad2(d.getMonth() + 1)}/${d.getFullYear()}`;
const num = (v) => Math.round(Number(v) || 0);
// The colour of each letter type, as the HTML program's cards.
const TYPE_TONE = { free: 'sky', confirmation: 'amber', medical_report: 'emerald', sick_leave: 'purple', birth: 'rose' };

const TABS = [
  ['dash', () => tr('Dashboard', 'لوحة التحكم'), 'space_dashboard_outlined'],
  ['editor', () => tr('Write a letter', 'تحرير كتاب رسمي'), 'edit_note_outlined'],
  ['preview', () => tr('A4 preview & print', 'معاينة وطباعة A4'), 'picture_as_pdf_outlined'],
  ['archive', () => tr('Archive', 'الأرشيف الصادر'), 'folder_open_outlined'],
  ['settings', () => tr('Settings & templates', 'الإعدادات والقوالب'), 'tune_rounded'],
];

export function render(el, ctx) {
  // (ctx.params.tab is the shell's own tab object: the workspace's page is wsTab.)
  let tab = TABS.some(([k]) => k === ctx.params?.wsTab) ? ctx.params.wsTab : 'dash';
  let stats = null;
  let next = null;
  let archiveTotal = null;
  // The editor (kept while switching tabs) and what the preview shows.
  let editor = null;          // { host, api, cleanup }
  let previewLetter = null;   // an archived letter opened in the preview
  let settingsSection = 'general';

  const band = h('div.band.inner-band');
  const body = h('div.ltr-ws');
  el.append(band, body);

  const refreshCounts = async () => {
    const quiet = (p) => p.catch(() => null);
    const [a, b, c] = await Promise.all([quiet(api.get('/api/letters/stats')), quiet(api.get('/api/letters/next-number')), quiet(api.get('/api/letters', { direction: 'outgoing', page: '1', pageSize: '1' }))]);
    stats = a; next = b?.next ?? null; archiveTotal = c?.total ?? archiveTotal
    drawBand();
  };

  function drawBand() {
    put(band, h('div.band-tabs', TABS.map(([key, label, ic]) => h(`button.band-tab${tab === key ? '.on' : ''}`, { type: 'button', onclick: () => go(key) },
      icon(ic), h('span', label()), key === 'archive' && archiveTotal != null ? h('span.count', archiveTotal) : null))));
  }
  function go(key, opts = {}) {
    tab = key;
    if (key === 'preview' && !opts.keepLetter) previewLetter = opts.letter || null;
    drawBand();
    draw();
  }

  // ---------------------------------------------------------------- editor
  function newEditor(params = {}) {
    if (editor?.cleanup) try { editor.cleanup(); } catch { /* ignore */ }
    const host = h('div');
    const holder = { host, api: null, cleanup: null };
    const ectx = {
      params, name: 'letter-out', openScreen: ctx.openScreen,
      close: () => {},
      embed: {
        register: (x) => { holder.api = x; },
        openPreview: () => go('preview'),
        reset: (type) => { newEditor({ initialType: type }); draw(); },
        saved: (letter) => {
          refreshCounts();
          newEditor({ initialType: letter.letterType });
          if (tab === 'editor') draw();
          toast(tr(`Letter ${letter.number || ''} saved in the archive`, `حُفظ الكتاب ${letter.number || ''} في الأرشيف`), 'success');
        },
      },
    };
    holder.cleanup = outgoingPage(host, ectx) || null;
    editor = holder;
  }
  function openEditor(params) { newEditor(params); go('editor'); }

  async function editLetter(l) {
    try { const full = await api.get(`/api/letters/${l.id}`); openEditor({ existing: full }); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); }
  }
  async function copyLetter(l) {
    try { const full = await api.get(`/api/letters/${l.id}`); openEditor({ copyOf: full }); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); }
  }
  const openLetter = (l) => ctx.openScreen('letter', { id: l.id, onClose: () => { refreshCounts(); if (tab === 'archive' || tab === 'dash') draw(); } });
  async function printArchived(l) {
    try {
      const [full, st] = await Promise.all([api.get(`/api/letters/${l.id}`), loadLetterSettings()]);
      printLetter(full, st, printChoices);
      api.post(`/api/letters/${l.id}/printed`, {}).catch(() => {});
    } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }
  async function previewArchived(l) {
    try { previewLetter = await api.get(`/api/letters/${l.id}`); go('preview', { keepLetter: true }); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); }
  }

  // ---------------------------------------------------------------- dashboard
  function dashboard() {
    const wrap = h('div.ltr-page');
    const recentHost = h('div', spinner());
    const typeCount = (t) => num(stats?.byType?.[t]);
    const kpis = [
      ['note_add_outlined', 'sky', tr("Today's letters", 'كتب اليوم الصادرة'), stats ? num(stats.today) : '—', tr('Today', 'حركة اليوم'), 'success'],
      ['event_available_outlined', 'emerald', tr('This month', 'الصادر هذا الشهر'), stats ? num(stats.month) : '—',
        stats?.lastMonth != null ? `${num(stats.month) - num(stats.lastMonth) >= 0 ? '▲ +' : '▼ '}${num(stats.month) - num(stats.lastMonth)} ${tr('vs last month', 'عن الشهر السابق')}` : tr('This month', 'الشهر الحالي'), 'muted'],
      ['inventory_2_outlined', 'purple', tr('Whole archive', 'إجمالي الأرشيف العام'), stats ? num(stats.all) : '—', tr('Saved letters', 'سجلات مؤرشفة'), 'muted'],
      ['verified_outlined', 'amber', tr('Reports & confirmations', 'التقارير وصحة الصدور'), stats ? typeCount('medical_report') + typeCount('confirmation') : '—', tr('Medical letters', 'معاملات طبية'), 'brand'],
    ];
    const unanswered = num(stats?.unanswered);
    const drafts = num(stats?.drafts);
    put(wrap,
      h('div.card.ltr-status',
        h('div.ltr-status-side',
          h('span.ltr-live-pill', h('i'), tr('Archive connected to the server', 'نظام الأرشفة متصل بالخادم')),
          h('span.muted', tr('Writer on duty: ', 'الموظف المناوب: '), h('b', state.user?.username || ''))),
        h('div.ltr-status-side',
          next != null ? h('span.ltr-next', tr('Next number:', 'العدد التتابعي القادم:'), h('b', `#${next}`)) : null,
          button(tr('New letter', 'كتاب جديد'), { icon: 'add_rounded', onClick: () => openEditor({ initialType: 'free' }) }))),
      h('div.ltr-kpis', kpis.map(([ic, tone, label, value, sub, subTone]) => h('div.card.ltr-kpi',
        h('div', h('div.ltr-kpi-label', label), h('div.ltr-kpi-value', String(value)), h(`div.ltr-kpi-sub.${subTone}`, sub)),
        h(`span.ltr-kpi-icon.tone-${tone}`, icon(ic, 24))))),
      unanswered > 0 ? appAlert({ kind: 'warning', icon: 'mark_email_unread_outlined', text: s.dashUnanswered(unanswered), action: s.unansweredLetters, onAction: () => ctx.openScreen('letters', { view: 'unanswered', onClose: refreshCounts }) }) : null,
      drafts > 0 ? appAlert({ kind: 'info', icon: 'drafts_outlined', text: s.dashDrafts(drafts), action: s.draftLetters, onAction: () => { archiveFilter.view = 'drafts'; go('archive'); } }) : null,
      h('div.card.ltr-quick',
        h('div.ltr-card-head', h('b', icon('bolt_rounded', 18, 'var(--warning)'), tr('Write a letter from a model', 'إنشاء كتاب رسمي فوري حسب النموذج')), h('span.muted', tr('Pick the kind of letter to start writing', 'اختر نوع النموذج لبدء التحرير مباشرة وتوليد الصياغة الرسمية'))),
        h('div.ltr-type-grid',
          LETTER_TYPES.map((t) => h('button.ltr-type-card', { type: 'button', onclick: () => openEditor({ initialType: t }) },
            h(`span.ltr-type-icon.tone-${TYPE_TONE[t]}`, icon(typeIcon(t), 20)),
            h('span', h('b', s.letterTypeLabel(t)), h('span.muted', tr(`${typeCount(t)} saved`, `${typeCount(t)} كتاب مسجل`))))),
          h('button.ltr-type-card', { type: 'button', onclick: () => ctx.openScreen('letter-in', { onClose: refreshCounts }) },
            h('span.ltr-type-icon.tone-indigo', icon('move_to_inbox_outlined', 20)),
            h('span', h('b', s.registerIncoming), h('span.muted', tr('Letters received', 'الكتب الواردة')))),
          h('button.ltr-type-card.dashed', { type: 'button', onclick: () => { settingsSection = 'templates'; go('settings'); } },
            h('span.ltr-type-icon', icon('add_rounded', 20)),
            h('span', h('b', tr('New template', 'نموذج جديد')), h('span.muted', tr('Your own letter with fields', 'نوع وثيقة مخصص بحقوله'))))),
      ),
      h('div.card.ltr-table-card',
        h('div.ltr-card-head', h('b', icon('history_rounded', 18, 'var(--brand)'), tr('Latest letters', 'أحدث الكتب الصادرة والمؤرشفة مؤخراً')),
          button(tr('Whole archive', 'عرض كل الأرشيف'), { kind: 'text', small: true, icon: 'arrow_back_rounded', onClick: () => go('archive') })),
        recentHost));
    api.get('/api/letters', { direction: 'outgoing', page: '1', pageSize: '8' })
      .then((d) => put(recentHost, letterTable(d.items || [], { empty: tr('No letters yet — start with a button above', 'لا توجد كتب محررة بعد — ابدأ بكتابة أول كتاب رسمي من الأزرار أعلاه') })))
      .catch((e) => put(recentHost, h('div.empty', s.couldNotLoad(e.message))));
    return wrap;
  }

  /** The archive table (also on the dashboard): number, date, kind, patient/subject, to, writer, actions. */
  // v4: an issued letter is never deleted. It is cancelled with a reason
  // (it keeps its number and stays in the archive, struck through) and
  // can be restored; each letter's history shows what every edit changed.
  async function cancelLetter(l, reload) {
    const why = await askReason({ title: tr(`Cancel letter ${l.number || ''}`, `إلغاء الكتاب ${l.number || ''}`), action: tr('Cancel the letter', 'إلغاء الكتاب') });
    if (!why) return;
    try { await api.post(`/api/letters/${l.id}/cancel`, { reason: why }); toast(tr('Cancelled: it stays in the archive with its number', 'أُلغي الكتاب، ويبقى في الأرشيف برقمه'), 'success'); refreshCounts(); reload?.(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }
  async function restoreLetter(l, reload) {
    if (!(await confirmDialog(tr('Restore the letter?', 'استرجاع الكتاب؟'), tr(`Letter ${l.number} is issued again with the same number.`, `يعود الكتاب ${l.number} سارياً بالرقم نفسه.`), { ok: tr('Restore', 'استرجاع') }))) return;
    try { await api.post(`/api/letters/${l.id}/restore`, {}); toast(tr('Restored', 'تم استرجاع الكتاب'), 'success'); refreshCounts(); reload?.(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  }
  // The fields an edit can change (the server keeps the old values by column).
  const FIELD_LABELS = {
    subject: () => tr('Subject', 'الموضوع'), body: () => tr('Text', 'النص'), correspondent: () => tr('Sent to', 'الجهة'),
    their_reference: () => tr('Their reference', 'مرجعهم'), letter_date: () => tr('Date', 'التاريخ'), pid: () => tr('File no.', 'رقم الملف'),
    patient_name: () => tr('Patient', 'اسم المريض'), signatory_name: () => tr('Signed by', 'الموقِّع'), signatory_title: () => tr('Signatory title', 'صفة الموقِّع'),
    notes: () => tr('Notes', 'الملاحظات'), language: () => tr('Language', 'اللغة'), letter_type: () => tr('Kind', 'النوع'), reply_to_id: () => tr('Reply to', 'رداً على'),
  };
  const COLUMN_KEY = { their_reference: 'theirReference', letter_date: 'letterDate', patient_name: 'patientName', signatory_name: 'signatoryName', signatory_title: 'signatoryTitle', letter_type: 'letterType', reply_to_id: 'replyToId' };
  const asFields = (v) => { if (v && typeof v === 'object') return v; try { return JSON.parse(v || '{}') || {}; } catch { return {}; } };
  const shown = (v) => (v == null ? '' : String(v));

  /** v4's history: each step with who and when, and for an edit the table of field, old value, new value. */
  async function letterHistory(l) {
    let full;
    try { full = await api.get(`/api/letters/${l.id}`); } catch (e) { return toast(s.couldNotLoad(e.message), 'error'); }
    // Oldest first: the new value of a field is the old value of the next edit that changed it, else today's value.
    const versions = [...(full.versions || [])].reverse();
    const current = (col) => (col === 'fields' ? asFields(full.fields) : full[COLUMN_KEY[col] || col]);
    const changesOf = (i) => {
      const out = [];
      for (const [col, old] of Object.entries(versions[i].oldValues || {})) {
        const later = versions.slice(i + 1).find((v) => col in (v.oldValues || {}));
        const now = later ? later.oldValues[col] : current(col);
        if (col === 'fields') {
          const a = asFields(old); const b = asFields(now);
          for (const k of new Set([...Object.keys(a), ...Object.keys(b)])) if (shown(a[k]) !== shown(b[k])) out.push([k, shown(a[k]), shown(b[k])]);
        } else out.push([FIELD_LABELS[col]?.() || col, shown(old), shown(now)]);
      }
      return out;
    };
    const used = new Set();
    const versionFor = (x) => versions.findIndex((v, i) => !used.has(i) && v.editedBy === x.username && v.editedAt === x.timestamp);
    const COLOR = { created: '#059669', registered: '#059669', issued: '#0284C7', edited: '#0284C7', cancelled: '#E11D48', restored: '#7C3AED', printed: '#64748B', answered: '#059669' };
    const cell = (v, cls) => h(`td.${cls}`, v ? (v.length > 400 ? h('details', h('summary', `${v.slice(0, 160)}…`), v) : v) : h('span.muted', tr('— empty —', '— فارغ —')));
    const steps = (full.history || []).map((x) => {
      let table = null;
      if (x.action === 'edited') {
        const i = versionFor(x);
        if (i >= 0) {
          used.add(i);
          const rows = changesOf(i);
          if (rows.length) table = h('table.ltr-chg', h('thead', h('tr', h('th', tr('Field', 'الحقل')), h('th', tr('Before', 'القيمة السابقة')), h('th', tr('After', 'القيمة الجديدة')))),
            h('tbody', rows.map(([f, a, b]) => h('tr', h('th', f), cell(a, 'from'), cell(b, 'to')))));
        }
      }
      return h('div.ltr-tl-item', { style: { '--dot': COLOR[x.action] || '#94A3B8' } },
        h('div.ltr-tl-head', h('b', s.letterAction(x.action)), h('span.muted', ` — ${fmtDateTime(x.timestamp)}${x.username ? ` — ${tr('by', 'بواسطة')}: ${x.username}` : ''}`)),
        x.note && x.action !== 'edited' ? h('div.ltr-tl-note', x.note) : null, table);
    });
    await dialog({
      title: tr(`History of letter ${full.number || ''}`, `سجل الكتاب ${full.number || ''}`),
      content: () => h('div', { style: { width: '720px', maxWidth: '100%' } },
        full.status === 'cancelled' ? h('div', h('span.ltr-cancel-badge', icon('block_rounded', 12), tr('Cancelled', 'ملغى')), h('span.muted', ` ${full.cancelReason || ''}`)) : null,
        h('div.muted', { style: { fontSize: '12px', margin: '4px 0 12px' } }, [full.subject, full.correspondent].filter(Boolean).join(' — ')),
        steps.length ? h('div.ltr-tl', steps) : h('div.muted', tr('No history yet', 'لا يوجد سجل بعد'))),
      actions: (close) => [button(s.closePane || tr('Close', 'إغلاق'), { onClick: () => close() })],
    });
  }

  function letterTable(items, { empty, reload } = {}) {
    if (!items.length) return h('div.ltr-empty', empty || tr('No letters match the search', 'لا توجد سجلات مطابقة لمعايير البحث'));
    return h('div.ltr-table-wrap', h('table.ltr-table',
      h('thead', h('tr', [tr('Number', 'رقم العدد'), tr('Date', 'التاريخ'), tr('Kind', 'نوع المعاملة'), tr('Patient / subject', 'المريض / الموضوع'), tr('Sent to', 'الجهة المرسل إليها'), tr('Writer', 'الموظف الكاتب'), tr('Actions', 'الإجراءات')].map((x) => h('th', x)))),
      h('tbody', items.map((l) => {
        const d = printedDate(l);
        const tone = letterTone(l);
        const off = l.status === 'cancelled';
        return h(`tr${off ? '.ltr-row-cancelled' : ''}`, { title: off ? tr(`Cancelled ${fmtDateTime(l.cancelledAt)} — reason: ${l.cancelReason || ''}`, `ملغى بتاريخ ${fmtDateTime(l.cancelledAt)} — السبب: ${l.cancelReason || ''}`) : null },
          h('td', h('b.ltr-no', { dir: 'ltr' }, l.number || '—'),
            off ? h('div', h('span.ltr-cancel-badge', icon('block_rounded', 12), tr('Cancelled', 'ملغى'))) : l.status !== 'issued' || l.direction === 'incoming' ? h('div', h(`span.badge.tone-${tone}`, { style: { fontSize: '10.5px' } }, letterStatusText(l))) : null),
          h('td', { dir: 'ltr' }, dmy(d)),
          h('td', h(`span.ltr-type-tag.tone-${TYPE_TONE[l.letterType] || 'sky'}`, icon(l.direction === 'incoming' ? 'move_to_inbox_outlined' : typeIcon(l.letterType), 14), l.direction === 'incoming' ? s.registerIncoming : s.letterTypeLabel(l.letterType))),
          h('td', h('b', l.patientName || l.subject || '—'), l.patientName && l.subject ? h('div.muted', { style: { fontSize: '12px' } }, l.subject) : null),
          h('td', l.correspondent || '—'),
          h('td.muted', l.writerName || l.createdBy || ''),
          h('td.ltr-actions',
            iconButton('visibility_outlined', { title: tr('Open', 'فتح'), onClick: () => openLetter(l) }),
            l.direction !== 'incoming' ? iconButton('picture_as_pdf_outlined', { title: tr('A4 preview', 'معاينة A4'), onClick: () => previewArchived(l) }) : null,
            l.direction !== 'incoming' && l.status === 'issued' ? iconButton('print_outlined', { title: tr('Print', 'طباعة'), onClick: () => printArchived(l) }) : null,
            canEditLetter(l) ? iconButton('edit_outlined', { title: tr('Edit', 'تعديل'), onClick: () => editLetter(l) }) : null,
            l.direction !== 'incoming' ? iconButton('content_copy_rounded', { title: tr('Copy as a new letter', 'نسخ ككتاب جديد'), onClick: () => copyLetter(l) }) : null,
            iconButton('history_rounded', { title: tr('History of changes', 'سجل التعديلات'), onClick: () => letterHistory(l) }),
            l.status === 'issued' ? iconButton('block_rounded', { title: tr('Cancel the letter (it stays in the archive)', 'إلغاء الكتاب (يبقى في الأرشيف)'), onClick: () => cancelLetter(l, reload) }) : null,
            off ? iconButton('settings_backup_restore_rounded', { title: tr('Restore the letter', 'استرجاع الكتاب (إلغاء الإلغاء)'), onClick: () => restoreLetter(l, reload) }) : null));
      }))));
  }

  // ---------------------------------------------------------------- preview
  let zoom = 'fit';
  let showMargins = false;
  function previewTab() {
    const wrap = h('div.ltr-page');
    const fromEditor = !previewLetter;
    const draft = fromEditor ? editor?.api?.draft() : previewLetter;
    if (!draft) return put(wrap, emptyState('picture_as_pdf_outlined', tr('Nothing to preview yet', 'لا يوجد كتاب للمعاينة'), tr('Write a letter, or open one from the archive.', 'اكتب كتاباً أو افتح كتاباً من الأرشيف.')));
    const stage = h('div.ltr-stage');
    const zoomText = h('span.ltr-zoom-val');
    const paint = async () => {
      const st = fromEditor ? editor.api.settings() : await loadLetterSettings();
      const pg = letterPreviewPage(draft, st, { ...printChoices, qr: printChoices.qr ?? st.qrDefault ?? false });
      const inner = h('div.ltr-stage-inner', pg);
      put(stage, inner);
      const fit = () => {
        const pw = pg.offsetWidth || 794;
        const scale = zoom === 'fit' ? Math.min(1, Math.max(0.3, (stage.clientWidth - 48) / pw)) : zoom;
        inner.style.transform = `scale(${scale})`;
        inner.style.height = `${pg.offsetHeight * scale}px`;
        inner.style.width = `${pw * scale}px`;
        zoomText.textContent = `${Math.round(scale * 100)}%`;
      };
      requestAnimationFrame(fit);
      new ResizeObserver(fit).observe(stage);
    };
    const tick = (checked, label, onChange) => { const cb = h('input', { type: 'checkbox' }); cb.checked = checked; cb.onchange = () => onChange(cb.checked); return h('label.check-row', { style: { border: 0, padding: 0 } }, cb, h('span', label)); };
    const setZoom = (z) => { zoom = z; paint(); };
    const curScale = () => parseFloat(zoomText.textContent) / 100 || 1;
    const printNow = async () => {
      if (fromEditor) return editor.api.saveAndPrint();
      const st = await loadLetterSettings();
      printLetter(previewLetter, st, printChoices);
      api.post(`/api/letters/${previewLetter.id}/printed`, {}).catch(() => {});
    };
    put(wrap,
      h('div.card.ltr-toolbar',
        h('div.ltr-toolbar-row',
          fromEditor ? button(tr('Back to the letter', 'العودة لتحرير الكتاب'), { kind: 'tonal', icon: 'arrow_forward_rounded', onClick: () => go('editor') })
            : button(tr('Back to the archive', 'العودة إلى الأرشيف'), { kind: 'tonal', icon: 'arrow_forward_rounded', onClick: () => go('archive') }),
          !fromEditor ? h('b', `${s.letterTypeLabel(draft.letterType)} · ${draft.number || ''}`) : null,
          tick(printChoices.preprinted, tr('Preprinted paper (no letterhead and footer)', 'الطباعة على ورق مروّس مسبقاً (إخفاء الترويسة والتذييل)'), (x) => { printChoices.preprinted = x; paint(); }),
          tick(printChoices.qr ?? false, s.letterQrCode, (x) => { printChoices.qr = x; paint(); })),
        h('div.ltr-toolbar-row',
          fromEditor && !editor.api.isIssued() ? button(tr('Save to archive', 'حفظ في الأرشيف'), { kind: 'save', icon: 'save_outlined', onClick: () => editor.api.saveArchive() }) : null,
          button(tr('Print test page', 'اختبار الطباعة'), { kind: 'outlined', icon: 'straighten_rounded', onClick: printTestPage }),
          h('span', { style: { flex: 1 } }),
          button(fromEditor ? tr('Save and print', 'حفظ وطباعة الوثيقة الرسمية') : tr('Print the letter', 'طباعة الوثيقة الرسمية'), { icon: 'print_outlined', onClick: printNow }))),
      h('div.card.ltr-zoombar',
        h('span.ltr-chip', icon('description_outlined', 15), tr('A4 portrait (210×297 mm)', 'A4 عمودي (210×297 مم)')),
        tick(showMargins, tr('Show the margins', 'إظهار الهوامش وفواصل الصفحات'), (x) => { showMargins = x; stage.classList.toggle('show-margins', x); }),
        h('span', { style: { flex: 1 } }),
        iconButton('zoom_out_rounded', { title: tr('Smaller', 'تصغير'), onClick: () => setZoom(Math.max(0.3, curScale() - 0.1)) }),
        zoomText,
        iconButton('zoom_in_rounded', { title: tr('Bigger', 'تكبير'), onClick: () => setZoom(Math.min(2, curScale() + 0.1)) }),
        button(tr('Fit', 'ملاءمة'), { kind: zoom === 'fit' ? 'tonal' : 'text', small: true, onClick: () => setZoom('fit') }),
        button('100%', { kind: zoom === 1 ? 'tonal' : 'text', small: true, onClick: () => setZoom(1) })),
      stage,
      h('div.muted.ltr-print-tip', icon('info_outline_rounded', 15), tr('For an exact print choose in the print window: Margins “None”, Scale 100%, and turn off headers and footers.', 'للحصول على طباعة مطابقة: في نافذة الطباعة اختر «الهوامش: بلا»، و«المقياس: 100%»، وألغِ «الرؤوس والتذييلات» الخاصة بالمتصفح.')));
    stage.classList.toggle('show-margins', showMargins);
    paint();
    return wrap;
  }

  /** A calibration page: millimetre rulers and the line where text starts on preprinted paper. */
  async function printTestPage() {
    const st = await loadLetterSettings();
    const top = Number(st.plainTop ?? 45);
    const ticks = (n, vertical) => [...Array(n + 1)].map((_, i) => h('div', { style: vertical
      ? { position: 'absolute', right: 0, top: `${i * 10}mm`, width: i % 5 === 0 ? '8mm' : '4mm', borderTop: '0.3mm solid #000', fontSize: '7pt' }
      : { position: 'absolute', top: 0, left: `${i * 10}mm`, height: i % 5 === 0 ? '8mm' : '4mm', borderLeft: '0.3mm solid #000', fontSize: '7pt' } }, i % 5 === 0 ? h('span', { style: { position: 'absolute', [vertical ? 'right' : 'top']: '9mm' } }, `${i * 10}`) : null));
    const pg = printPage({
      size: PAPER.a4, margin: 0, rtl: true, font: 'Amiri',
      children: h('div', { style: { position: 'relative', width: '100%', height: '100%' } },
        ticks(29, true), ticks(21, false),
        h('div', { style: { position: 'absolute', left: '16mm', right: '16mm', top: `${top}mm`, borderTop: '0.5mm dashed #B91C1C' } },
          h('div', { style: { fontSize: '10pt', color: '#B91C1C', paddingTop: '1mm' } }, `يبدأ النص هنا على الورق المروّس: ${top} مم من الأعلى`)),
        h('div', { style: { position: 'absolute', left: '10mm', right: '10mm', top: '10mm', bottom: '10mm', border: '0.3mm dotted #64748B' } }),
        h('div', { style: { position: 'absolute', top: '120mm', left: 0, right: 0, textAlign: 'center', fontSize: '14pt' } },
          h('b', 'صفحة اختبار الطباعة'), h('div', { style: { fontSize: '10pt', marginTop: '4mm' } }, 'قِس المسافات بالمسطرة: كل خط طويل = 5 سم. إطار النقاط على بعد 1 سم من حافة الورقة.'))),
    });
    printPages([pg], { size: PAPER.a4, title: 'print-test' });
  }

  // ---------------------------------------------------------------- archive
  const archiveFilter = { q: '', type: '', view: 'outgoing', status: 'active', from: '', to: '' };
  function archiveTab() {
    const wrap = h('div.ltr-page');
    const listHost = h('div', spinner());
    const footer = h('div.muted.ltr-archive-foot');
    let items = [];
    let total = 0;
    let pageNo = 1;
    const query = (p, size = 50) => ({
      direction: archiveFilter.view === 'drafts' ? null : archiveFilter.view,
      status: archiveFilter.view === 'drafts' ? 'draft' : archiveFilter.status || null,
      letterType: archiveFilter.type || null,
      from: archiveFilter.from ? new Date(`${archiveFilter.from}T00:00`).toISOString() : null,
      to: archiveFilter.to ? new Date(new Date(`${archiveFilter.to}T00:00`).getTime() + 864e5).toISOString() : null,
      q: archiveFilter.q.trim() || null, page: String(p), pageSize: String(size),
    });
    const paint = () => {
      put(listHost, letterTable(items, { reload: load }));
      put(footer, h('span', tr(`Shown: ${items.length} of ${total}`, `إجمالي الكتب المعروضة: ${items.length} (من أصل ${total})`)),
        items.length < total ? button(s.loadMore || tr('More', 'المزيد'), { kind: 'outlined', small: true, onClick: more }) : null);
    };
    async function load() {
      put(listHost, spinner());
      try { const d = await api.get('/api/letters', query(1)); items = d.items || []; total = d.total ?? items.length; pageNo = 1; paint(); } catch (e) { put(listHost, h('div.empty', s.couldNotLoad(e.message))); }
    }
    async function more() {
      try { const d = await api.get('/api/letters', query(pageNo + 1)); items = items.concat(d.items || []); total = d.total ?? total; pageNo++; paint(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    }
    async function exportCsv(everything = false) {
      let all = [];
      const q = (p) => (everything ? { page: String(p), pageSize: '200' } : query(p, 200));
      try { for (let p = 1; p < 100; p++) { const d = await api.get('/api/letters', q(p)); all = all.concat(d.items || []); if (all.length >= (d.total ?? 0) || !(d.items || []).length) break; } } catch (e) { return toast(s.actionFailed(e.message), 'error'); }
      const name = `letters_${everything ? 'all_' : ''}${ymd(new Date())}`;
      downloadCsv(name, [tr('Number', 'رقم العدد'), tr('Date', 'التاريخ'), tr('Kind', 'نوع المعاملة'), tr('Status', 'الحالة'), tr('Patient', 'المريض'), tr('Subject', 'الموضوع'), tr('Sent to', 'الجهة'), tr('Writer', 'الموظف الكاتب')],
        all.map((l) => [l.number || '', ymd(printedDate(l)), l.direction === 'incoming' ? s.registerIncoming : s.letterTypeLabel(l.letterType), letterStatusText(l), l.patientName || '', l.subject || '', l.correspondent || '', l.writerName || l.createdBy || '']));
      toast(s.fileSaved(`${name}.csv`), 'success');
    }
    const search = h('input', { type: 'search', placeholder: tr('Search by number, patient, recipient or subject… (ignores hamza and diacritics)', 'ابحث برقم العدد، اسم المريض، الجهة، أو الموضوع... (يتجاهل الهمزات والتشكيل)'), value: archiveFilter.q });
    let t;
    search.addEventListener('input', () => { clearTimeout(t); t = setTimeout(() => { archiveFilter.q = search.value; load(); }, 300); });
    const sel = (value, options, onChange) => { const x = h('select.box.dense', options.map(([v, l]) => h('option', { value: v }, l))); x.value = value; x.onchange = () => onChange(x.value); return x; };
    const dateIn = (key) => { const d = h('input.box.dense', { type: 'date', value: archiveFilter[key] }); d.onchange = () => { archiveFilter[key] = d.value; load(); }; return d; };
    put(wrap, h('div.card.ltr-table-card',
      h('div.ltr-card-head',
        h('div', h('b', icon('folder_open_outlined', 20, 'var(--brand)'), tr('Archive of official letters', 'أرشيف الكتب الرسمية والمعاملات الصادرة')),
          h('div.muted', { style: { fontSize: '12px' } }, tr('Search and filter by number, name, recipient or date, and open, preview or print any letter.', 'يمكنك البحث والتصفية حسب العدد، الاسم، الجهة، أو التاريخ، وإعادة فتح أو طباعة أي كتاب مسبق.'))),
        h('div', { style: { display: 'flex', gap: '8px', flexWrap: 'wrap' } },
          button(tr('Export the list (CSV)', 'تصدير القائمة Excel (CSV)'), { kind: 'outlined', small: true, icon: 'file_download_outlined', onClick: () => exportCsv() }),
          button(tr('Export the whole archive (CSV)', 'تصدير الأرشيف كاملاً (CSV)'), { kind: 'outlined', small: true, icon: 'file_download_outlined', onClick: () => exportCsv(true) }),
          button(s.registerIncoming, { kind: 'outlined', small: true, icon: 'move_to_inbox_outlined', onClick: () => ctx.openScreen('letter-in', { onClose: load }) }))),
      h('div.ltr-filters',
        h('label.search-box', icon('search_rounded', 18), search),
        sel(archiveFilter.view, [['outgoing', tr('Outgoing', 'الصادر')], ['incoming', tr('Incoming', 'الوارد')], ['drafts', tr('Drafts', 'المسودات')]], (x) => { archiveFilter.view = x; draw(); }),
        archiveFilter.view === 'drafts' ? null : sel(archiveFilter.status, [['active', tr('In force', 'الكتب السارية')], ['cancelled', tr('Cancelled', 'الملغاة')], ['', tr('All letters', 'جميع الكتب')]], (x) => { archiveFilter.status = x; load(); }),
        sel(archiveFilter.type, [['', tr('-- All kinds --', '-- كل النماذج --')], ...LETTER_TYPES.map((x) => [x, s.letterTypeLabel(x)])], (x) => { archiveFilter.type = x; load(); }),
        dateIn('from'), dateIn('to'),
        iconButton('close_rounded', { title: tr('Clear the filters', 'مسح التصفية'), onClick: () => { Object.assign(archiveFilter, { q: '', type: '', view: 'outgoing', status: 'active', from: '', to: '' }); draw(); } })),
      listHost, footer));
    load();
    return wrap;
  }

  // ---------------------------------------------------------------- settings
  const SECTIONS = [
    ['general', () => tr('General', 'الإعدادات العامة'), 'settings_outlined'],
    ['org', () => tr('Hospital & letterhead', 'المؤسسة والترويسة'), 'apartment_rounded'],
    ['sign', () => tr('Signature & footer', 'التوقيع والتذييل'), 'draw_outlined'],
    ['templates', () => tr('Letter templates', 'قوالب الوثائق'), 'auto_awesome_outlined'],
    ['import', () => tr('Import & backup', 'الاستيراد والنسخ'), 'upload_file_rounded'],
  ];
  function settingsTab() {
    const wrap = h('div.ltr-page');
    const host = h('div');
    const nav = h('div.card.ltr-subnav', SECTIONS.map(([key, label, ic]) => h(`button.ltr-subtab${settingsSection === key ? '.on' : ''}`, { type: 'button', onclick: () => { settingsSection = key; draw(); } }, icon(ic, 17), h('span', label()))));
    put(wrap, nav, host);
    const sctx = (name, section) => ({ params: { section }, name, embed: true, openScreen: ctx.openScreen, close: () => {} });
    if (settingsSection === 'templates') put(host, templatesSection());
    else if (settingsSection === 'import') {
      const a = h('div'); const b = h('div');
      put(host, h('div.ltr-import-grid', a, b));
      import('./letter_settings.js').then((m) => { m.render(a, sctx('letter-import-html')); m.render(b, sctx('letter-import-access')); });
    } else import('./letter_settings.js').then((m) => m.render(host, sctx('letter-settings', settingsSection)));
    return wrap;
  }

  /** Letter templates; one with {{fields}} works as its own kind of letter. */
  function templatesSection() {
    const wrap = h('div.ltr-tpl');
    let list = null;
    const load = async () => { try { list = await api.get('/api/letters/templates'); } catch (e) { list = []; toast(s.couldNotLoad(e.message), 'error'); } paint(); };
    async function edit(t) {
      const name = h('input', { type: 'text', placeholder: ' ', value: t?.name || '' });
      const subject = h('input', { type: 'text', placeholder: ' ', value: t?.subject || '' });
      const text = h('textarea', { rows: 9, placeholder: ' ', dir: 'rtl' });
      text.value = t?.body || '';
      const found = h('div.muted', { style: { fontSize: '12.5px' } });
      const showFound = () => { const f = templateFields(text.value); found.textContent = f.length ? `${tr('Fields', 'الحقول')}: ${f.join('، ')}${templateUsesSex(text.value) ? ` · ${tr('male/female wording', 'صيغة المذكر/المؤنث')}` : ''}` : tr('No fields: the text is inserted as it is.', 'بلا حقول: يُدرج النص كما هو.'); };
      text.addEventListener('input', showFound);
      showFound();
      const ins = (x) => { const st = text.selectionStart ?? text.value.length; text.value = text.value.slice(0, st) + x + text.value.slice(text.selectionEnd ?? st); text.focus(); showFound(); };
      const ok = await dialog({
        wide: true, title: t ? tr('Edit template', 'تعديل القالب') : tr('New template', 'نموذج جديد'),
        content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px', width: '640px', maxWidth: '100%', paddingTop: '6px' } },
          h('label.field', name, h('span.field-label', tr('Template name', 'اسم النموذج'))),
          h('label.field', subject, h('span.field-label', tr('Subject (م /)', 'الموضوع (م /)'))),
          h('div.chips', [['{{اسم المريض}}', '{{اسم المريض}}'], ['{{التاريخ}}', '{{تاريخ المراجعة}}'], ['[[المريض|المريضة]]', '[[المريض|المريضة]]'], ['[[راجع|راجعت]]', '[[راجع|راجعت]]'], ['مستشفانا تهديكم أطيب تحية :', 'مستشفانا تهديكم أطيب تحية :\n']].map(([l, x]) => h('button.chip', { type: 'button', onclick: () => ins(x) }, `+ ${l}`))),
          h('label.field.multiline', text, h('span.field-label', tr('Letter text', 'نص الكتاب'))),
          found,
          h('div.faint', { style: { fontSize: '12px' } }, tr('Write {{Field name}} where a value goes (a name with “date” gets a date picker), and [[male|female]] for wording that follows the patient’s sex.', 'اكتب {{اسم الحقل}} مكان كل قيمة (الحقل الذي يحتوي «تاريخ» يظهر كمنتقي تاريخ)، و[[المذكر|المؤنث]] للصيغة التي تتبع جنس المريض.'))),
        actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => { if (!name.value.trim() || !text.value.trim()) { (name.value.trim() ? text : name).focus(); return; } close(true); } })],
      });
      if (!ok) return;
      try {
        await api.post('/api/letters/templates', { name: name.value.trim(), subject: subject.value.trim(), body: text.value.trim() });
        if (t) await api.del(`/api/letters/templates/${t.id}`);
        toast(s.saved, 'success');
      } catch (e) { toast(s.actionFailed(e.message), 'error'); }
      load();
    }
    async function del(t) {
      if (!(await confirmDialog(tr('Delete template', 'حذف القالب'), t.name, { ok: s.delete, danger: true }))) return;
      try { await api.del(`/api/letters/templates/${t.id}`); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
      load();
    }
    function paint() {
      put(wrap, h('div.card.ltr-table-card',
        h('div.ltr-card-head',
          h('div', h('b', icon('auto_awesome_outlined', 20, 'var(--brand)'), tr('Letter templates', 'قوالب الوثائق والنماذج المخصصة')),
            h('div.muted', { style: { fontSize: '12px' } }, tr('Ready texts for official letters. A template with {{fields}} becomes a form of its own when you pick it in the editor.', 'نصوص جاهزة للكتب الرسمية. القالب الذي يحتوي {{حقولاً}} يصبح نموذجاً بحقوله عند اختياره في محرر الكتاب.'))),
          button(tr('New template', 'نموذج جديد'), { icon: 'add_rounded', onClick: () => edit(null) })),
        list == null ? spinner() : !list.length ? h('div.ltr-empty', tr('No templates yet', 'لا توجد قوالب بعد'))
          : h('div.ltr-tpl-grid', list.map((t) => {
            const f = templateFields(t.body);
            return h('div.ltr-tpl-card',
              h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px' } }, icon(f.length ? 'dynamic_form_outlined' : 'description_outlined', 20, 'var(--brand)'), h('b', { style: { flex: 1 } }, t.name),
                iconButton('edit_outlined', { title: tr('Edit', 'تعديل'), onClick: () => edit(t) }), iconButton('delete_outline_rounded', { title: s.delete, onClick: () => del(t) })),
              t.subject ? h('div.muted', { style: { fontSize: '12.5px' } }, `م / ${t.subject}`) : null,
              f.length ? h('div.chips', { style: { gap: '4px' } }, f.map((x) => h('span.badge.tone-brand', { style: { fontSize: '11px' } }, x))) : null,
              h('div.ltr-tpl-body', t.body));
          }))));
    }
    paint();
    load();
    return wrap;
  }

  // ---------------------------------------------------------------- draw
  function draw() {
    if (tab === 'editor') {
      if (!editor) newEditor({ initialType: 'free' });
      put(body, editor.host);
      return;
    }
    const page = { dash: dashboard, preview: previewTab, archive: archiveTab, settings: settingsTab }[tab] || dashboard;
    put(body, page());
  }

  drawBand();
  draw();
  refreshCounts().then(() => { if (tab === 'dash') draw(); });
  return () => { if (editor?.cleanup) try { editor.cleanup(); } catch { /* ignore */ } };
}
