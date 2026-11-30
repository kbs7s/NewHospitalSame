// A new invoice or an edit (invoice_form_screen.dart): the price list to
// pick from, the lines, discount and insurance, the cash box, a live
// preview of the slip on a wide screen, and save / print / pay / finalise.
import { api, ApprovalPending } from '../api.js';
import { s, isArabic, fmtDate } from '../i18n.js';
import { h, put, icon, iconButton, button, dialog, toast, spinner } from '../ui.js';
import { money, state, hospitalName, logoUrl } from '../state.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { chip, sentForApproval } from '../kit.js';
import { serverErrorText } from '../server_errors.js';
import { parseMoney, moneyInput } from './billing.js';
import { printInvoice } from '../print/billing.js';
import * as H from '../print/house.js';
import { page, previewOf, PAPER } from '../print/engine.js';

const decimals = () => state.branding.currencyDecimals || 0;
const tr = (en, ar) => (isArabic() ? ar : en);

export function render(el, ctx) {
  const p = ctx.params;
  const e = p.existing || null;
  const isOutside = !!p.outside || !!e?.isOutside;
  const plainNew = !e;
  const takesCash = !e;
  const lines = [];
  const line = (o = {}) => ({ id: null, serviceId: null, qty: 1, auto: false, autoEdited: false, description: '', price: '', ...o });
  for (const [d, price, sid] of p.initialItems || []) lines.push(line({ serviceId: sid, description: d, price: moneyInput(price) }));
  const f = { discount: '', discountReason: '', notes: '', query: '', policy: '', share: '', received: '' };
  let showDiscount = false;
  let insured = false;
  let insurerId = null;
  if (e) {
    for (const i of e.items || []) lines.push(line({ id: i.id, serviceId: i.serviceId, qty: i.qty || 1, auto: !!i.auto, autoEdited: !!i.autoEdited, description: i.description, price: moneyInput(i.unitPrice) }));
    if (e.discount > 0) { f.discount = moneyInput(e.discount); f.discountReason = e.discountReason || ''; showDiscount = true; }
    f.notes = e.notes || '';
    if (e.insuranceCompanyId != null) { insured = true; insurerId = e.insuranceCompanyId; f.policy = e.policyNumber || ''; f.share = moneyInput(e.insuranceShare || 0); }
  }
  let services = null;
  let insurers = [];
  let settings = { discountLimitPct: 0 };
  let patient = p.patient || null;
  let deposit = 0;
  let category; // undefined = all
  let busy = false;
  let error = null;
  const requestIds = new Set();
  const isAdmin = state.user?.role === 'Admin';

  // ---- sums
  const lineTotal = (l) => { const v = parseMoney(l.price); return v == null ? null : v * l.qty; };
  const subtotal = () => lines.reduce((a, l) => a + (lineTotal(l) || 0), 0);
  const discountValue = () => (showDiscount ? parseMoney(f.discount) || 0 : 0);
  const total = () => Math.max(0, subtotal() - discountValue());
  const shareValue = () => (insured ? parseMoney(f.share) || 0 : 0);
  const due = () => Math.max(0, total() - shareValue());
  const receivedValue = () => parseMoney(f.received) || 0;

  const head = h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }),
    h('h1', !e ? (isOutside ? `${s.newInvoice} · ${s.outsidePatient}` : s.newInvoice) : `${s.editInvoice} · ${e.number}`));
  const body = h('div');
  el.append(head, body);

  // Live pieces refreshed as the person types (the inputs keep their focus).
  const live = { totals: null, due: [], change: null, changeLabel: null, preview: null, error: [], buttons: [] };

  async function load() {
    try { services = await api.get('/api/billing/services'); } catch { services = []; }
    try { insurers = await api.get('/api/billing/insurers'); } catch { /* none */ }
    try { settings = await api.get('/api/money/settings'); } catch { /* defaults */ }
    if (!isOutside && p.pid) {
      if (!patient && !e) { try { patient = await api.get(`/api/patients/${encodeURIComponent(p.pid)}`); } catch { /* the name is enough */ } }
      try { deposit = (await api.get(`/api/money/patients/${encodeURIComponent(p.pid)}/account`)).depositBalance || 0; } catch { /* older server */ }
    }
    draw();
  }

  // ---- the pieces
  function headerCard() {
    const o = p.outside;
    const name = o?.name || p.patientName || e?.patientName || patient?.pName || p.pid;
    const doctor = e?.patientDoctor || patient?.doctorName;
    const room = e?.patientRoom || patient?.roomNumber;
    const floor = e?.patientFloor ?? patient?.floor;
    const admitted = isOutside ? null : (e?.admittedAt || patient?.timeIn);
    const insurer = insured ? insurers.find((i) => i.id === insurerId)?.name : null;
    const fact = (ic, label, value) => (!value ? null : h('span.inv-fact', icon(ic, 16, 'var(--text-faint)'), h('span', h('span.muted', `${label}: `), h('b', value))));
    return h('div.card.card-pad', { style: { padding: '20px' } },
      h('div', { style: { display: 'flex', alignItems: 'center', gap: '12px' } },
        h('span.room-avatar', { style: { background: 'var(--brand-soft)', color: 'var(--brand)', borderRadius: '50%' } }, icon(isOutside ? 'directions_walk_rounded' : 'person_outline_rounded', 22)),
        h('b', { style: { flex: 1, minWidth: 0, fontSize: '18px', fontWeight: 800 } }, name),
        isOutside ? statusBadge(s.outsidePatient, 'warning', { dense: true }) : null,
        e?.isOpen ? statusBadge(s.openInvoiceTag, 'brand', { dense: true }) : null),
      h('div.inv-facts',
        !isOutside ? fact('badge_outlined', s.fileNumber, e?.pid || p.pid) : null,
        fact('phone_outlined', s.phone, p.outside?.phone || (isOutside ? e?.patientPhone : null)),
        fact('medical_services_outlined', s.doctor, doctor),
        room ? fact('bed_outlined', s.room, s.roomFloorShort(room, floor)) : null,
        fact('login_rounded', s.admittedOn, admitted ? fmtDate(admitted) : null),
        fact('health_and_safety_outlined', s.insuranceCompany, insurer)));
  }

  function pickerCard() {
    const all = services || [];
    const cats = [...new Set(all.map((x) => x.category || ''))].sort();
    const hasCats = cats.some((x) => x);
    const listHost = h('div');
    const drawList = () => {
      const q = f.query.trim().toLowerCase();
      const shown = all.filter((x) => !q || x.name.toLowerCase().includes(q)).filter((x) => category === undefined || (x.category || '') === category);
      put(listHost, ...(services == null ? [spinner()] : !all.length ? [h('div.faint', { style: { fontSize: '13px' } }, s.noServicesHint)]
        : shown.map((x) => h('button.inv-price', { type: 'button', onclick: () => { lines.push(line({ serviceId: x.id, description: x.name, price: moneyInput(x.price) })); draw(); } },
          icon('add_circle_outline_rounded', 20, 'var(--brand)'), h('span', { style: { flex: 1, minWidth: 0 } }, x.name), h('b.num', money(x.price))))));
    };
    const search = h('label.field.has-prefix.dense', h('span.field-prefix', icon('search_rounded', 22)), h('input', { type: 'text', placeholder: s.searchPricesHint, value: f.query, oninput: (ev) => { f.query = ev.target.value; drawList(); } }));
    drawList();
    return sectionCard({
      title: s.priceList, icon: 'sell_outlined',
      children: [
        search,
        hasCats ? h('div.chips', { style: { marginTop: '8px' } }, [undefined, ...cats].map((c) => chip(c === undefined ? s.allCategories : (c || s.otherCategory), category === c, () => { category = c; draw(); }))) : null,
        h('div', { style: { marginTop: '8px' } }, listHost),
        button(s.otherItem, { kind: 'text', icon: 'edit_note_rounded', onClick: () => { lines.push(line()); draw(); } }),
      ],
    });
  }

  function linesCard() {
    const helper = (l) => {
      const parts = [l.qty > 1 ? `× ${l.qty}` : null, l.auto ? (l.autoEdited ? `${s.autoLine} · ${s.autoEditedLine}` : s.autoLine) : null].filter(Boolean);
      return parts.length ? h('div', { style: { fontSize: '12px', fontWeight: 700, color: l.auto ? 'var(--brand)' : 'var(--text-muted)', marginTop: '2px' } }, parts.join('  ·  ')) : null;
    };
    const input = (label, value, onInput, opts = {}) => {
      const i = h('input', { type: 'text', placeholder: ' ', inputMode: opts.decimal ? 'decimal' : undefined });
      i.value = value;
      i.addEventListener('input', () => onInput(i.value));
      return h(`label.field.dense${opts.suffix ? '.has-suffix' : ''}`, i, h('span.field-label', label), opts.suffix ? h('span.field-suffix', opts.suffix) : null);
    };
    const notes = h('label.field.multiline.dense', h('textarea', { rows: 1, placeholder: ' ', oninput: (ev) => { f.notes = ev.target.value; } }), h('span.field-label', s.noteOptional));
    notes.querySelector('textarea').value = f.notes;
    const cell = (value, onInput, opts = {}) => {
      const i = h('input.box.dense', { type: 'text', inputMode: opts.decimal ? 'decimal' : undefined, style: opts.decimal ? { textAlign: 'center' } : null });
      i.value = value;
      i.addEventListener('input', () => onInput(i.value));
      return i;
    };
    return sectionCard({
      title: tr('Services on the invoice', 'جدول الخدمات الطبية في الفاتورة'), icon: 'receipt_long_outlined',
      trailing: button(s.otherItem, { kind: 'tonal', small: true, icon: 'add_rounded', onClick: () => { lines.push(line()); draw(); } }),
      children: [
        h('div.rx-table-wrap', h('table.rx-table',
          h('thead', h('tr', ['#', tr('Service', 'الخدمة الطبية'), s.price, tr('Total', 'المجموع'), ''].map((x) => h('th', x)))),
          h('tbody', !lines.length
            ? h('tr', h('td.rx-empty', { colSpan: 5 }, tr('No services yet — pick from the quick list.', 'لم تُضف خدمات بعد. اختر من دليل الخدمات السريعة.')))
            : lines.map((l, i) => h('tr',
              h('td.muted', { style: { width: '28px', textAlign: 'center' } }, String(i + 1)),
              h('td', cell(l.description, (v) => { l.description = v; refresh(); }), helper(l)),
              h('td', { style: { width: '140px' } }, cell(l.price, (v) => { l.price = v; refresh(); }, { decimal: true })),
              h('td.rx-line-total', { dataset: { lineSum: i } }, '—'),
              h('td', { style: { width: '44px' } }, iconButton('delete_outline_rounded', { title: s.remove, onClick: () => { lines.splice(i, 1); draw(); } }))))))),
        h('div', { style: { marginTop: '12px' } }, notes),
      ],
    });
  }

  function cashBox() {
    const unit = 10 ** decimals();
    const recv = h('input', { type: 'text', inputMode: 'decimal', placeholder: ' ' });
    recv.value = f.received;
    recv.addEventListener('input', () => { f.received = recv.value; refresh(); });
    const set = (v) => { f.received = moneyInput(v); recv.value = f.received; refresh(); };
    live.changeLabel = h('span.muted', { style: { flex: 1, fontWeight: 700 } });
    live.change = h('b', { style: { fontSize: '20px', fontWeight: 800 } });
    return h('div.inv-cash',
      h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px' } }, h('span.title-bar', { style: { background: 'var(--success)' } }), h('b', s.cashReceived)),
      h('label.field.dense.has-suffix', { style: { marginTop: '10px' } }, recv, h('span.field-label', s.cashReceived), h('span.field-suffix', state.branding.currency)),
      h('div.chips', { style: { marginTop: '8px' } },
        h('button.chip', { type: 'button', onclick: () => set(due()) }, s.cashExact),
        [10000, 25000, 50000].map((v) => h('button.chip', { type: 'button', onclick: () => set(v * unit) }, moneyInput(v * unit)))),
      h('div', { style: { display: 'flex', alignItems: 'center', marginTop: '10px' } }, live.changeLabel, live.change));
  }

  function totalsCard() {
    const t = (label, key, opts = {}) => {
      const i = h('input', { type: 'text', placeholder: ' ', inputMode: opts.decimal ? 'decimal' : undefined, dir: opts.ltr ? 'ltr' : undefined });
      i.value = f[key];
      i.addEventListener('input', () => { f[key] = i.value; if (opts.live !== false) refresh(); });
      return h(`label.field.dense${opts.suffix ? '.has-suffix' : ''}`, i, h('span.field-label', label), opts.suffix ? h('span.field-suffix', opts.suffix) : null);
    };
    const cur = state.branding.currency;
    live.totals = h('div');
    const dueEl = h('div', { style: { fontSize: '30px', fontWeight: 800 } });
    live.due.push(dueEl);
    let discount = null;
    if (showDiscount) {
      discount = [
        h('div', { style: { display: 'flex', gap: '4px', alignItems: 'flex-start' } },
          h('div', { style: { flex: 1 } }, t(s.discount, 'discount', { decimal: true, suffix: cur }),
            isAdmin ? null : h('div.muted', { style: { fontSize: '12px', marginTop: '3px' } }, s.discountOverLimit(settings.discountLimitPct || 0))),
          iconButton('close_rounded', { title: s.remove, size: 18, onClick: () => { showDiscount = false; f.discount = ''; f.discountReason = ''; draw(); } })),
        h('div', { style: { marginTop: '8px' } }, t(s.discountReason, 'discountReason', { live: false })),
      ];
    } else if (!plainNew) discount = button(s.addDiscount, { kind: 'text', icon: 'percent_rounded', onClick: () => { showDiscount = true; draw(); } });
    let insurance = null;
    if (!plainNew) {
      const sw = h('input', { type: 'checkbox' });
      sw.checked = insured;
      sw.onchange = () => { insured = sw.checked; draw(); };
      let rest = null;
      if (insured) {
        if (!insurers.length) rest = h('div', { style: { color: 'var(--warning)', fontSize: '13px' } }, s.noInsuranceCompanies);
        else {
          const sel = h('select', h('option', { value: '' }, ''), insurers.map((i) => h('option', { value: i.id }, i.name)));
          sel.value = insurers.some((i) => i.id === insurerId) ? String(insurerId) : '';
          sel.onchange = () => { insurerId = sel.value ? Number(sel.value) : null; draw(); };
          rest = [
            h('label.field.field-select.dense', sel, h('span.field-label', s.insuranceCompany), h('span.field-caret', icon('expand_more', 20))),
            h('div', { style: { marginTop: '8px' } }, t(s.policyNumber, 'policy', { ltr: true, live: false })),
            h('div', { style: { marginTop: '8px' } }, t(s.insuranceShare, 'share', { decimal: true, suffix: cur })),
            h('div.chips', { style: { marginTop: '6px' } }, [50, 80, 100].map((pct) => h('button.chip', { type: 'button', onclick: () => { f.share = moneyInput(Math.floor((total() * pct) / 100)); draw(); } }, `${pct}%`))),
          ];
        }
      }
      insurance = [h('hr.divider'), h('label.switch-row', h('b', s.insurance), h('span.switch', sw, h('span.switch-track'))), rest];
    }
    const summary = h('div.inv-summary',
      h('div.inv-row', h('span.muted', tr('Services', 'عدد الخدمات المحددة')), h('b.num', String(lines.length))),
      h('div.inv-row', h('span.muted', s.subtotal), h('b.num', { dataset: { k: 'subtotal' } })),
      h('div', { style: { marginTop: '6px' } }, discount),
      insurance,
      h('hr.divider'),
      live.totals,
      h('div.muted', { style: { fontSize: '13px', marginTop: '8px' } }, s.amountDue),
      dueEl);
    return sectionCard({
      title: s.total, icon: 'calculate_outlined',
      children: takesCash ? h('div.inv-totals-grid', summary, cashBox()) : summary,
    });
  }

  function receipt() {
    const name = p.outside?.name || p.patientName || e?.patientName || patient?.pName || p.pid;
    const hs = H.hs(PAPER.slip);
    const accent = H.MONEY;
    const recv = receivedValue();
    const pageEl = page({
      size: PAPER.slip, margin: 4,
      children: [
        H.header({ hospital: hospitalName(), logo: logoUrl(), badge: s.newInvoice, sub: s.printSubBilling, accent, s: hs }),
        H.card([[s.patientName, name], isOutside ? null : [s.patientId, p.pid]].filter(Boolean), hs),
        H.table({
          headers: ['#', s.description, s.price], widths: ['1fr', '7fr', '3fr'], numeric: [2], accent, s: hs,
          rows: lines.map((l, i) => [String(i + 1), l.description, money((parseMoney(l.price) || 0) * l.qty)]),
        }),
        H.totals([
          discountValue() > 0 ? [s.discount, `- ${money(discountValue())}`] : null,
          recv > 0 ? [s.cashReceived, money(recv)] : null,
          recv > 0 ? [recv >= due() ? s.cashChange : s.cashStillDue, money(Math.abs(recv - due()))] : null,
        ].filter(Boolean), hs, { accent, strong: [s.amountDue, money(due())], width: '100%' }),
      ],
    });
    return pageEl;
  }

  function buttonList() {
    const open = !!e?.isOpen;
    const disabled = busy || !lines.length;
    const b = (label, ic, onClick, kind = 'outlined') => { const x = button(label, { kind, icon: ic, onClick }); x.disabled = disabled; return x; };
    const list = [];
    if (!e) {
      const clear = button(s.clearForm, { kind: 'text', icon: 'restart_alt_rounded', onClick: () => { lines.length = 0; Object.assign(f, { discount: '', discountReason: '', notes: '', received: '' }); showDiscount = false; error = null; draw(); } });
      clear.disabled = busy || !lines.length;
      list.push(clear);
      if (!isOutside) {
        const req = button(requestIds.size ? `${s.chargeRequest} (${requestIds.size})` : s.chargeRequest, { kind: 'outlined', icon: 'request_quote_outlined', onClick: loadRequests });
        req.disabled = busy;
        list.push(req);
      }
    }
    if (open) list.push(b(s.finalise, 'lock_outline_rounded', () => act('finalise')));
    else if (e) list.push(b(s.takePayment, 'payments_outlined', () => act('pay')));
    list.push(b(!e ? s.saveNoPrint : s.save, 'save_outlined', () => act('save')));
    list.push(b(s.saveAndPrint, 'print_rounded', () => act('print'), 'primary'));
    return list;
  }

  const errorLine = () => { const x = h('div', { style: { color: 'var(--surgery)', fontSize: '12.5px' } }); live.error.push(x); return x; };
  const buttonsCard = () => h('div.card.card-pad', errorLine(), h('div.inv-buttons', buttonList()));

  function bottomBar() {
    const dueEl = h('div', { style: { fontSize: '20px', fontWeight: 800 } });
    live.due.push(dueEl);
    return h('div.inv-bottom', h('div', { style: { minWidth: 0 } }, errorLine(), h('div.muted', { style: { fontSize: '12px' } }, s.amountDue), dueEl), h('div.inv-buttons', buttonList()));
  }

  // ---- refresh the numbers, the cash change and the preview
  function refresh() {
    body.querySelectorAll('[data-k="subtotal"]').forEach((x) => { x.textContent = money(subtotal()); });
    body.querySelectorAll('[data-line-sum]').forEach((x) => { const v = lineTotal(lines[+x.dataset.lineSum] || {}); x.textContent = v == null ? '—' : money(v); });
    if (live.totals) {
      put(live.totals, 
        discountValue() > 0 ? h('div.inv-row', h('span.muted', s.discount), h('span', `- ${money(discountValue())}`)) : null,
        shareValue() > 0 ? h('div.inv-row', h('span.muted', s.insuranceShare), h('span', `- ${money(shareValue())}`)) : null,
        deposit > 0 && !plainNew ? h('div.inv-row', h('span.muted', s.onDeposit), h('b.num', { style: { color: 'var(--success)' } }, money(deposit))) : null);
    }
    live.due.forEach((x) => { x.textContent = money(due()); });
    if (live.change) {
      const recv = receivedValue();
      const change = recv - due();
      live.changeLabel.textContent = change >= 0 ? s.cashChange : s.cashStillDue;
      live.change.textContent = recv === 0 ? '—' : money(Math.abs(change));
      live.change.style.color = change >= 0 ? 'var(--success)' : 'var(--surgery)';
    }
    live.error.forEach((x) => { x.textContent = error || ''; x.hidden = !error; });
    if (live.preview) put(live.preview, previewOf(receipt()));
  }

  function draw() {
    live.due = [];
    live.error = [];
    live.change = null;
    live.preview = null;
    const width = window.innerWidth;
    if (width >= 1100) {
      // The accounts program's desk: the buttons on top; the patient, the
      // services and the totals; beside them the live receipt and the
      // quick list of services.
      live.preview = h('div.print-preview-host');
      const enlarge = () => dialog({ wide: true, title: tr('Receipt (150 × 100 mm)', 'سند القبض (150 × 100 ملم)'), content: () => h('div', { style: { width: '760px', maxWidth: '100%' } }, previewOf(receipt())), actions: (close) => [button(s.close || tr('Close', 'إغلاق'), { kind: 'text', onClick: () => close() })] });
      put(body, h('div.inv-desk',
        buttonsCard(),
        h('div.inv-desk-cols',
          h('div.inv-desk-main', headerCard(), linesCard(), totalsCard()),
          h('div.inv-desk-side',
            h('div.card.inv-live',
              h('div.inv-live-head', h('span.inv-live-dot'), h('b', tr('Live receipt (150 × 100 mm)', 'المعاينة الحية لسند القبض (150×100 ملم)')), h('span', { style: { flex: 1 } }),
                button(tr('Enlarge', 'تكبير'), { kind: 'text', small: true, icon: 'open_in_full_rounded', onClick: enlarge })),
              h('div.inv-live-paper', live.preview)),
            pickerCard()))));
      refresh();
      return;
    }
    const wide = width >= 900;
    const livePreview = !e && width >= 1400;
    const form = wide
      ? h('div.inv-form', { style: { maxWidth: livePreview ? 'none' : '1200px' } },
        headerCard(),
        h('div.inv-cols', h('div', { style: { flex: 5, minWidth: 0 } }, pickerCard()), h('div', { style: { flex: 7, minWidth: 0, display: 'flex', flexDirection: 'column', gap: '12px' } }, linesCard(), totalsCard())),
        livePreview ? null : buttonsCard())
      : h('div.inv-form', headerCard(), linesCard(), pickerCard(), totalsCard());
    if (livePreview) {
      live.preview = h('div.print-preview-host');
      put(body, h('div.inv-layout', h('div', { style: { flex: 1, minWidth: 0 } }, form),
        h('div.inv-preview', { style: { width: `${Math.min(900, Math.max(520, width * 0.38))}px` } },
          h('div.muted', { style: { fontWeight: 800, fontSize: '13px', marginBottom: '8px' } }, s.receiptPreview), h('div.inv-paper', live.preview), buttonsCard())));
    } else put(body, form, wide ? null : bottomBar());
    refresh();
  }

  // ---- charge requests from the departments
  async function loadRequests() {
    let open;
    try { open = (await api.get('/api/charges', { status: 'open', pid: p.pid })).filter((r) => !requestIds.has(r.id)); } catch (err) { error = s.actionFailed(err.message); refresh(); return; }
    const on = new Set(open.map((r) => r.id));
    const picked = await dialog({
      title: s.chargeRequests,
      content: () => (!open.length ? h('div.muted', s.chargeNoneOpen) : h('div.check-list', open.map((r) => {
        const cb = h('input', { type: 'checkbox', checked: true });
        cb.onchange = () => { if (cb.checked) on.add(r.id); else on.delete(r.id); };
        return h('label.check-row', cb, h('div', { style: { minWidth: 0 } },
          h('div.ellipsis', (r.items || []).map((i) => i.description).join(isArabic() ? '، ' : ', ')),
          h('div.muted', { style: { fontSize: '12px' } }, [s.roleLabel(r.department), r.amount > 0 ? money(r.amount) : null, r.note || null].filter(Boolean).join(' · '))));
      }))),
      actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), open.length ? button(s.add, { onClick: () => close(open.filter((r) => on.has(r.id))) }) : null].filter(Boolean),
    });
    if (!picked || !picked.length) return;
    for (const r of picked) {
      requestIds.add(r.id);
      for (const i of r.items || []) lines.push(line({ serviceId: i.serviceId ?? null, description: i.description, price: moneyInput(i.amount || 0) }));
    }
    error = null;
    draw();
  }

  // ---- saving
  async function save() {
    const items = [];
    for (const l of lines) {
      const v = parseMoney(l.price);
      if (!l.description.trim() || v == null) { error = s.invalidAmount; refresh(); return null; }
      items.push({ ...(l.id != null ? { id: l.id } : {}), ...(l.serviceId != null ? { serviceId: l.serviceId } : {}), description: l.description.trim(), qty: l.qty, unitPrice: v });
    }
    if (!items.length) { error = s.addAtLeastOneItem; refresh(); return null; }
    const discount = !showDiscount || !f.discount.trim() ? 0 : parseMoney(f.discount);
    if (discount == null) { error = s.invalidAmount; refresh(); return null; }
    if (discount > subtotal()) { error = s.discountTooHigh; refresh(); return null; }
    const reason = f.discountReason.trim();
    if (discount > 0 && !reason) { error = serverErrorText('discount_reason_required', {}, isArabic()); refresh(); return null; }
    const share = insured ? parseMoney(f.share.trim() || '0') : 0;
    if (insured && insurerId == null) { error = s.noInsuranceCompanies; refresh(); return null; }
    if (share == null || share > subtotal() - discount) { error = share == null ? s.invalidAmount : serverErrorText('insurance_share_too_high', {}, isArabic()); refresh(); return null; }
    busy = true;
    error = null;
    draw();
    const insurer = insured ? insurerId : null;
    const payload = {
      ...(e || !p.outside ? { pid: e?.pid ?? p.pid } : { outside: p.outside }),
      items, discount, ...(discount > 0 ? { discountReason: reason } : {}),
      notes: f.notes.trim() || null, insuranceCompanyId: insurer,
      policyNumber: insured && f.policy.trim() ? f.policy.trim() : null,
      insuranceShare: insurer == null ? 0 : share,
    };
    try {
      return e ? await api.put(`/api/billing/invoices/${e.id}`, payload) : await api.post('/api/billing/invoices', payload);
    } catch (err) {
      if (err instanceof ApprovalPending) { sentForApproval(); ctx.close(true); return null; }
      error = err.message;
      return null;
    } finally { busy = false; draw(); }
  }

  async function act(action) {
    const saved = await save();
    if (!saved) return;
    p.onSaved?.(saved);
    for (const id of requestIds) { try { await api.post(`/api/charges/${id}/settle`, { invoiceId: saved.id }); } catch { /* settled already */ } }
    try {
      if ((action === 'save' || action === 'print') && takesCash) {
        const paid = Math.min(receivedValue(), saved.total - saved.paid);
        if (paid > 0 && !saved.isOpen) await api.post(`/api/billing/invoices/${saved.id}/payments`, { amount: paid / 10 ** decimals(), method: 'cash', payer: 'patient' });
      }
      if (action === 'finalise') await api.post(`/api/money/patients/${encodeURIComponent(saved.pid)}/finalize`, {});
      else if (action === 'print') printInvoice(await api.get(`/api/billing/invoices/${saved.id}`));
    } catch (err) { toast(s.actionFailed(err.message), 'error'); }
    if (e) { ctx.close(action === 'pay' ? 'pay' : true); return; }
    const onClose = p.onClose;
    p.onClose = null;
    ctx.close(true);
    ctx.openScreen('invoice', { id: saved.id, openPayment: action === 'pay', onClose });
  }

  const sizeKey = (w) => `${w >= 900}${w >= 1100}${w >= 1400}`;
  const onResize = () => { const key = sizeKey(window.innerWidth); if (key !== lastKey) { lastKey = key; draw(); } };
  let lastKey = sizeKey(window.innerWidth);
  window.addEventListener('resize', onResize);
  draw();
  load();
  return () => window.removeEventListener('resize', onResize);
}
