// Admin tools, hospital and data (hospital_profile_screen.dart,
// printing_screens.dart, admin_backup_screen.dart, error_log_screen.dart,
// reports_screen.dart).
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, emptyState, spinner, field, select, confirmDialog } from '../ui.js';
import { state, loadBranding } from '../state.js';
import { statusBadge, sectionCard } from './patient_detail.js';
import { chip } from '../kit.js';
import { PRESETS, buildPalette, css } from '../palette.js';
import { adminPage } from './admin.js';

const soft = (c) => `color-mix(in srgb, ${c} 14%, transparent)`;
const note = (text, color = 'var(--text-faint)') => h('div', { style: { color, fontSize: '12.5px', marginTop: '6px' } }, text);

export function render(el, ctx) {
  const pages = { 'hospital-profile': profile, 'admin-printing': printing, 'admin-backup': backups, 'error-log': errorLog, reports };
  return pages[ctx.name](el, ctx);
}

// ---------------------------------------------------------------- hospital profile
function profile(el, ctx) {
  const body = adminPage(el, ctx, s.hospitalProfile, { maxWidth: 680 });
  body.style.padding = '20px 20px 60px';
  const b = state.branding;
  const nameEn = field(s.nameInEnglish, { value: b.nameEn || '', dir: 'ltr' });
  const nameAr = field(s.nameInArabic, { value: b.nameAr || '', dir: 'rtl' });
  const currency = field(s.currencyCode, { value: b.currency || '' });
  currency.input.maxLength = 8;
  currency.input.style.textTransform = 'uppercase';
  const footer = field(s.letterFooter, { value: b.footerText || '', multiline: true, rows: 2, placeholder: s.letterFooterHint });
  footer.input.maxLength = 500;
  let color = b.brandColor || 'clinic';
  let gradient = b.headerGradient || 'default';
  let decimals = b.currencyDecimals ?? 0;
  let saving = false;
  let logoBusy = false;
  const dark = () => !!state.palette?.isDark;
  const logoBox = h('div');
  const swatches = h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '12px' } });
  const gradients = h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '12px' } });
  const saveBtn = button(s.save, { icon: 'check_rounded', onClick: save });
  function drawLogo() {
    const url = state.branding.logoBase64 ? `data:${state.branding.logoMime || 'image/png'};base64,${state.branding.logoBase64}` : null;
    const file = h('input', { type: 'file', accept: '.png,.jpg,.jpeg,image/png,image/jpeg', style: { display: 'none' } });
    file.onchange = async () => {
      const f = file.files[0];
      if (!f) return;
      if (f.size > 300 * 1024) { toast(s.logoTooLarge, 'warning'); return; }
      const data = await new Promise((res) => { const r = new FileReader(); r.onload = () => res(String(r.result).split(',')[1]); r.readAsDataURL(f); });
      logoBusy = true; drawLogo();
      try { Object.assign(state.branding, await api.put('/api/settings/logo', { mime: /png$/i.test(f.name) ? 'image/png' : 'image/jpeg', dataBase64: data })); await loadBranding(); toast(s.logoUpdated, 'success'); } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
      logoBusy = false; drawLogo();
    };
    const up = button(s.uploadLogo, { icon: 'upload_rounded', onClick: () => file.click() });
    const rm = url ? button(s.removeLogo, { kind: 'outlined', icon: 'delete_outline_rounded', onClick: async () => {
      logoBusy = true; drawLogo();
      try { await api.del('/api/settings/logo'); state.branding.logoBase64 = null; await loadBranding(); toast(s.logoRemoved, 'success'); } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
      logoBusy = false; drawLogo();
    } }) : null;
    up.disabled = logoBusy;
    if (rm) rm.disabled = logoBusy;
    put(logoBox, h('div', { style: { display: 'flex', alignItems: 'center', gap: '20px' } },
      h('div', { style: { width: '84px', height: '84px', borderRadius: '18px', background: 'var(--brand-soft)', display: 'flex', alignItems: 'center', justifyContent: 'center', overflow: 'hidden', flex: 'none' } },
        url ? h('img', { src: url, alt: '', style: { width: '100%', height: '100%', objectFit: 'contain' } }) : icon('local_hospital_rounded', 40, 'var(--brand)')),
      h('div', { style: { flex: 1 } }, h('div.muted', { style: { fontSize: '13px' } }, s.logoHint), h('div', { style: { display: 'flex', gap: '8px', flexWrap: 'wrap', marginTop: '12px' } }, up, rm, file))));
  }
  function drawColors() {
    put(swatches, PRESETS.map((p) => {
      const c = css(dark() ? p.dark : p.light);
      const on = color === p.id;
      return h('button', { type: 'button', onclick: () => { color = p.id; drawColors(); }, style: { width: '92px', padding: '10px 0', borderRadius: 'var(--r-md)', border: `${on ? 2 : 1}px solid ${on ? c : 'var(--border)'}`, background: 'none', cursor: 'pointer', display: 'flex', flexDirection: 'column', alignItems: 'center', gap: '6px', color: 'var(--text)', font: 'inherit' } },
        h('span', { style: { width: '34px', height: '34px', borderRadius: '50%', background: c, display: 'flex', alignItems: 'center', justifyContent: 'center' } }, on ? icon('check_rounded', 20, dark() ? '#000' : '#fff') : null),
        h('span', { style: { fontSize: '12px', fontWeight: 700 } }, s.brandColorName(p.id)));
    }));
    put(gradients, ['default', 'ocean'].map((g) => {
      const p = buildPalette(dark(), color, g);
      const on = gradient === g;
      return h('button', { type: 'button', onclick: () => { gradient = g; drawColors(); }, style: { width: '150px', padding: '8px', borderRadius: 'var(--r-md)', border: `${on ? 2 : 1}px solid ${on ? 'var(--brand)' : 'var(--border)'}`, background: 'none', cursor: 'pointer', color: 'var(--text)', font: 'inherit' } },
        h('div', { style: { height: '40px', borderRadius: 'var(--r-sm)', background: `linear-gradient(to right, ${[p.side, p.sideMid, p.sideDeep].map(css).join(', ')})`, display: 'flex', alignItems: 'center', justifyContent: 'center' } }, on ? icon('check_rounded', 20, '#fff') : null),
        h('div', { style: { fontSize: '12px', fontWeight: 700, marginTop: '6px', whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' } }, s.headerGradientName(g)));
    }));
  }
  async function save() {
    if (!nameEn.input.value.trim() || !nameAr.input.value.trim()) { toast(s.hospitalNameRequired, 'warning'); return; }
    saving = true; saveBtn.disabled = true;
    try {
      const d = await api.put('/api/settings/branding', { nameEn: nameEn.input.value.trim(), nameAr: nameAr.input.value.trim(), brandColor: color, headerGradient: gradient,
        currency: currency.input.value.trim() ? currency.input.value.trim().toUpperCase() : undefined, currencyDecimals: decimals, footerText: footer.input.value.trim() });
      Object.assign(state.branding, d);
      await loadBranding();
      toast(s.saved, 'success');
      drawColors();
    } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
    saving = false; saveBtn.disabled = false;
  }
  const decSel = select(s.currencyDecimals, [0, 1, 2, 3].map((d) => [String(d), String(d)]), { value: String(decimals), onChange: (v) => { decimals = Number(v); } });
  decSel.style.width = '150px';
  put(body,
    sectionCard({ title: s.logo, icon: 'image_outlined', children: logoBox }), h('div', { style: { height: '12px' } }),
    sectionCard({ title: s.hospitalName, icon: 'badge_outlined', children: h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } }, nameEn, nameAr, note(s.hospitalNameHint)) }), h('div', { style: { height: '12px' } }),
    sectionCard({ title: s.brandColor, icon: 'color_lens_outlined', children: [swatches, note(s.brandColorHint)] }), h('div', { style: { height: '12px' } }),
    sectionCard({ title: s.headerGradient, icon: 'gradient_rounded', children: gradients }), h('div', { style: { height: '12px' } }),
    sectionCard({ title: s.currencySection, icon: 'payments_outlined', children: [h('div', { style: { display: 'flex', gap: '12px' } }, h('div', { style: { flex: 1 } }, currency), decSel), note(s.currencyHint)] }), h('div', { style: { height: '12px' } }),
    sectionCard({ title: s.letterFooter, icon: 'short_text_rounded', children: footer }), h('div', { style: { height: '24px' } }),
    h('div', { style: { display: 'flex' } }, saveBtn));
  drawLogo();
  drawColors();
}

// ---------------------------------------------------------------- printing
function printing(el, ctx) {
  let settings = null;
  let station = null;
  let jobs = [];
  let total = 0;
  let hasMore = false;
  const body = adminPage(el, ctx, s.printingAndPdfs, { maxWidth: 760, actions: iconButton('refresh_rounded', { title: s.refresh, onClick: () => load() }) });
  body.style.padding = '20px 20px 60px';
  const tone = (st) => ({ printed: 'success', failed: 'surgery', printing: 'floor' })[st] || 'warning';
  async function load() {
    try {
      const [a, b, c] = await Promise.all([api.get('/api/print/settings'), api.get('/api/print/station'), api.page('/api/print/jobs', {}, 0, 50)]);
      settings = a; station = b; jobs = c.items; total = c.total; hasMore = c.hasMore;
      draw();
    } catch (e) { put(body, h('div.empty', s.couldNotLoad(e.message))); }
  }
  async function more() { try { const p = await api.page('/api/print/jobs', {}, jobs.length, 50); jobs = jobs.concat(p.items); hasMore = p.hasMore; total = p.total; draw(); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); } }
  const set = async (k, v) => { try { settings = await api.put('/api/print/settings', { [k]: v }); } catch (e) { toast(s.actionFailed(e.message), 'error'); } draw(); };
  const sw = (key, title, hint) => {
    const cb = h('input', { type: 'checkbox' });
    cb.checked = !!settings[key];
    cb.onchange = () => set(key, cb.checked);
    return h('label.switch-row', h('div', h('div', title), hint ? h('div.muted', { style: { fontSize: '12.5px' } }, hint) : null), h('span.switch', cb, h('span.switch-track')));
  };
  function draw() {
    const online = !!station?.online;
    put(body,
      sectionCard({ title: s.printingAndPdfs, icon: 'print_outlined', children: [sw('printOnRegister', s.printOnRegister, s.printOnRegisterHint), sw('savePdfs', s.savePdfs, s.savePdfsHint), sw('whatsappOnRegister', s.whatsappOnRegister)] }),
      h('div', { style: { height: '12px' } }),
      sectionCard({ title: s.printStation, icon: 'print_rounded', children: [
        h('div', { style: { display: 'flex', gap: '8px', flexWrap: 'wrap' } }, statusBadge(online ? s.stationOnline : s.stationOffline, online ? 'success' : 'surgery'), station?.queued > 0 ? statusBadge(s.waitingToPrint(station.queued), 'warning') : null),
        station?.stationName ? h('div.muted', { style: { marginTop: '6px' } }, s.stationInfo(station.stationName, station.printerName || '-')) : null,
        note(s.printStationHint)] }),
      h('div', { style: { height: '12px' } }),
      sectionCard({ title: s.recentPrintJobs, icon: 'history_rounded', children: [
        jobs.map((j) => h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', padding: '8px 0', borderBottom: '1px solid var(--divider)' } },
          h('div', { style: { flex: 1, minWidth: 0 } }, h('div', { style: { fontSize: '13.5px' } }, [s.printKind(j.kind), j.ref, j.pid].filter(Boolean).join('  ·  ')),
            h('div.muted', { style: { fontSize: '12px' } }, [fmtDateTime(j.createdAt), s.byUser(j.createdBy || ''), j.error].filter(Boolean).join('  ·  '))),
          statusBadge(s.printJobStatus(j.status), tone(j.status), { dense: true }),
          j.status === 'failed' ? button(s.retry, { kind: 'text', small: true, onClick: async () => { try { await api.post(`/api/print/jobs/${j.id}/retry`, {}); } catch (e) { toast(s.actionFailed(e.message), 'error'); } load(); } }) : null)),
        h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(jobs.length, total)), hasMore ? button(s.loadMore, { kind: 'outlined', small: true, onClick: more }) : null)] }));
  }
  put(body, spinner());
  load();
}

// ---------------------------------------------------------------- backups
function backups(el, ctx) {
  let list = [];
  let status = null;
  let busy = null;
  const body = adminPage(el, ctx, s.backups);
  const overlay = h('div', { style: { position: 'fixed', inset: 0, background: 'rgba(0,0,0,.12)', display: 'none', alignItems: 'center', justifyContent: 'center', zIndex: 200 } });
  el.append(overlay);
  const size = (b) => (b < 1024 ? `${b} B` : b < 1048576 ? `${(b / 1024).toFixed(1)} KB` : `${(b / 1048576).toFixed(1)} MB`);
  async function run(label, fn) {
    busy = label;
    overlay.style.display = 'flex';
    put(overlay, h('div.card.card-pad', { style: { textAlign: 'center', padding: '28px' } }, spinner(), h('div', { style: { marginTop: '12px' } }, label)));
    let ok = false;
    try { await fn(); ok = true; } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    busy = null;
    overlay.style.display = 'none';
    return ok;
  }
  async function load() {
    try { [list, status] = await Promise.all([api.get('/api/backup/list'), api.get('/api/backup/status')]); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); }
    draw();
  }
  async function changeFolder() {
    const path = field(s.folderPathOnServer, { value: status?.customDir ? status.dir || '' : '', dir: 'ltr', placeholder: 'E:\\HospitalBackups' });
    const r = await dialog({
      title: s.backupFolder,
      content: () => h('div', { style: { width: '460px', maxWidth: '100%' } }, path, note(s.backupFolderHint, 'var(--text-muted)')),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.useDefaultFolder, { kind: 'text', onClick: () => close('') }), button(s.save, { onClick: () => close(path.input.value.trim()) })],
    });
    if (r == null) return;
    if (await run(s.saved, async () => { status = await api.put('/api/backup/settings', { dir: r || null }); })) toast(s.folderSaved, 'success');
    load();
  }
  async function restore(b) {
    const when = fmtDateTime(b.modifiedAt);
    const cb = h('input', { type: 'checkbox' });
    let go;
    const ok = await dialog({
      title: h('span', { style: { display: 'flex', flexDirection: 'column', alignItems: 'center', gap: '8px' } }, icon('warning_amber_rounded', 32, 'var(--surgery)'), s.restoreQ),
      content: () => h('div', { style: { width: '440px', maxWidth: '100%' } }, h('p', s.restoreBody(when)), h('div.muted', { dir: 'ltr', style: { fontSize: '12px' } }, b.name || ''),
        h('label.check-row', { style: { marginTop: '8px' } }, cb, h('span', { style: { fontSize: '13.5px' } }, s.restoreUnderstand))),
      actions: (close) => { go = button(s.restore, { kind: 'danger', onClick: () => close(true) }); go.disabled = true; cb.onchange = () => { go.disabled = !cb.checked; }; return [button(s.cancel, { kind: 'text', onClick: () => close(false) }), go]; },
    });
    if (!ok) return;
    if (!(await run(s.restoring, () => api.post('/api/backup/restore', { name: b.name, confirm: true })))) return;
    // The server signed everyone out; back to sign-in.
    toast(s.restoreDone, 'success');
    const app = await import('../app.js');
    app.signOut();
  }
  function statusCard() {
    const failed = status.failed === true;
    const stale = status.stale === true;
    const lastOk = status.lastSuccessAt;
    const color = failed ? 'var(--surgery)' : stale ? 'var(--warning)' : 'var(--success)';
    const headline = failed ? s.backupFailedAt(fmtDateTime(status.lastErrorAt)) : lastOk == null ? s.backupNever : stale ? s.backupStale : s.backupsHealthy;
    const now = button(s.backupNow, { icon: 'backup_outlined', onClick: async () => { if (await run(s.backingUp, () => api.post('/api/backup/create', {}))) toast(s.backupCreated, 'success'); load(); } });
    const folder = button(s.changeFolder, { kind: 'outlined', icon: 'drive_folder_upload_outlined', onClick: changeFolder });
    now.disabled = folder.disabled = !!busy;
    return h('div.card.card-pad', { style: { marginBottom: '12px' } },
      h('div', { style: { display: 'flex', alignItems: 'center', gap: '12px' } },
        h('span', { style: { width: '44px', height: '44px', borderRadius: 'var(--r-sm)', background: soft(color), color, display: 'flex', alignItems: 'center', justifyContent: 'center', flex: 'none' } }, icon(failed || stale ? 'warning_amber_rounded' : 'verified_user_outlined', 24)),
        h('div', { style: { flex: 1 } }, h('b', { style: { color, display: 'block' } }, headline),
          lastOk ? h('div.muted', { style: { fontSize: '12.5px' } }, s.lastBackup(fmtDateTime(lastOk))) : null,
          h('div.muted', { style: { fontSize: '12.5px' } }, s.autoBackupEvery(status.autoHours || 0)))),
      failed && status.lastError ? h('div', { dir: 'ltr', style: { color: 'var(--surgery)', fontSize: '12px', marginTop: '8px' } }, status.lastError) : null,
      h('hr', { style: { border: 0, borderTop: '1px solid var(--divider)', margin: '16px 0' } }),
      h('div.muted', { style: { display: 'flex', alignItems: 'center', gap: '6px', fontSize: '12.5px' } }, icon('folder_outlined', 18), s.backupFolder, status.customDir ? null : h('span.faint', { style: { fontSize: '12px' } }, `(${s.defaultFolderTag})`)),
      h('div', { dir: 'ltr', style: { fontWeight: 700, marginTop: '2px', textAlign: 'start' } }, status.dir || ''),
      status.lastRestoreAt ? h('div.muted', { style: { fontSize: '12px', marginTop: '8px' } }, s.lastRestore(fmtDateTime(status.lastRestoreAt), status.lastRestoreFrom || '')) : null,
      h('div.muted', { style: { fontSize: '13px', margin: '12px 0' } }, s.backupExplainer(status.keep || 30)),
      h('div', { style: { display: 'flex', gap: '8px', flexWrap: 'wrap' } }, now, folder));
  }
  function draw() {
    put(body, status ? statusCard() : null,
      !list.length ? h('div', { style: { height: '260px' } }, emptyState('backup_outlined', s.noBackupsYet))
        : list.map((b) => {
          const r = button(s.restore, { kind: 'text', icon: 'settings_backup_restore_rounded', onClick: () => restore(b) });
          r.disabled = !!busy;
          return h('div.card.list-tile', { style: { marginBottom: '8px' } }, icon(String(b.name || '').includes('before-restore') ? 'shield_outlined' : 'inventory_2_outlined', 24, 'var(--brand)'),
            h('div', { style: { flex: 1, minWidth: 0 } }, h('b', { style: { display: 'block' } }, fmtDateTime(b.modifiedAt)), h('div.muted', { dir: 'ltr', style: { fontSize: '12px', textAlign: 'start' } }, `${b.name || ''}  ·  ${size(b.sizeBytes || 0)}`)), r);
        }));
  }
  put(body, spinner());
  load();
}

// ---------------------------------------------------------------- error log
function errorLog(el, ctx) {
  let status = 'open';
  let source = null;
  let query = '';
  let entries = null;
  let total = 0;
  let hasMore = false;
  let error = null;
  let timer = null;
  const where = (e) => [e.method, e.path].filter(Boolean).join(' ');
  const colorOf = (e) => (e.resolved ? 'success' : e.status != null && e.status < 500 ? 'warning' : 'surgery');
  const report = (e) => [`${e.ref || `E-${e.id}`}  (${e.source}${e.status == null ? '' : `, ${e.status}`})`, `Where: ${where(e)}`, `Message: ${e.message || ''}`, e.detail ? `Detail: ${e.detail}` : null,
    `User: ${e.username || '-'} (${e.role || '-'})`, `App: ${e.appVersion || '-'} on ${e.platform || '-'}`, `First: ${e.firstAt || '-'}   Last: ${e.lastAt || '-'}   Times: ${e.occurrences || 1}`,
    ...(e.stack ? ['', 'Stack trace:', e.stack] : [])].filter((x) => x != null).join('\n');
  const clearFixed = async () => {
    if (!(await confirmDialog(s.errorClearFixed, s.errorClearFixedQ, { ok: s.delete }))) return;
    try { await api.post('/api/errors/clear-fixed', {}); load(); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
  };
  const body = adminPage(el, ctx, s.errorLog, { maxWidth: 1000, actions: [iconButton('refresh_rounded', { title: s.refresh, onClick: () => load() }), iconButton('delete_sweep_outlined', { title: s.errorClearFixed, onClick: clearFixed })] });
  const bar = h('div');
  const listHost = h('div', { style: { marginTop: '12px' } });
  body.append(bar, listHost);
  const q = () => ({ status, source, q: query.trim() || null });
  async function load() {
    try { const p = await api.page('/api/errors', q(), 0, 100); entries = p.items; total = p.total; hasMore = p.hasMore; error = null; } catch (e) { error = e.message; }
    drawList();
  }
  async function more() { try { const p = await api.page('/api/errors', q(), entries.length, 100); entries = entries.concat(p.items); hasMore = p.hasMore; total = p.total; } catch (e) { error = e.message; } drawList(); }
  async function open(e) {
    let full;
    try { full = await api.get(`/api/errors/${e.id}`); } catch (x) { toast(s.couldNotLoad(x.message), 'error'); return; }
    const noteF = field(s.errorFixNote, {});
    const row = (label, value) => (value == null || String(value).trim() === '' ? null : h('div', { style: { display: 'flex', gap: '8px', marginBottom: '6px' } },
      h('div.muted', { style: { width: '130px', flex: 'none', fontSize: '13px' } }, label), h('div', { dir: 'ltr', style: { flex: 1, fontWeight: 600, fontSize: '13px', textAlign: 'start', userSelect: 'text', wordBreak: 'break-word' } }, String(value))));
    const isServer = full.source === 'server';
    const changed = await dialog({
      wide: true,
      title: h('span', { style: { display: 'flex', alignItems: 'center', gap: '10px' } }, icon(isServer ? 'dns_outlined' : 'devices_outlined', 28, `var(--${colorOf(full)})`),
        h('span', h('div', `${full.ref || `E-${full.id}`} — ${isServer ? s.errorSourceServer : s.errorSourceApp}`), h('div.muted', { style: { fontSize: '12.5px', fontWeight: 500 } }, s.errorTimes(full.occurrences || 1)))),
      content: () => h('div', { style: { maxWidth: '820px' } },
        h('div', { style: { padding: '16px', borderRadius: '14px', border: '1px solid var(--border)', background: 'var(--surface)' } },
          row(s.errorMessage, full.message), row(s.errorWhere, [where(full), full.status != null ? `(${full.status})` : null].filter(Boolean).join(' ')), row(s.errorDetail, full.detail),
          row(s.errorUser, full.username ? `${full.username} — ${s.roleLabel(full.role || '')}` : null), row(s.errorApp, [full.appVersion, full.platform].filter(Boolean).join(' · ')),
          row(s.errorFirstSeen, fmtDateTime(full.firstAt)), row(s.errorLastSeen, fmtDateTime(full.lastAt)),
          full.resolved ? row(s.errorsFixed, `${s.errorFixedBy(full.resolvedBy || '', fmtDateTime(full.resolvedAt))}${full.note ? ` — ${full.note}` : ''}`) : null),
        full.stack ? [h('b', { style: { display: 'block', margin: '16px 0 6px' } }, s.errorStack),
          h('pre', { dir: 'ltr', style: { maxHeight: '320px', overflow: 'auto', padding: '12px', borderRadius: '12px', background: '#0F172A', color: '#E2E8F0', fontSize: '12px', lineHeight: 1.45, margin: 0, whiteSpace: 'pre-wrap', textAlign: 'left' } }, full.stack)] : null,
        !full.resolved ? h('div', { style: { marginTop: '16px' } }, noteF) : null,
        note(s.errorFooterHint)),
      actions: (close) => [
        button(s.errorCopy, { kind: 'outlined', icon: 'copy_rounded', onClick: async () => { try { await navigator.clipboard.writeText(report(full)); toast(s.errorCopied); } catch { toast(s.actionFailed('clipboard'), 'error'); } } }),
        full.resolved
          ? button(s.errorReopen, { kind: 'outlined', onClick: async () => { try { await api.post(`/api/errors/${full.id}/reopen`, {}); close(true); } catch (x) { toast(s.actionFailed(x.message), 'error'); } } })
          : button(s.errorMarkFixed, { icon: 'check_rounded', onClick: async () => { try { await api.post(`/api/errors/${full.id}/resolve`, { note: noteF.input.value.trim() }); close(true); } catch (x) { toast(s.actionFailed(x.message), 'error'); } } }),
        button(s.cancel, { kind: 'text', onClick: () => close(false) }),
      ],
    });
    if (changed) load();
  }
  function drawBar() {
    const seg = h('div.segmented', [['open', s.errorsOpen], ['fixed', s.errorsFixed], ['all', s.filterAll]].map(([v, l]) => h(`button.seg${status === v ? '.on' : ''}`, { type: 'button', onclick: () => { status = v; drawBar(); load(); } }, l)));
    const search = h('input.box', { type: 'search', placeholder: s.errorSearchHint, value: query, style: { width: '340px', maxWidth: '100%' } });
    search.oninput = () => { query = search.value; clearTimeout(timer); timer = setTimeout(load, 300); };
    put(bar, h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } }, seg,
      [[null, s.filterAll], ['server', s.errorSourceServer], ['app', s.errorSourceApp]].map(([v, l]) => chip(l, source === v, () => { source = v; drawBar(); load(); })), search));
  }
  function drawList() {
    if (error && entries == null) return put(listHost, h('div.empty', s.couldNotLoad(error)));
    if (entries == null) return put(listHost, spinner());
    put(listHost, !entries.length ? h('div', { style: { height: '320px' } }, emptyState('verified_outlined', s.noErrors, s.noErrorsHint))
      : entries.map((e) => {
        const tone = colorOf(e);
        const c = `var(--${tone})`;
        return h('div.card', { style: { display: 'flex', gap: '12px', padding: '12px', marginBottom: '8px', cursor: 'pointer' }, onclick: () => open(e) },
          h('span', { style: { width: '38px', height: '38px', borderRadius: '10px', background: soft(c), color: c, display: 'flex', alignItems: 'center', justifyContent: 'center', flex: 'none' } }, icon(e.source === 'server' ? 'dns_outlined' : 'devices_outlined', 20)),
          h('div', { style: { flex: 1, minWidth: 0 } },
            h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '6px' } }, statusBadge(e.ref || `E-${e.id}`, tone, { dense: true }), statusBadge(e.source === 'server' ? s.errorSourceServer : s.errorSourceApp, 'neutral', { dense: true }),
              e.status != null ? statusBadge(String(e.status), tone, { dense: true }) : null, (e.occurrences || 1) > 1 ? statusBadge(s.errorTimes(e.occurrences), 'warning', { dense: true }) : null,
              e.resolved ? statusBadge(s.errorsFixed, 'success', { dense: true, ic: 'check_rounded' }) : null),
            h('div', { dir: 'ltr', style: { fontWeight: 700, marginTop: '4px', textAlign: 'start', overflow: 'hidden', display: '-webkit-box', WebkitLineClamp: 2, WebkitBoxOrient: 'vertical' } }, e.message || ''),
            h('div.muted', { style: { fontSize: '12.5px', marginTop: '2px' } }, [where(e), e.username ? `${e.username} (${s.roleLabel(e.role || '')})` : null, fmtDateTime(e.lastAt)].filter(Boolean).join('  ·  '))));
      }),
    entries.length ? h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(entries.length, total)), hasMore ? button(s.loadMore, { kind: 'outlined', small: true, onClick: more }) : null) : null,
    h('div.faint', { style: { fontSize: '12px', marginTop: '8px' } }, s.errorFooterHint));
  }
  drawBar();
  drawList();
  load();
}

// ---------------------------------------------------------------- reports
function reports(el, ctx) {
  let range = null;
  const rangeBtn = h('span');
  const body = adminPage(el, ctx, s.reports, { maxWidth: 1200, actions: rangeBtn });
  body.style.padding = '20px';
  async function pick() {
    const today = new Date().toISOString().slice(0, 10);
    const from = h('input.box', { type: 'date', value: range?.[0] || '', max: today });
    const to = h('input.box', { type: 'date', value: range?.[1] || today, max: today });
    const r = await dialog({
      title: s.reports,
      content: () => h('div', { style: { display: 'flex', gap: '12px', alignItems: 'center', flexWrap: 'wrap' } }, h('span.muted', `${s.dateFrom}:`), from, h('span.muted', `${s.dateTo}:`), to),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.ok, { onClick: () => close(from.value && to.value ? (from.value <= to.value ? [from.value, to.value] : [to.value, from.value]) : null) })],
    });
    if (r) { range = r; load(); }
  }
  function drawRange() {
    put(rangeBtn, button(range ? `${range[0]} → ${range[1]}` : s.allTime, { kind: 'text', icon: 'date_range_outlined', onClick: pick }),
      range ? iconButton('close_rounded', { title: s.clear, onClick: () => { range = null; load(); } }) : null);
  }
  const breakdown = (title, ic, rows, labelOf) => {
    const top = (rows || []).slice(0, 10);
    const max = top.reduce((m, r) => Math.max(m, r.count || 0), 1);
    return h('div.card.card-pad', h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', marginBottom: '12px' } }, icon(ic, 18, 'var(--brand)'), h('b', { style: { fontSize: '14.5px' } }, title)),
      !top.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noDataYet) : top.map((r) => {
        const raw = String(r.label ?? '-');
        return h('div', { style: { padding: '5px 0' } },
          h('div', { style: { display: 'flex', fontSize: '13px' } }, h('span', { style: { flex: 1, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' } }, labelOf ? labelOf(raw) : raw), h('b', String(r.count || 0))),
          h('div', { style: { height: '7px', borderRadius: '99px', background: 'var(--surface-alt)', marginTop: '4px', overflow: 'hidden' } }, h('div', { style: { height: '100%', width: `${((r.count || 0) / max) * 100}%`, background: 'var(--brand)', borderRadius: '99px' } })));
      }));
  };
  async function load() {
    drawRange();
    put(body, spinner());
    try {
      const d = await api.get('/api/reports/summary', range ? { from: range[0], to: range[1] } : {});
      put(body, h('div.card.card-pad', { style: { display: 'flex', alignItems: 'center', gap: '12px', marginBottom: '12px' } },
        h('span', { style: { width: '44px', height: '44px', borderRadius: '50%', background: 'var(--brand-soft)', display: 'flex', alignItems: 'center', justifyContent: 'center' } }, icon('groups_rounded', 24, 'var(--brand)')),
        h('span', { style: { fontSize: '28px', fontWeight: 700, color: 'var(--brand)' } }, String(d.total ?? 0)), h('span.muted', s.patientsTotal)),
      h('div', { style: { display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(min(100%, 420px), 1fr))', gap: '12px' } },
        breakdown(s.byDoctor, 'medical_information_outlined', d.byDoctor), breakdown(s.bySurgeryType, 'healing_outlined', d.bySurgeryType),
        breakdown(s.byPatientType, 'badge_outlined', d.byPatientType, (v) => s.typeLabel(v)), breakdown(s.dailyAdmissions, 'today_outlined', d.daily),
        breakdown(s.monthlyAdmissions, 'calendar_month_outlined', d.monthly)));
    } catch (e) { put(body, h('div', { style: { color: 'var(--surgery)', textAlign: 'center', padding: '40px' } }, s.couldNotLoad(e.message))); }
  }
  load();
}
