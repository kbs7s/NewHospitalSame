// The blood bank's pieces (blood_screens.dart): the group chip, the bag and
// crossmatch and request tiles, and the dialogs (bag, discard, add bags,
// crossmatch, issue, request, emergency release).
import { api } from './api.js';
import { s, fmtDateTime } from './i18n.js';
import { h, put, icon, iconButton, button, dialog, toast } from './ui.js';
import { serverErrorText } from './server_errors.js';
import { isArabic } from './i18n.js';
import { perms } from './perms.js';
import { state } from './state.js';
import { askReason, chip } from './kit.js';
import { statusBadge } from './screens/patient_detail.js';
import { activePatients } from './patients_store.js';
import { appAlert } from './dash.js';
import { GROUPS, COMPONENTS, printBloodVoucher } from './print/blood.js';

export { GROUPS, COMPONENTS };
export const NEEDS_XM = ['RBC', 'WB'];
export const DISCARD_REASONS = ['expired', 'inspection', 'damaged', 'returned', 'other'];
export const CHECK_RESULTS = ['ok', 'hemolysis', 'clots', 'leak', 'color', 'label'];
export const XM_METHODS = ['gel', 'ahg', 'saline'];

const errText = (code, p = {}) => serverErrorText(code, p, isArabic()) || code;
const today = () => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
export const dayStr = today;

/** bloodCompatible: may a bag of bagGroup be given to patientGroup? */
export function compatible(component, bagGroup, patientGroup) {
  const abo = (g) => g.slice(0, -1);
  const rh = (g) => g.slice(-1);
  if (component === 'RBC' || component === 'WB') {
    const ok = { O: ['O'], A: ['A', 'O'], B: ['B', 'O'], AB: ['AB', 'A', 'B', 'O'] };
    if (component === 'WB' && abo(bagGroup) !== abo(patientGroup)) return false;
    return ok[abo(patientGroup)].includes(abo(bagGroup)) && (rh(patientGroup) === '+' || rh(bagGroup) === '-');
  }
  if (component === 'FFP' || component === 'CRYO') {
    const ok = { O: ['O', 'A', 'B', 'AB'], A: ['A', 'AB'], B: ['B', 'AB'], AB: ['AB'] };
    return ok[abo(patientGroup)].includes(abo(bagGroup));
  }
  return true;
}

export const bagStateTone = (st) => ({ available: 'success', reserved: 'brand', issued: 'neutral', expired: 'surgery', flagged: 'surgery' })[st] || 'neutral';
export const stockLevelColor = (l) => ({ ok: 'var(--success)', edge: 'var(--warning)', low: 'var(--surgery)', empty: 'var(--surgery)' })[l] || 'var(--text-faint)';
export const inStock = (u) => u.status === 'available' || u.status === 'reserved';
const heldFor = (u) => u.crossmatch?.patientName ?? null;
const xmId = (u) => u.crossmatch?.id ?? null;

export function hoursLeft(validUntil) {
  const t = new Date(`${String(validUntil).replace(' ', 'T')}Z`);
  if (isNaN(t)) return 0;
  const d = t - new Date();
  return d < 0 ? 0 : Math.ceil(d / 60000 / 60);
}

export const groupChip = (g) => h('span.blood-chip', { dir: 'ltr' }, g);

async function attempt(fn) {
  try { await fn(); return true; } catch (e) { toast(s.actionFailed(e.message), 'error'); return false; }
}

// ---------------------------------------------------------------- tiles
export function bagTile(u, { onChanged, dense = false } = {}) {
  const work = perms.canWorkBlood();
  const meta = [
    inStock(u) ? s.daysLeftLabel(u.daysLeft < 0 ? 0 : u.daysLeft) : `${s.expiryDate}: ${u.expiry}`,
    u.location || null,
    heldFor(u) ? s.heldFor(heldFor(u)) : null,
    u.status === 'issued' ? s.issuedToLabel(u.issuedName || u.issuedPid || '') : null,
    u.status === 'issued' ? fmtDateTime(u.issuedAt) : null,
    u.status === 'discarded' && u.discardReason ? s.discardReason(u.discardReason) : null,
    u.flagReason && inStock(u) ? s.checkResult(u.flagReason) : null,
  ].filter(Boolean).join('  ·  ');
  const bad = u.state === 'expired' || u.state === 'flagged';
  return h('div.card.blood-tile', { style: { padding: dense ? '6px 12px' : '10px 12px', background: bad ? 'var(--surgery-tint)' : null, cursor: 'pointer' }, onclick: async () => { if (await bagDialog(u)) onChanged?.(); } },
    groupChip(u.group),
    h('div', { style: { flex: 1, minWidth: 0 } },
      h('div.badges', { style: { marginTop: 0 } }, h('b', { dir: 'ltr' }, u.unitNo), h('span.muted', s.component(u.component)), statusBadge(s.bagState(u.state), bagStateTone(u.state), { dense: true })),
      h('div.muted.ellipsis2', { style: { fontSize: '12px' } }, meta)),
    work && u.status === 'available' && u.usable ? button(NEEDS_XM.includes(u.component) ? s.doCrossmatch : s.issueBag, {
      kind: 'text', small: true,
      onClick: async (e) => { e.stopPropagation(); if (await (NEEDS_XM.includes(u.component) ? crossmatchDialog({ bag: u }) : issueDialog(u))) onChanged?.(); },
    }) : null);
}

export function crossmatchTile(x, { onChanged, showPatient = true } = {}) {
  const work = perms.canWorkBlood();
  const old = x.status === 'reserved' && x.validUntil && new Date(`${String(x.validUntil).replace(' ', 'T')}Z`) < new Date();
  const tone = ({ reserved: 'brand', issued: 'success', incompatible: 'surgery' })[x.status] || 'neutral';
  return h('div.card.blood-tile', { style: { padding: '8px 6px 8px 12px', background: old ? 'var(--warning-tint)' : null } },
    groupChip(x.bagGroup),
    h('div', { style: { flex: 1, minWidth: 0 } },
      h('div.badges', { style: { marginTop: 0 } }, h('b', { dir: 'ltr' }, x.unitNo), h('span.muted', s.component(x.component)), statusBadge(s.xmStatus(x.status), tone, { dense: true })),
      h('div.muted', { style: { fontSize: '12px' } }, [
        showPatient ? `${x.patientName || x.pid} (${x.patientGroup})` : x.patientGroup,
        s.xmMethod(x.method), x.ward || null, `${x.doneBy} · ${fmtDateTime(x.doneAt)}`,
        x.status === 'reserved' && x.validUntil ? `${s.validUntil} ${fmtDateTime(x.validUntil)}` : null,
        x.status === 'reserved' && x.validUntil ? s.bloodHoursLeft(hoursLeft(x.validUntil)) : null,
      ].filter(Boolean).join('  ·  '))),
    work && x.status === 'reserved' ? [
      button(s.issueBag, { kind: 'text', small: true, onClick: async () => { if (await issueCrossmatchDialog(x.id, x.unitNo, x.patientName)) onChanged?.(); } }),
      iconButton('close_rounded', { title: s.cancel, onClick: async () => { if (await attempt(() => api.post(`/api/blood/crossmatches/${x.id}/cancel`, {}))) onChanged?.(); } }),
    ] : null);
}

export function requestTile(r, { onChanged, showPatient = true, openPatient } = {}) {
  const mayCancel = r.status === 'open' && (perms.canRequestBlood() || state.user?.role === 'Lab');
  const urgentTone = ({ emergency: 'surgery', urgent: 'warning' })[r.urgency] || 'neutral';
  return h('div.card.blood-tile', { style: { padding: '8px 6px 8px 12px', background: r.status === 'open' && r.urgency === 'emergency' ? 'var(--surgery-tint)' : null, cursor: showPatient && openPatient ? 'pointer' : null }, onclick: showPatient && openPatient ? () => openPatient(r.pid) : null },
    h('div', { style: { flex: 1, minWidth: 0 } },
      h('div.badges', { style: { marginTop: 0 } }, h('b', `${r.bags} × ${s.component(r.component)}`), r.patientGroup ? groupChip(r.patientGroup) : null,
        statusBadge(s.urgency(r.urgency), urgentTone, { dense: true }), statusBadge(s.requestStatus(r.status), r.status === 'open' ? 'brand' : r.status === 'done' ? 'success' : 'neutral', { dense: true })),
      h('div.muted', { style: { fontSize: '12px' } }, [
        showPatient ? (r.patientName || r.pid) : null, showPatient && r.room ? s.roomFloorShort(r.room, r.floor) : null,
        s.issuedOf(r.issued, r.bags), `${r.requestedBy} · ${fmtDateTime(r.requestedAt)}`, r.note || null, r.cancelReason || null,
      ].filter(Boolean).join('  ·  '))),
    mayCancel ? iconButton('close_rounded', {
      title: s.cancel,
      onClick: async (e) => {
        e.stopPropagation();
        const why = await askReason({ title: s.cancel, action: s.cancel });
        if (why && await attempt(() => api.post(`/api/blood/requests/${r.id}/cancel`, { reason: why }))) onChanged?.();
      },
    }) : null);
}

// ---------------------------------------------------------------- dialogs
const closeBtn = (close, v = false) => button(s.close || 'Close', { kind: 'text', onClick: () => close(v) });

/** showBagDialog: the bag's details and what can be done with it. */
export async function bagDialog(u) {
  const work = perms.canWorkBlood();
  const row = (k, v) => (v == null || v === '' ? null : h('div', { style: { display: 'flex', gap: '8px', padding: '2px 0' } }, h('span.muted', { style: { width: '130px', flex: 'none' } }, k), h('span', v)));
  const action = await dialog({
    title: h('span', { style: { display: 'inline-flex', gap: '8px', alignItems: 'center' } }, groupChip(u.group), h('span', { dir: 'ltr' }, u.unitNo)),
    content: () => h('div', { style: { width: '420px', maxWidth: '100%' } },
      statusBadge(s.bagState(u.state), bagStateTone(u.state)),
      h('div', { style: { height: '8px' } }),
      row(s.componentLabel, s.component(u.component)),
      row(s.expiryDate, inStock(u) ? `${u.expiry} · ${s.daysLeftLabel(u.daysLeft < 0 ? 0 : u.daysLeft)}` : u.expiry),
      row(s.collectedOn, u.collectedOn), row(s.volumeMl, u.volume != null ? String(u.volume) : null), row(s.placeLabel, u.location), row(s.sourceLabel, u.source),
      row(s.receivedOn, `${u.receivedOn || ''} · ${u.receivedBy || ''}`),
      heldFor(u) ? row(s.heldWaiting, heldFor(u)) : null,
      u.flagReason ? row(s.bagState('flagged'), s.checkResult(u.flagReason)) : null,
      u.status === 'issued' ? [row(s.issuedLabel, `${u.issuedName || ''} (${u.issuedPid || ''}) · ${fmtDateTime(u.issuedAt)}`), row(s.wardLabel, u.issuedWard), row(s.receivedByNurse, u.issuedToNurse)] : null,
      u.status === 'discarded' ? row(s.discardedLabel, [s.discardReason(u.discardReason || 'other'), u.discardNote].filter(Boolean).join(' — ')) : null),
    actions: (close) => [
      work && inStock(u) && u.flagReason ? button(s.recheckedOk, { kind: 'text', onClick: () => close('clear') }) : null,
      work && u.status === 'available' ? h('button.btn.btn-text', { type: 'button', style: { color: 'var(--surgery)' }, onclick: () => close('discard') }, s.discardBag) : null,
      work && u.status === 'available' && u.usable ? button(NEEDS_XM.includes(u.component) ? s.doCrossmatch : s.issueBag, { onClick: () => close('use') }) : null,
      u.status === 'issued' ? button(s.bloodPrintVoucher, { kind: 'outlined', icon: 'print_outlined', onClick: () => close('voucher') }) : null,
      closeBtn(close, null),
    ].filter(Boolean),
  });
  switch (action) {
    case 'clear': return attempt(() => api.post(`/api/blood/units/${u.id}/clear-flag`, {}));
    case 'discard': return discardDialog(u);
    case 'use': return NEEDS_XM.includes(u.component) ? crossmatchDialog({ bag: u }) : issueDialog(u);
    case 'voucher': printBloodVoucher(u); return false;
    default: return false;
  }
}

const selectBox = (label, options, value) => {
  const sel = h('select', options.map(([v, t]) => h('option', { value: v ?? '' }, t)));
  sel.value = value ?? '';
  const wrap = h('label.field.field-select', sel, h('span.field-label', label), h('span.field-caret', icon('expand_more', 20)));
  wrap.input = sel;
  return wrap;
};
const textBox = (label, value = '', opts = {}) => {
  const i = h('input', { type: 'text', placeholder: ' ', value, dir: opts.dir });
  const wrap = h('label.field', opts.prefix ? h('span.field-prefix', icon(opts.prefix, 22)) : null, i, h('span.field-label', label));
  if (opts.prefix) wrap.classList.add('has-prefix');
  wrap.input = i;
  return wrap;
};
const errLine = () => h('div', { style: { color: 'var(--surgery)' }, hidden: true });
const showErr = (el, m) => { el.textContent = m; el.hidden = false; };
const col = (...kids) => h('div', { style: { display: 'flex', flexDirection: 'column', gap: '12px', paddingTop: '6px' } }, kids);

export async function discardDialog(u) {
  const reason = selectBox(s.reason, DISCARD_REASONS.map((r) => [r, s.discardReason(r)]), u.state === 'expired' ? 'expired' : u.state === 'flagged' ? 'inspection' : 'damaged');
  const note = textBox(s.noteOptional);
  const r = await dialog({
    title: `${s.discardBag} · ${u.unitNo}`,
    content: () => h('div', { style: { width: '400px', maxWidth: '100%' } }, col(reason, note)),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.discardBag, { onClick: () => close([reason.input.value, note.input.value.trim()]) })],
  });
  if (!r) return false;
  return attempt(() => api.post(`/api/blood/units/${u.id}/discard`, { reason: r[0], note: r[1] || null }));
}

const groupPicker = (current, onPick) => {
  const host = h('div.chips');
  const draw = (g) => put(host, GROUPS.map((x) => chip(h('span', { dir: 'ltr' }, x), g === x, () => { onPick(x); draw(x); })));
  draw(current);
  return host;
};

/** showAddBagDialog: one bag after another; true when any was added. */
export async function addBagDialog(unitNo) {
  let component = 'RBC';
  let group = null;
  let added = 0;
  let lastNo = null;
  let busy = false;
  const no = textBox(s.unitNo, unitNo || '', { dir: 'ltr', prefix: 'qr_code_scanner_rounded' });
  const comp = selectBox(s.componentLabel, COMPONENTS.map((c) => [c, s.component(c)]), component);
  comp.input.onchange = () => { component = comp.input.value; };
  const expiry = h('input', { type: 'date', placeholder: ' ' });
  const received = h('input', { type: 'date', placeholder: ' ', value: today(), max: today() });
  expiry.min = today();
  const err = errLine();
  const addedLine = h('div', { style: { color: 'var(--success)', fontWeight: 700 }, hidden: true });
  const save = async (next, close) => {
    if (busy) return;
    if (!no.input.value.trim()) return showErr(err, errText('bag_number_required'));
    if (!group || !expiry.value) return showErr(err, s.required);
    busy = true;
    try {
      const u = await api.post('/api/blood/units', { unitNo: no.input.value.trim(), component, group, expiry: expiry.value, receivedOn: received.value || today() });
      added++;
      lastNo = u.unitNo;
      if (!next) { close(added); return; }
      no.input.value = '';
      err.hidden = true;
      addedLine.textContent = s.bagsAdded(added, lastNo || '');
      addedLine.hidden = false;
      no.input.focus();
    } catch (e) { showErr(err, e.message); }
    busy = false;
  };
  no.input.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); save(true); } });
  const n = await dialog({
    title: s.addBag,
    content: (close) => {
      no.input.onkeydown = (e) => { if (e.key === 'Enter') { e.preventDefault(); save(true, close); } };
      return h('div', { style: { width: '480px', maxWidth: '100%' } }, col(
        h('div.muted', { style: { fontSize: '12.5px' } }, s.readyNote), addedLine, no, err, comp,
        h('div', h('div.muted', { style: { fontSize: '12.5px', marginBottom: '4px' } }, s.bloodGroup), groupPicker(group, (g) => { group = g; })),
        h('label.field', expiry, h('span.field-label', s.expiryDate)),
        h('label.field', received, h('span.field-label', s.receivedOn)),
        h('div.faint', { style: { fontSize: '12px' } }, s.keptFromLast)));
    },
    actions: (close) => [
      button(s.cancel, { kind: 'text', onClick: () => close(added) }),
      button(s.saveAndNext, { kind: 'outlined', onClick: () => save(true, close) }),
      button(s.save, { onClick: () => save(false, close) }),
    ],
  });
  return (n || 0) > 0;
}

/** pickBloodPatient: from the patients in now. */
export function pickBloodPatient() {
  const all = activePatients();
  const list = h('div.lookup-list', { style: { maxHeight: '380px', overflow: 'auto' } });
  const q = h('input.box', { type: 'text', placeholder: s.search });
  return dialog({
    title: s.choosePatient,
    content: (close) => {
      const draw = () => {
        const t = q.value.toLowerCase();
        put(list, all.filter((p) => `${p.pName || ''} ${p.pid}`.toLowerCase().includes(t)).slice(0, 80).map((p) => h('button.lookup-row', { type: 'button', onclick: () => close(p) },
          h('div', { style: { flex: 1, textAlign: 'start' } }, h('b', p.pName || p.pid), h('div.muted', { style: { fontSize: '12.5px' } }, [p.pid, p.roomNumber ? s.roomFloorShort(p.roomNumber, p.floor) : null, p.bloodGroup || null].filter(Boolean).join('  ·  '))))));
      };
      q.addEventListener('input', draw);
      draw();
      return h('div', { style: { width: '440px', maxWidth: '100%', minHeight: '440px' } }, q, list);
    },
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) })],
  });
}

const wardOf = (p) => (p.roomNumber ? [p.roomNumber, p.floor].filter(Boolean).join(' / ') : '');

/** showCrossmatchDialog: the patient's group, a compatible bag, the result. */
export async function crossmatchDialog({ bag, patient } = {}) {
  const p = patient || (await pickBloodPatient());
  if (!p) return false;
  let stock;
  try { stock = (await api.get('/api/blood/units', { status: 'available' })).filter((u) => u.usable && NEEDS_XM.includes(u.component)); } catch (e) { toast(s.couldNotLoad(e.message), 'error'); return false; }
  let group = p.bloodGroup || null;
  let unit = bag?.id ?? null;
  let component = bag?.component || 'RBC';
  let result = 'compatible';
  const method = selectBox(s.methodLabel, XM_METHODS.map((m) => [m, s.xmMethod(m)]), 'gel');
  const ward = textBox(s.wardLabel, wardOf(p));
  const note = textBox(s.noteOptional);
  const err = errLine();
  const mismatch = h('div', { style: { color: 'var(--surgery)', fontWeight: 700 } });
  const bagHost = h('div');
  const seg = h('div.segmented.full');
  let saveBtn;
  const offered = () => (!group ? [] : stock.filter((u) => u.component === component && compatible(u.component, u.group, group))
    .sort((a, b) => ((a.group === group ? 0 : 1) - (b.group === group ? 0 : 1)) || String(a.expiry).localeCompare(String(b.expiry))));
  const fixedOk = () => !bag || (group && compatible(bag.component, bag.group, group));
  const draw = () => {
    mismatch.textContent = p.bloodGroup && group !== p.bloodGroup ? errText('blood_group_mismatch', { recorded: p.bloodGroup, given: group }) : '';
    if (bag) {
      put(bagHost, h('div', { style: { display: 'flex', gap: '10px', alignItems: 'center' } }, groupChip(bag.group),
        h('div', h('div', `${bag.unitNo} · ${s.component(bag.component)}`), h('div.muted', { style: { fontSize: '12.5px' } }, fixedOk() ? `${s.expiryDate}: ${bag.expiry}` : errText('blood_incompatible', { bag: bag.group, patient: group })))));
    } else {
      const list = offered();
      if (unit != null && !list.some((u) => u.id === unit)) unit = null;
      put(bagHost,
        h('div.chips', NEEDS_XM.map((c) => chip(s.component(c), component === c, () => { component = c; draw(); }))),
        h('div.muted', { style: { fontSize: '12.5px', margin: '4px 0' } }, s.chooseBag),
        group && !list.length ? h('div', { style: { color: 'var(--surgery)' } }, s.noCompatible)
          : list.slice(0, 12).map((u) => {
            const r = h('input', { type: 'radio', name: 'xm-bag' });
            r.checked = unit === u.id;
            r.onchange = () => { unit = u.id; refreshSave(); };
            return h('label.check-row', r, h('div', h('div', { dir: 'ltr' }, `${u.unitNo}  ·  ${u.group}`), h('div.muted', { style: { fontSize: '12px' } }, `${s.expiryDate}: ${u.expiry} · ${s.daysLeftLabel(u.daysLeft)}`)));
          }));
    }
    put(seg, ...[['compatible', s.compatibleLabel], ['incompatible', s.incompatibleLabel]].map(([v, l]) => h(`button.seg${result === v ? '.on' : ''}`, { type: 'button', onclick: () => { result = v; draw(); } }, l)));
    refreshSave();
  };
  const refreshSave = () => { if (saveBtn) saveBtn.disabled = !group || unit == null || !fixedOk(); };
  const groups = groupPicker(group, (g) => { group = g; draw(); });
  draw();
  return !!(await dialog({
    title: s.newCrossmatch,
    content: () => h('div', { style: { width: '520px', maxWidth: '100%' } }, col(
      h('div', h('b', `${p.pName || ''} · ${p.pid}`), h('div.muted', { style: { fontSize: '12.5px' } }, s.xmHint)),
      h('div', h('div.muted', { style: { fontSize: '12.5px', marginBottom: '4px' } }, s.patientGroup), groups, mismatch),
      bagHost, method, seg, ward, note, err)),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), (saveBtn = button(s.save, {
      disabled: !group || unit == null || !fixedOk(),
      onClick: async () => {
        if (!group || unit == null) return showErr(err, s.required);
        saveBtn.disabled = true;
        try {
          await api.post('/api/blood/crossmatches', { unitId: unit, pid: p.pid, patientGroup: group, method: method.input.value, result, note: note.input.value.trim(), ward: ward.input.value.trim() });
          close(true);
        } catch (e) { showErr(err, e.message); saveBtn.disabled = false; }
      },
    }))],
  }));
}

function receivedByDialog(title, subtitle, wardValue = '') {
  const by = textBox(s.receivedByNurse);
  const ward = textBox(s.wardLabel, wardValue);
  const err = errLine();
  return dialog({
    title,
    content: () => h('div', { style: { width: '400px', maxWidth: '100%' } }, col(subtitle ? h('div', { style: { whiteSpace: 'pre-line' } }, subtitle) : null, by, ward, err)),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), button(s.issueBag, {
      onClick: () => (by.input.value.trim() ? close([by.input.value.trim(), ward.input.value.trim()]) : showErr(err, errText('received_by_required'))),
    })],
  });
}

export async function issueCrossmatchDialog(id, unitNo, patientName) {
  const r = await receivedByDialog(`${s.issueBag} · ${unitNo}`, patientName);
  if (!r) return false;
  return attempt(() => api.post(`/api/blood/crossmatches/${id}/issue`, { receivedBy: r[0], ward: r[1] || null }));
}

/** showIssueDialog: plasma, platelets and cryo straight to a patient. */
export async function issueDialog(bag, { patient } = {}) {
  const p = patient || (await pickBloodPatient());
  if (!p) return false;
  const group = p.bloodGroup || (await dialog({
    title: s.patientGroup,
    content: (close) => h('div', { style: { display: 'flex', flexDirection: 'column' } }, GROUPS.map((g) => h('button.menu-item', { type: 'button', dir: 'ltr', onclick: () => close(g) }, g))),
  }));
  if (!group) return false;
  if (!compatible(bag.component, bag.group, group)) { toast(errText('blood_incompatible', { bag: bag.group, patient: group }), 'warning'); return false; }
  const r = await receivedByDialog(`${s.issueBag} · ${bag.unitNo}`, `${p.pName || p.pid} (${group})${bag.component === 'PLT' && bag.group !== group ? `\n${s.pltPreferred}` : ''}`, wardOf(p));
  if (!r) return false;
  return attempt(() => api.post(`/api/blood/units/${bag.id}/issue`, { pid: p.pid, patientGroup: group, ward: r[1] || null, receivedBy: r[0] }));
}

/** showRequestBloodDialog: a doctor asks the blood bank for bags. */
export async function requestBloodDialog(patient) {
  let bags = 1;
  let urgency = 'routine';
  const comp = selectBox(s.componentLabel, COMPONENTS.map((c) => [c, s.component(c)]), 'RBC');
  const count = h('b', '1');
  const minus = iconButton('remove_circle_outline', { onClick: () => { if (bags > 1) bags--; count.textContent = String(bags); } });
  const plus = iconButton('add_circle_outline', { onClick: () => { if (bags < 20) bags++; count.textContent = String(bags); } });
  const seg = h('div.segmented.full');
  const drawSeg = () => put(seg, ...['routine', 'urgent', 'emergency'].map((u) => h(`button.seg${urgency === u ? '.on' : ''}`, { type: 'button', onclick: () => { urgency = u; drawSeg(); } }, s.urgency(u))));
  drawSeg();
  const note = textBox(s.noteOptional);
  const err = errLine();
  return !!(await dialog({
    title: s.requestBlood,
    content: () => h('div', { style: { width: '440px', maxWidth: '100%' } }, col(h('b', patient.pName || patient.pid), comp,
      h('div', { style: { display: 'flex', alignItems: 'center' } }, h('span.muted', { style: { flex: 1 } }, s.bagsCount), minus, count, plus), seg, note, err)),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(false) }), button(s.requestBlood, {
      onClick: async (e) => {
        const b = e.currentTarget;
        b.disabled = true;
        try { await api.post('/api/blood/requests', { pid: patient.pid, component: comp.input.value, bags, urgency, note: note.input.value.trim() || null }); close(true); } catch (x) { showErr(err, x.message); b.disabled = false; }
      },
    })],
  }));
}

/** showEmergencyReleaseDialog: a red cell bag now, the crossmatch later. */
export async function emergencyDialog() {
  let bags;
  try {
    bags = (await api.get('/api/blood/units', { status: 'available' })).filter((u) => u.usable && NEEDS_XM.includes(u.component))
      .sort((a, b) => ((a.group === 'O-' ? 0 : 1) - (b.group === 'O-' ? 0 : 1)) || (a.daysLeft - b.daysLeft));
  } catch (e) { toast(s.couldNotLoad(e.message), 'error'); return false; }
  if (!bags.length) { toast(s.bloodNoEmergencyBags, 'warning'); return false; }
  let patient = null;
  const group = selectBox(s.bloodGroupLabel, GROUPS.map((g) => [g, g]), 'O-');
  const bag = selectBox(s.bagNumber, bags.map((b) => [b.id, `${b.unitNo} · ${s.component(b.component)} ${b.group} · ${b.expiry}`]), bags[0].id);
  const doctor = textBox(s.bloodOrderingDoctor);
  const received = textBox(s.receivedByNurse);
  const ward = textBox(s.wardLabel);
  const err = errLine();
  const pickBtn = button(s.choosePatient, { kind: 'outlined', icon: 'person_search_outlined', onClick: async () => {
    const p = await pickBloodPatient();
    if (!p) return;
    patient = p;
    pickBtn.querySelector('span').textContent = `${p.pName || p.pid} · ${p.pid}`;
    if (GROUPS.includes(p.bloodGroup)) group.input.value = p.bloodGroup;
  } });
  const done = await dialog({
    title: h('span', { style: { display: 'inline-flex', gap: '8px', alignItems: 'center' } }, icon('emergency_rounded', 24, 'var(--surgery)'), s.bloodEmergency),
    content: () => h('div', { style: { width: '460px', maxWidth: '100%' } }, col(appAlert({ kind: 'error', icon: 'warning_amber_rounded', text: s.bloodEmergencyBody }), pickBtn, group, bag, doctor, received, ward, err)),
    actions: (close) => [button(s.cancel, { kind: 'text', onClick: () => close(null) }), h('button.btn.btn-primary', {
      type: 'button', style: { background: '#E11D48', color: '#fff' },
      onclick: async (e) => {
        if (!patient) return showErr(err, s.choosePatient);
        const b = e.currentTarget;
        b.disabled = true;
        try {
          const u = await api.post('/api/blood/emergency', { unitId: Number(bag.input.value), pid: patient.pid, patientGroup: group.input.value, doctor: doctor.input.value.trim(), receivedBy: received.input.value.trim(), ...(ward.input.value.trim() ? { ward: ward.input.value.trim() } : {}) });
          close([u, group.input.value, doctor.input.value.trim()]);
        } catch (x) { showErr(err, x.message); b.disabled = false; }
      },
    }, s.issueBag)],
  });
  if (!done) return false;
  printBloodVoucher(done[0], { patientGroup: done[1], doctor: done[2], emergency: true });
  return true;
}
