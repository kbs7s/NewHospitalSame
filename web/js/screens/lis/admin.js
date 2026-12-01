// Settings, roles & audit: the lab's identity and A4 report (header,
// layout, signatories, quick remarks), who may verify and who may release
// results, and the lab's audit trail.
import { api } from '../../api.js';
import { s } from '../../i18n.js';
import { h, put, field, button, toast, spinner } from '../../ui.js';
import { sectionCard } from '../patient_detail.js';
import { labSettings } from '../../lab_model.js';
import { tr, card, table, when } from './common.js';

function a4Settings(L) {
    let settings = L.a4;
    const st = { ...settings.raw };
    const admin = true;
    const texts = ['labName', 'labNameAr', 'subtitle', 'address', 'phone', 'director', 'directorTitle', 'tech', 'techTitle', 'footerNote'];
    const view = h('div');
    const f = (k, label, { width = 300, lines } = {}) => {
      const val = k === 'footerNote' ? settings.footerNote : k === 'remarks' ? settings.remarks.join('\n') : ['letterheadMm', 'marginTop', 'marginBottom', 'marginSide'].includes(k) ? String(settings[k]) : (st[k] || '');
      const fl = field(label, { value: val, multiline: !!lines, rows: lines });
      fl.input.addEventListener('input', () => { st[k] = fl.input.value; });
      return h('div', { style: { width: `${width}px`, maxWidth: '100%' } }, fl);
    };
    const paint = () => {
      const S = labSettings(st);
      const seg = (opts, cur, on) => h('div.segmented', opts.map(([v, label]) => h(`button.seg${cur === v ? '.on' : ''}`, { type: 'button', onclick: () => on(v) }, label)));
      const sw = (k, label) => { const cb = h('input', { type: 'checkbox' }); cb.checked = S[k]; cb.onchange = () => { st[k] = cb.checked; }; return h('label.switch-row', h('span', label), h('span.switch', cb, h('span.switch-track'))); };
      const slider = h('input', { type: 'range', min: 0.8, max: 1.3, step: 0.05, value: S.fontScale, style: { flex: 1 } });
      const scaleLabel = h('span', `${s.labFontScale}: ${Math.round(S.fontScale * 100)}%`);
      slider.oninput = () => { st.fontScale = Number(slider.value); scaleLabel.textContent = `${s.labFontScale}: ${Math.round(st.fontScale * 100)}%`; };
      view.replaceChildren(
        sectionCard({ title: s.labReportHeader, icon: 'title_rounded', children: [
          seg([[false, s.labHeaderDigital], [true, s.labHeaderPreprinted]], S.letterhead, (v) => { st.headerMode = v ? 'letterhead' : 'digital'; paint(); }),
          h('div.chips', { style: { marginTop: '12px', gap: '10px' } }, S.letterhead ? f('letterheadMm', s.labTopSpaceMm, { width: 200 }) : [f('labName', s.labNameEn), f('labNameAr', s.labNameAr), f('subtitle', s.labSubtitle), f('address', s.address), f('phone', s.phone)]),
        ] }),
        sectionCard({ title: s.labLayout, icon: 'straighten_rounded', children: [
          h('div.chips', { style: { gap: '10px' } }, f('marginTop', s.labMarginTop, { width: 160 }), f('marginBottom', s.labMarginBottom, { width: 160 }), f('marginSide', s.labMarginSide, { width: 160 })),
          h('div', { style: { display: 'flex', alignItems: 'center', gap: '12px', margin: '12px 0' } }, scaleLabel, slider),
          seg([['compact', s.labDensity('compact')], ['normal', s.labDensity('normal')], ['relaxed', s.labDensity('relaxed')]], S.rowDensity, (v) => { st.rowDensity = v; paint(); }),
          sw('showGraph', s.labShowGraph), sw('showFlags', s.labShowFlags), sw('includeEmpty', s.labIncludeEmpty),
        ] }),
        sectionCard({ title: s.labSignatories, icon: 'draw_outlined', children: [h('div.chips', { style: { gap: '10px' } }, f('tech', s.labTechName), f('techTitle', s.labTechTitle), f('director', s.labDirectorName), f('directorTitle', s.labDirectorTitle), f('footerNote', s.labFooterNote, { width: 620 }))] }),
        sectionCard({ title: s.labQuickRemarks, icon: 'comment_outlined', children: [f('remarks', s.labQuickRemarksHint, { width: 620, lines: 5 })] }),
        admin ? h('div', button(s.save, { icon: 'save_outlined', onClick: async () => {
          const out = { ...st };
          for (const k of ['letterheadMm', 'marginTop', 'marginBottom', 'marginSide']) if (out[k] != null) out[k] = Number(out[k]) || labSettings({})[k];
          out.headerMode = out.headerMode === 'letterhead' ? 'letterhead' : 'digital';
          if (typeof out.remarks === 'string') out.remarks = out.remarks.split('\n').map((x) => x.trim()).filter(Boolean);
          for (const k of texts) if (out[k] != null) out[k] = String(out[k]).trim();
          try { settings = labSettings(await api.put('/api/lab/settings', out)); L.a4 = settings; toast(s.saved, 'success'); } catch (e) { toast(s.couldNotSave(e.message), 'error'); }
        } })) : null);
    };
    paint();
    return view;

}

function roles(L) {
  const host = h('div', spinner());
  const admin = L.user.role === 'Admin';
  (async () => {
    let users = [];
    if (admin) { try { users = (await api.get('/api/users')).filter((u) => ['Lab', 'Admin'].includes(u.role) && !u.disabled); } catch { /* none */ } }
    const st = L.lis;
    const pick = (key, label, hint) => {
      const chosen = new Set(st[key] || []);
      const box = h('div.lis-userlist', users.length ? users.map((u) => {
        const cb = h('input', { type: 'checkbox', disabled: !admin });
        cb.checked = chosen.has(u.username);
        cb.onchange = () => { if (cb.checked) chosen.add(u.username); else chosen.delete(u.username); };
        return h('label.lis-check-inline', cb, h('span', `${u.username}${u.fullName ? ` — ${u.fullName}` : ''} (${u.role})`));
      }) : h('div.lis-sub', (st[key] || []).join('، ') || tr('Every lab user', 'كل مستخدمي المختبر')));
      return { el: h('div.lis-field.wide', h('span', label), h('div.lis-sub', hint), box), get: () => [...chosen] };
    };
    const ap = pick('approvers', tr('May approve & release results (lab director, pathologists)', 'يحق لهم اعتماد وإصدار النتائج (مدير المختبر، الأطباء الاختصاصيون)'), tr('None ticked: every lab user may release.', 'إذا لم يُحدد أحد: يحق لكل مستخدمي المختبر الإصدار.'));
    const ve = pick('verifiers', tr('May verify results technically (senior technologists)', 'يحق لهم التحقق الفني (الفنيون الأقدم)'), tr('None ticked: every lab user may verify. Approvers may always verify.', 'إذا لم يُحدد أحد: يحق للجميع التحقق. ويحق للمعتمدين التحقق دائماً.'));
    put(host, card(tr('Roles: verification & release (RBAC)', 'الصلاحيات: التحقق والإصدار'), {
      sub: tr(`You: ${L.lis.canVerify ? 'may verify' : 'may not verify'}, ${L.lis.canRelease ? 'may release' : 'may not release'}`, `أنت: ${L.lis.canVerify ? 'يحق لك التحقق' : 'لا يحق لك التحقق'}، ${L.lis.canRelease ? 'يحق لك الإصدار' : 'لا يحق لك الإصدار'}`),
    }, ap.el, ve.el,
    admin ? h('button.lis-btn.blue', { type: 'button', onclick: async () => {
      try { L.lis = await api.put('/api/lis/settings', { approvers: ap.get(), verifiers: ve.get() }); toast(tr('Saved', 'تم الحفظ'), 'success'); } catch (e) { toast(e.message, 'error'); }
    } }, tr('Save roles', 'حفظ الصلاحيات')) : h('div.lis-sub', tr('Only Admin changes these.', 'المدير فقط يغيّر هذه الصلاحيات.'))));
  })();
  return host;
}

function auditTrail() {
  let rows = null;
  let q = '';
  const host = h('div');
  const load = async () => { try { rows = await api.get('/api/lis/audit', { q: q || null, limit: '400' }); } catch (e) { rows = []; toast(e.message, 'error'); } draw(); };
  function draw() {
    const search = h('input.box', { type: 'search', placeholder: tr('Search action, user or details…', 'ابحث بالإجراء أو المستخدم أو التفاصيل...'), value: q });
    search.addEventListener('keydown', (e) => { if (e.key === 'Enter') { q = search.value.trim(); load(); } });
    put(host, card(tr('Immutable clinical audit trail (ISO 15189)', 'سجل التدقيق السريري الثابت (ISO 15189)'), {
      sub: tr('Every registration, result, verification, critical read-back, amendment and stock movement is written here', 'يُسجّل هنا كل تسجيل ونتيجة وتحقق وإبلاغ حرج وتعديل وحركة مخزون'),
      actions: rows ? h('span.lis-badge.slate', tr(`${rows.length} events`, `${rows.length} حدث`)) : null,
    }, h('div.lis-toolbar', search),
    rows == null ? spinner() : table([tr('Timestamp', 'الوقت'), tr('User & role', 'المستخدم والدور'), tr('Action', 'الإجراء'), tr('Record / details', 'السجل / التفاصيل')],
      rows.map((a) => [h('span.lis-mono', when(a.at)), h('div', h('b', a.username), h('div.lis-sub', a.role || '')), h('span.lis-badge.slate.lis-mono', a.action), h('span', a.details || '')]),
      { empty: tr('No events', 'لا توجد أحداث') })));
  }
  draw();
  load();
  return host;
}

export function page(L) {
  return h('div.lis-stack',
    card(tr('Laboratory identity & A4 report signatories', 'هوية المختبر وتواقيع تقرير A4'), null, a4Settings(L)),
    roles(L),
    auditTrail());
}
