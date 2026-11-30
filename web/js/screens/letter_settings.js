// Letter settings (letter_admin_screens.dart): the letterhead, logo, header
// and stamp pictures, signature, slogan or footer picture, print choices and
// the next number; and the two imports (the Access export, the HTML program).
import { api } from '../api.js';
import { s } from '../i18n.js';
import { h, put, icon, iconButton, button, toast, spinner } from '../ui.js';
import { sectionCard } from './patient_detail.js';
import { LETTER_TYPES, clearLetterSettings, letterSettings } from '../letters.js';

// In the letters workspace (ctx.embed) there is no page head, and
// ctx.params.section shows one group: general | org | sign.
const head = (ctx, title) => (ctx.embed ? null : h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title)));
const pad = (...kids) => h('div', { style: { maxWidth: '760px', margin: '0 auto', padding: '20px', width: '100%', display: 'flex', flexDirection: 'column', gap: '12px' } }, kids);

export function render(el, ctx) {
  if (ctx.name === 'letter-import-access') return importPage(el, ctx, 'access');
  if (ctx.name === 'letter-import-html') return importPage(el, ctx, 'html');
  return settingsPage(el, ctx);
}

const readImage = () => new Promise((resolve) => {
  const input = h('input', { type: 'file', accept: '.png,.jpg,.jpeg' });
  input.onchange = () => {
    const f = input.files[0];
    if (!f) return resolve(null);
    const r = new FileReader();
    r.onload = () => resolve({ mime: f.name.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg', dataBase64: String(r.result).split(',')[1] });
    r.readAsDataURL(f);
  };
  input.click();
});

function settingsPage(el, ctx) {
  const printOnly = !!ctx.params.printOnly;
  let st = null;
  let busy = false;
  let error = null;
  const f = { l0: '', l1: '', l2: '', slogan: '', next: '', top: '', org: '', dept: '', contact: '', closing: '', plainTop: '45', fontSize: 16, printWriter: true, qrDefault: false, lineSpacing: 'normal', fontName: 'amiri' };
  const show = (raw) => {
    st = letterSettings(raw);
    [0, 1, 2].forEach((i) => { f[`l${i}`] = st.signatureLines[i] || ''; });
    Object.assign(f, { slogan: st.slogan, top: st.topLine, org: st.org, dept: st.dept, contact: st.contact, closing: st.closing, plainTop: String(st.plainTop), fontSize: st.fontSize, printWriter: st.printWriter, qrDefault: st.qrDefault, lineSpacing: st.lineSpacing, fontName: st.fontName });
    draw();
  };
  async function load() {
    try {
      const raw = await api.get('/api/settings/letters');
      if (!printOnly) f.next = String((await api.get('/api/letters/next-number')).next);
      show(raw);
    } catch (e) { error = e.message; draw(); }
  }
  async function run(fn) {
    busy = true; draw();
    try { await fn(); clearLetterSettings(); toast(s.saved, 'success'); } catch (e) { toast(s.actionFailed(e.message), 'error'); }
    busy = false; draw();
  }
  const printOptions = () => ({ fontSize: Math.round(f.fontSize), plainTop: Math.min(120, Math.max(0, parseInt(f.plainTop, 10) || 45)), printWriter: f.printWriter, qrDefault: f.qrDefault, lineSpacing: f.lineSpacing, fontName: f.fontName });
  function save() {
    if (printOnly) return run(async () => show(await api.put('/api/settings/letters', printOptions())));
    const next = parseInt(f.next.trim(), 10);
    return run(async () => {
      show(await api.put('/api/settings/letters', { signatureLines: [f.l0, f.l1, f.l2].map((x) => x.trim()).filter(Boolean), slogan: f.slogan }));
      show(await api.put('/api/settings/letters', { topLine: f.top, org: f.org, dept: f.dept, contact: f.contact, closing: f.closing, ...printOptions() }));
      if (next > 0) await api.put('/api/letters/next-number', { next });
    });
  }
  const text = (k, label, opts = {}) => {
    const i = h(opts.multiline ? 'textarea' : 'input', { type: 'text', placeholder: ' ', rows: 3, inputMode: opts.numeric ? 'numeric' : null });
    i.value = f[k];
    i.addEventListener('input', () => { f[k] = i.value; });
    return h('div', h(`label.field${opts.multiline ? '.multiline' : ''}`, i, h('span.field-label', label)), opts.hint ? h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, opts.hint) : null);
  };
  const imageRow = (kind, title, mime, b64, del) => h('div',
    h('div.muted', { style: { fontSize: '13px', marginBottom: '6px' } }, title),
    b64 ? h('div', { style: { height: '70px', border: '1px solid var(--border)', borderRadius: '8px', display: 'flex', alignItems: 'center', justifyContent: 'center', marginBottom: '6px' } }, h('img', { src: `data:${mime || 'image/png'};base64,${b64}`, alt: '', style: { maxHeight: '64px', maxWidth: '100%' } })) : null,
    h('div', { style: { display: 'flex', gap: '8px' } },
      Object.assign(button(s.chooseImage, { kind: 'outlined', icon: 'upload_outlined', onClick: async () => { const img = await readImage(); if (img) run(async () => show(await api.put(`/api/settings/letters/${kind}`, img))); } }), { disabled: busy }),
      b64 ? Object.assign(button(s.remove, { kind: 'text', onClick: () => run(async () => show(await del())) }), { disabled: busy }) : null));
  const seg = (options, value, onPick) => {
    const host = h('div.segmented');
    const drawSeg = (v) => put(host, ...options.map(([val, label, style]) => h(`button.seg${v === val ? '.on' : ''}`, { type: 'button', style, onclick: () => { onPick(val); drawSeg(val); } }, label)));
    drawSeg(value);
    return host;
  };
  const sw = (label, k) => { const cb = h('input', { type: 'checkbox' }); cb.checked = f[k]; cb.onchange = () => { f[k] = cb.checked; }; return h('label.switch-row', h('span', label), h('span.switch', cb, h('span.switch-track'))); };
  function printCard() {
    const size = h('b', `${s.letterFontSize}: ${Math.round(f.fontSize)} pt`);
    const range = h('input', { type: 'range', min: 10, max: 24, step: 1, value: f.fontSize, style: { width: '100%' } });
    range.oninput = () => { f.fontSize = Number(range.value); size.textContent = `${s.letterFontSize}: ${f.fontSize} pt`; };
    return sectionCard({
      title: s.letterPrintOptions, icon: 'print_outlined',
      children: [size, range, text('plainTop', s.letterPlainTop, { numeric: true }), sw(s.letterPrintWriter, 'printWriter'), sw(s.letterQrDefault, 'qrDefault'),
        h('div.muted', { style: { fontSize: '13px', margin: '8px 0 6px' } }, s.letterLineSpacing), seg(['narrow', 'normal', 'wide'].map((x) => [x, s.letterSpacingLabel(x)]), f.lineSpacing, (x) => { f.lineSpacing = x; }),
        h('div.muted', { style: { fontSize: '13px', margin: '8px 0 6px' } }, s.letterFont), seg([['amiri', 'Amiri — أميري', { fontFamily: 'Amiri' }], ['noto', 'Noto — نوتو', { fontFamily: 'Noto Sans Arabic' }]], f.fontName, (x) => { f.fontName = x; })],
    });
  }
  function draw() {
    if (error) return put(el, head(ctx, s.letterSettingsTitle), h('div.empty', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)));
    if (!st) return put(el, head(ctx, s.letterSettingsTitle), spinner());
    const saveBtn = Object.assign(button(s.save, { icon: 'check_rounded', onClick: save }), { disabled: busy });
    const section = ctx.params.section || null;
    const show = (name) => !section || section === name;
    put(el, head(ctx, s.letterSettingsTitle), printOnly ? pad(printCard(), h('div', saveBtn)) : pad(
      section ? null : h('div.muted', s.letterSettingsHint),
      show('general') ? sectionCard({ title: s.nextLetterNumber, icon: 'numbers_rounded', children: text('next', s.nextLetterNumber, { numeric: true }) }) : null,
      show('general') ? printCard() : null,
      !show('org') ? null : sectionCard({ title: s.letterheadTitle, icon: 'title_rounded', children: h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } },
        text('top', s.letterTopLine), text('org', s.letterOrg, { hint: s.letterOrgHint }), text('dept', s.letterDept), text('contact', s.letterContact, { multiline: true }),
        imageRow('logo-image', s.letterLogo, st.logoImageMime, st.logoImageBase64, () => api.del('/api/settings/letters/logo-image')),
        imageRow('header-image', s.letterHeaderImage, st.headerImageMime, st.headerImageBase64, () => api.del('/api/settings/letters/header-image')),
        imageRow('stamp-image', s.letterStamp, st.stampImageMime, st.stampImageBase64, () => api.del('/api/settings/letters/stamp-image'))) }),
      !show('sign') ? null : sectionCard({ title: s.signature, icon: 'draw_outlined', children: h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } }, text('closing', s.letterClosingField), [0, 1, 2].map((i) => text(`l${i}`, s.signatureLine(i + 1)))) }),
      !show('sign') ? null : sectionCard({ title: s.footerImage, icon: 'image_outlined', children: h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px' } }, text('slogan', s.sloganLabel),
        imageRow('footer-image', '', st.footerImageMime, st.footerImageBase64, () => api.del('/api/settings/letters/footer-image'))) }),
      h('div', saveBtn)));
  }
  draw();
  load();
}

function importPage(el, ctx, kind) {
  let data = null; let preview = null; let done = null; let file = null; let error = null; let busy = false; let withSettings = true;
  const access = kind === 'access';
  const pick = () => {
    const input = h('input', { type: 'file', accept: '.json' });
    input.onchange = async () => {
      const fl = input.files[0];
      if (!fl) return;
      busy = true; error = null; preview = null; done = null; file = fl.name; draw();
      try {
        let d;
        try { d = JSON.parse(await fl.text()); } catch { throw new Error(access ? s.notAnExport : s.actionFailed('JSON')); }
        if (access && (!d || (!Array.isArray(d.PDATA) && !Array.isArray(d.DDATA)))) throw new Error(s.notAnExport);
        data = d;
        preview = access ? await api.post('/api/letters/import', { data, dryRun: true }) : await api.post('/api/letters/import-html', { data, dryRun: true, settings: false });
      } catch (e) { error = e.message; }
      busy = false; draw();
    };
    input.click();
  };
  const run = async () => {
    busy = true; draw();
    try { done = access ? await api.post('/api/letters/import', { data, dryRun: false }) : await api.post('/api/letters/import-html', { data, dryRun: false, settings: withSettings }); if (!access) preview = null; } catch (e) { error = e.message; }
    busy = false; draw();
  };
  function draw() {
    const line = (k, v) => h('div', { style: { display: 'flex', padding: '2px 0' } }, h('span', { style: { flex: 1 } }, k), h('b', v == null ? '—' : String(v)));
    const pickBtn = Object.assign(button(access ? s.chooseJson : s.chooseBackupFile, { kind: 'outlined', icon: 'upload_file_rounded', onClick: pick }), { disabled: busy });
    let card = null;
    if (access && preview) {
      const p = preview;
      card = sectionCard({ title: s.importPreview, icon: 'fact_check_outlined', children: [
        line(s.importRows, `${p.letters} / ${p.sickLeaves}`), LETTER_TYPES.filter((t) => p.byType?.[t] != null).map((t) => line(s.letterTypeLabel(t), p.byType[t])),
        line(s.importNew, p.toImport), line(s.importAlready, p.alreadyImported), (p.invalid || 0) > 0 ? line(s.importUnreadable, p.invalid) : null,
        line(s.importDates, `${p.dateFrom ?? '-'} – ${p.dateTo ?? '-'}`), line(s.importNumbers, `${p.numberMin ?? '-'} – ${p.numberMax ?? '-'}`),
        line(s.importBlank, p.blankNumbers), line(s.importDuplicates, p.duplicateNumbers), (p.outlierNumbers || []).length ? line(s.importOutliers, p.outlierNumbers.join('، ')) : null, line(s.importNext, p.nextNumber),
        done ? h('b', { style: { color: 'var(--success)', display: 'block', marginTop: '8px' } }, s.importDone(done.imported || 0))
          : h('div', { style: { textAlign: 'end', marginTop: '12px' } }, Object.assign(button(s.importNow(p.toImport || 0), { icon: 'download_done_rounded', onClick: run }), { disabled: busy || !p.toImport })),
      ] });
    }
    if (!access && (done || preview)) {
      const p = done || preview;
      const cb = h('input', { type: 'checkbox' });
      cb.checked = withSettings;
      cb.onchange = () => { withSettings = cb.checked; };
      card = sectionCard({ title: done ? s.saved : s.importPreviewTitle, icon: done ? 'check_circle_rounded' : 'preview_outlined', children: [
        line(s.htmlImportLetters, done ? p.imported : p.toImport), Object.entries(p.byType || {}).map(([k, v]) => line(`   ${s.letterTypeLabel(k)}`, v)),
        line(s.htmlImportAlready, p.alreadyImported), line(s.htmlImportInvalidRows, p.invalid), p.dateFrom != null ? line(s.importDates, `${p.dateFrom} – ${p.dateTo}`) : null, line(s.nextLetterNumber, p.nextNumber),
        (p.duplicateNumbers || []).length ? h('div', { style: { color: 'var(--warning)', fontSize: '12.5px', marginTop: '6px' } }, s.htmlImportClashes(p.duplicateNumbers.join('، '))) : null,
        preview ? [p.hasSettings === true ? h('label.check-row', cb, h('span', s.htmlImportSettings)) : null,
          h('div', { style: { textAlign: 'end', marginTop: '8px' } }, Object.assign(button(s.bloodImportNow, { icon: 'download_done_rounded', onClick: run }), { disabled: busy || p.toImport === 0 }))] : null,
      ] });
    }
    put(el, head(ctx, access ? s.importAccessTitle : s.htmlImportTitle), pad(
      h('div.muted', access ? s.importAccessHint : s.htmlImportHint), h('div', pickBtn), file ? h('div.muted', file) : null,
      error ? h('div', { style: { color: 'var(--surgery)' } }, error) : null, busy ? spinner() : null, card));
  }
  draw();
}

