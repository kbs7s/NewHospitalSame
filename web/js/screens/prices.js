// The price list (price_list_screen.dart) and the insurance companies
// (insurers_screen.dart).
import { api, ApprovalPending } from '../api.js';
import { s, isArabic } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, field, toast, fab, emptyState, spinner } from '../ui.js';
import { money, state } from '../state.js';
import { statusBadge } from './patient_detail.js';
import { sentForApproval } from '../kit.js';
import { parseMoney, moneyInput } from './billing.js';

const BLOOD = ['RBC', 'WB', 'FFP', 'PLT', 'CRYO', 'XM'];

export function render(el, ctx) {
  return ctx.name === 'insurers' ? insurersPage(el, ctx) : pricesPage(el, ctx);
}

const sheetHead = (ctx, title) => (ctx.layer ? h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', title)) : null);

const switchRow = (label, checked) => {
  const cb = h('input', { type: 'checkbox' });
  cb.checked = checked;
  const row = h('label.switch-row', h('span', label), h('span.switch', cb, h('span.switch-track')));
  row.input = cb;
  return row;
};

const selectField = (label, options, value) => {
  const sel = h('select', options.map(([v, text]) => h('option', { value: v ?? '' }, text)));
  sel.value = value ?? '';
  const wrap = h('label.field.field-select', sel, h('span.field-label', label), h('span.field-caret', icon('expand_more', 20)));
  wrap.input = sel;
  return wrap;
};

function pricesPage(el, ctx) {
  let list = null;
  let error = null;
  const body = h('div');
  el.append(sheetHead(ctx, s.priceList) || '', h('div', { style: { maxWidth: '760px', margin: '0 auto', padding: '16px 16px 96px' } },
    button(s.insuranceCompanies, { kind: 'outlined', icon: 'health_and_safety_outlined', onClick: () => ctx.openScreen('insurers') }),
    h('div', { style: { marginTop: '12px' } }, body)),
  fab(s.addService, 'add_rounded', () => edit()));

  async function load() {
    try { list = await api.get('/api/billing/services', { includeInactive: 'true' }); error = null; } catch (e) { error = e.message; }
    draw();
  }

  function draw() {
    if (error) return put(body, h('div.empty', s.couldNotLoad(error)));
    if (!list) return put(body, spinner());
    if (!list.length) return put(body, h('div', { style: { height: '340px' } }, emptyState('sell_outlined', s.noServices, s.noServicesHint)));
    put(body, list.map((x) => {
      const links = [x.labTestId != null ? s.chargeForLabTest : null, x.radiologyExamId != null ? s.linkRadiologyExam : null,
        x.bloodComponent ? `${s.bloodBank}: ${s.component(x.bloodComponent)}` : null, x.operationName ? `${s.chargeForOperation}: ${x.operationName}` : null, x.category || null].filter(Boolean);
      return h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px' }, onclick: () => edit(x) },
        icon('sell_outlined', 24, x.active ? 'var(--brand)' : 'var(--text-faint)'),
        h('div', { style: { flex: 1, minWidth: 0 } },
          h('b', { style: { color: x.active ? null : 'var(--text-muted)' } }, x.name),
          !x.active ? h('div', statusBadge(s.inactive, 'neutral', { dense: true })) : links.length ? h('div.muted', { style: { fontSize: '12px' } }, links.join('  ·  ')) : null),
        h('b', { style: { width: '130px', textAlign: 'end', fontVariantNumeric: 'tabular-nums' } }, money(x.price)));
    }));
  }

  async function edit(existing) {
    let labTests = [];
    let radExams = [];
    try { labTests = await api.get('/api/lab/tests', { includeInactive: 'true' }); } catch { /* none */ }
    try { radExams = await api.get('/api/radiology/exams', { includeInactive: 'true' }); } catch { /* none */ }
    const cur = state.branding.currency;
    const name = field(s.serviceName, { value: existing?.name || '' });
    const price = field(s.price, { value: existing ? moneyInput(existing.price) : '', suffix: h('span.field-suffix', cur) });
    price.input.inputMode = 'decimal';
    const cats = [...new Set((list || []).map((x) => x.category).filter(Boolean))].sort();
    const category = field(s.priceCategory, { value: existing?.category || '', list: 'price-cats' });
    const lab = selectField(s.chargeForLabTest, [[null, s.noneOption], ...labTests.map((t) => [t.id, t.name])], labTests.some((t) => t.id === existing?.labTestId) ? existing.labTestId : null);
    const rad = radExams.length ? selectField(s.linkRadiologyExam, [[null, s.noneOption], ...radExams.map((e) => [e.id, isArabic() && e.nameAr ? e.nameAr : e.name])], radExams.some((e) => e.id === existing?.radiologyExamId) ? existing.radiologyExamId : null) : null;
    const blood = selectField(s.linkBloodComponent, [[null, s.noneOption], ...BLOOD.map((b) => [b, s.component(b)])], existing?.bloodComponent);
    const operation = field(s.chargeForOperation, { value: existing?.operationName || '' });
    const active = existing ? switchRow(s.showInList, existing.active) : null;
    const hint = (t) => h('div.muted', { style: { fontSize: '12px', marginTop: '-6px' } }, t);
    const ok = await dialog({
      title: existing ? s.editService : s.addService,
      content: () => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '14px', paddingTop: '6px', width: '420px', maxWidth: '100%' } },
        name, price, category, hint(s.priceCategoryHint), h('datalist', { id: 'price-cats' }, cats.map((c) => h('option', { value: c }))),
        lab, rad, blood, operation, hint(s.operationTypeHint), active),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
    });
    if (!ok) return;
    const n = name.input.value.trim();
    const p = parseMoney(price.input.value);
    if (!n || p == null) { toast(s.nameAndPriceRequired, 'warning'); return; }
    const num = (sel) => (sel && sel.input.value ? Number(sel.input.value) : null);
    const labTestId = num(lab);
    const radiologyExamId = num(rad);
    const bloodComponent = blood.input.value || null;
    const op = operation.input.value.trim() || null;
    const cat = category.input.value.trim() || null;
    const links = {
      labTestId, operationName: op, category: cat,
      ...(radiologyExamId != null || existing?.radiologyExamId != null ? { radiologyExamId } : {}),
      ...(bloodComponent != null || existing?.bloodComponent != null ? { bloodComponent } : {}),
    };
    try {
      if (!existing) await api.post('/api/billing/services', { name: n, price: p, ...links });
      else {
        const same = labTestId === (existing.labTestId ?? null) && op === (existing.operationName ?? null) && cat === (existing.category ?? null)
          && radiologyExamId === (existing.radiologyExamId ?? null) && bloodComponent === (existing.bloodComponent ?? null);
        await api.put(`/api/billing/services/${existing.id}`, {
          ...(n !== existing.name ? { name: n } : {}), ...(p !== existing.price ? { price: p } : {}),
          ...(active.input.checked !== existing.active ? { active: active.input.checked } : {}), ...(same ? {} : links),
        });
      }
      load();
    } catch (e) {
      if (e instanceof ApprovalPending) sentForApproval(); else toast(s.couldNotSave(e.message), 'error');
    }
  }

  draw();
  load();
}

function insurersPage(el, ctx) {
  let items = null;
  const body = h('div', { style: { maxWidth: '760px', margin: '0 auto', padding: '16px 16px 96px', width: '100%' } });
  el.append(sheetHead(ctx, s.insuranceCompanies) || '', body, fab(s.addInsuranceCompany, 'add_rounded', () => edit()));
  const save = async (fn) => { try { await fn(); load(); } catch (e) { toast(s.couldNotSave(e.message), 'error'); } };
  async function load() {
    try { items = await api.get('/api/billing/insurers', { includeInactive: 'true' }); } catch { items = []; }
    draw();
  }
  async function edit(existing) {
    const name = field(s.name, { value: existing?.name || '' });
    const ok = await dialog({
      title: existing ? s.edit : s.addInsuranceCompany,
      content: () => h('div', { style: { paddingTop: '6px', width: '360px', maxWidth: '100%' } }, name),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.save, { onClick: () => close(true) })],
    });
    const v = name.input.value.trim();
    if (!ok || !v) return;
    save(() => (existing ? api.put(`/api/billing/insurers/${existing.id}`, { name: v }) : api.post('/api/billing/insurers', { name: v })));
  }
  function draw() {
    if (!items) return put(body, spinner());
    if (!items.length) return put(body, h('div', { style: { height: '340px' } }, emptyState('health_and_safety_outlined', s.noInsuranceCompanies)));
    put(body, items.map((i) => {
      const cb = h('input', { type: 'checkbox' });
      cb.checked = i.active;
      cb.onchange = () => save(() => api.put(`/api/billing/insurers/${i.id}`, { active: cb.checked }));
      return h('div.card.list-tile', { style: { cursor: 'pointer', marginBottom: '8px' }, onclick: (e) => { if (!e.target.closest('.switch')) edit(i); } },
        icon('health_and_safety_outlined', 24, i.active ? 'var(--brand)' : 'var(--text-faint)'),
        h('span', { style: { flex: 1, color: i.active ? null : 'var(--text-muted)' } }, i.name),
        h('label.switch', cb, h('span.switch-track')));
    }));
  }
  draw();
  load();
}
