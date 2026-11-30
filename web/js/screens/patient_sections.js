// The day's work on a patient's record: tasks, lab, imaging, blood,
// documents, the stay account, invoices, insurance. Each comes from the
// app's own section widget.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, icon, iconButton, button, spinner } from '../ui.js';
import { sectionCard } from './patient_detail.js';
import { taskTile, addTaskDialog, completeTask, cancelTask, canCompleteTasks, canCancelTask } from '../tasks.js';
import { isArabic } from '../i18n.js';
import { state, money } from '../state.js';
import { perms } from '../perms.js';
import { labOrderTile, enterResultDialog, orderTestsDialog } from '../lab_dialogs.js';
import { radOrderTile, orderImagingDialog } from '../imaging.js';

export function renderSection(kind, slot, p, ctx) {
  const fn = SECTIONS[kind] || notYet(kind);
  fn(slot, p, ctx);
}

const SECTIONS = {
  // StayAccountCard (patient_account_screen.dart)
  'stay-account'(slot, p, ctx) {
    let a = null;
    const load = async () => {
      try { a = await api.get(`/api/money/patients/${encodeURIComponent(p.pid)}/account`); } catch { a = null; }
      draw();
    };
    const draw = () => slot.replaceChildren(sectionCard({
      title: s.stayAccount, icon: 'account_balance_wallet_outlined',
      trailing: button(s.openAccount, { kind: 'text', icon: 'open_in_new_rounded', small: true, onClick: () => ctx.openScreen('patient-account', { pid: p.pid, patientName: p.pName, onClose: load }) }),
      children: !a ? h('div.faint', { style: { fontSize: '13px' } }, s.stayAccountHint) : h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '4px 20px' } },
        h('span', `${s.charges}: ${money(a.charges)}`), h('span', `${s.onDeposit}: ${money(a.depositBalance)}`),
        h('b', { style: { color: a.net > 0 ? 'var(--surgery)' : 'var(--success)' } }, a.net > 0 ? `${s.stillOwesAfterDeposit}: ${money(a.net)}` : a.net < 0 ? `${s.leftOnDeposit}: ${money(-a.net)}` : s.nothingOwed)),
    }));
    draw();
    load();
  },

  // PatientInvoicesSection (invoices_screen.dart)
  async invoices(slot, p, ctx) {
    const { invoiceCard, startNewInvoice } = await import('./billing.js');
    let list = null;
    const load = async () => {
      try { list = await api.all('/api/billing/invoices', { pid: p.pid }); } catch { list = []; }
      draw();
    };
    const draw = () => slot.replaceChildren(sectionCard({
      title: s.tabInvoices, icon: 'receipt_long_outlined',
      trailing: h('span', { style: { display: 'inline-flex', gap: '4px' } },
        list && list.length ? iconButton('summarize_outlined', { title: s.printStatement, onClick: () => import('./account.js').then((m) => m.openStatement(p.pid)) }) : null,
        button(s.newInvoice, { kind: 'text', icon: 'add_rounded', small: true, onClick: () => startNewInvoice(ctx.openScreen, load, p) })),
      children: list == null ? spinner() : !list.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noInvoices)
        : list.map((i) => invoiceCard(i, { showPatient: false, onClick: () => ctx.openScreen('invoice', { id: i.id, onClose: load }) })),
    }));
    draw();
    load();
  },

  // PatientBloodSection (blood_screens.dart)
  async blood(slot, p, ctx) {
    const B = await import('../blood.js');
    let b = null;
    let failed = false;
    const load = async () => {
      try { b = await api.get(`/api/blood/patients/${encodeURIComponent(p.pid)}`); } catch { failed = true; }
      draw();
    };
    const setGroup = async () => {
      const current = b?.bloodGroup ?? p.bloodGroup;
      const { dialog } = await import('../ui.js');
      const g = await dialog({ title: s.bloodGroup, content: (close) => h('div', { style: { display: 'flex', flexDirection: 'column' } }, B.GROUPS.map((x) => h('button.menu-item', { type: 'button', dir: 'ltr', onclick: () => close(x) }, x === current ? `${x}  ✓` : x))) });
      if (!g || g === current) return;
      try { await api.put(`/api/patients/${encodeURIComponent(p.pid)}`, { ...p, bloodGroup: g }); p.bloodGroup = g; load(); } catch (e) { (await import('../ui.js')).toast(s.actionFailed(e.message), 'error'); }
    };
    const draw = () => {
      if (failed) return slot.replaceChildren();
      const group = b?.bloodGroup ?? p.bloodGroup;
      slot.replaceChildren(sectionCard({
        title: s.bloodBank, icon: 'bloodtype_outlined',
        trailing: perms.canRequestBlood() && !p.discharged ? button(s.requestBlood, { kind: 'text', icon: 'add_rounded', small: true, onClick: async () => { if (await B.requestBloodDialog(p)) load(); } }) : null,
        children: [
          h('div', { style: { display: 'flex', alignItems: 'center', gap: '6px' } }, h('span.muted', `${s.bloodGroup}: `), group ? B.groupChip(group) : h('span.faint', s.bloodGroupUnknown), h('span', { style: { flex: 1 } }),
            perms.canSetBloodGroup() ? button(s.edit, { kind: 'text', small: true, onClick: setGroup }) : null),
          !b ? spinner() : !b.requests.length && !b.crossmatches.length && !b.received.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noBloodYet) : [
            b.requests.map((r) => B.requestTile(r, { onChanged: load, showPatient: false })),
            b.crossmatches.filter((x) => x.status === 'reserved' || x.status === 'incompatible').map((x) => B.crossmatchTile(x, { onChanged: load, showPatient: false })),
            b.received.length ? [h('b', { style: { display: 'block', marginTop: '4px' } }, s.bagsReceived), b.received.map((u) => h('div', { style: { display: 'flex', gap: '8px', alignItems: 'center', padding: '2px 0' } }, B.groupChip(u.group),
              h('span.muted', { style: { fontSize: '12.5px' } }, `${u.unitNo} · ${s.component(u.component)} · ${fmtDateTime(u.issuedAt)}${u.issuedToNurse ? ` · ${u.issuedToNurse}` : ''}`)))] : null,
          ],
        ],
      }));
    };
    draw();
    load();
  },

  // PatientInsuranceSection (insurance_screens.dart)
  async insurance(slot, p, ctx) {
    const I = await import('../insurance.js');
    let cases = null;
    const works = ['Admin', 'Insurance'].includes(state.user.role) && !state.user.preview;
    const load = async () => {
      try { cases = await api.get(`/api/insurance/patient/${encodeURIComponent(p.pid)}`); } catch { cases = []; }
      draw();
    };
    const draw = () => slot.replaceChildren(sectionCard({
      title: s.healthInsurance, icon: 'health_and_safety_outlined',
      trailing: works ? button(s.insNewCase, { kind: 'text', icon: 'add_rounded', small: true, onClick: () => ctx.openScreen('ins-case-form', { patient: p, onClose: load }) }) : null,
      children: cases == null ? spinner() : !cases.length ? h('div.muted', s.insNoCasesPatient) : cases.map((k) => h('div', { style: { display: 'flex', alignItems: 'center', gap: '8px', padding: '6px 0', cursor: works ? 'pointer' : null }, onclick: works ? () => ctx.openScreen('ins-case', { number: k.number, onClose: load }) : null },
        h('div', { style: { flex: 1, minWidth: 0 } }, h('b', `${s.insCaseTitle(k.number)} · ${I.insDate(k.date)}`),
          h('div.muted', { style: { fontSize: '12.5px' } }, `${k.operation ? `${k.operation} · ` : ''}${s.insTotal} ${I.insMoney(k.total)} · ${s.insDirectorate} ${I.insMoney(k.dirShare)} · ${s.insPatientPays} ${I.insMoney(k.patientShare)}`)),
        I.statusTag(k.status))),
    }));
    draw();
    load();
  },

  // PatientDocumentsSection (documents_screens.dart)
  async documents(slot, p, ctx) {
    const D = await import('./documents.js');
    let docs = null;
    let error = null;
    const load = async () => {
      try {
        const all = [];
        for (let page = 1; ; page++) {
          const r = await api.get('/api/documents', { pid: p.pid, pageSize: '200', page: String(page) });
          all.push(...r.items);
          if (page >= Math.ceil((r.total || 0) / r.pageSize)) break;
        }
        docs = all.map((j) => ({ ...j, patientName: j.patient?.name, content: j.content || {} }));
      } catch (e) { error = e.message; }
      draw();
    };
    const draw = () => slot.replaceChildren(sectionCard({
      title: s.patientDocuments, icon: 'description_outlined',
      trailing: D.canWriteDocuments() ? button(s.newDocument, { kind: 'text', icon: 'add_rounded', small: true, onClick: async () => { const t = await D.pickDocumentType(); if (t) ctx.openScreen('document-form', { patient: p, type: t, onClose: load }); } }) : null,
      children: error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error)) : docs == null ? spinner() : !docs.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noDocuments)
        : docs.map((d) => D.documentTile(d, { onClick: () => ctx.openScreen('document', { id: d.id, onClose: load }) })),
    }));
    draw();
    load();
  },

  // PatientImagingSection (radiology_screens.dart)
  imaging(slot, p, ctx) {
    let orders = null;
    const load = async () => {
      try { orders = await api.all('/api/radiology/orders', { pid: p.pid, status: 'all' }); } catch { orders = []; }
      draw();
    };
    const draw = () => {
      const visible = (orders || []).filter((o) => o.status !== 'cancelled');
      slot.replaceChildren(sectionCard({
        title: s.imaging, icon: 'medical_information_outlined',
        trailing: perms.canOrderImaging() && !p.discharged ? button(s.orderImaging, { kind: 'text', icon: 'add_rounded', small: true, onClick: async () => { if (await orderImagingDialog(p)) load(); } }) : null,
        children: orders == null ? spinner() : !visible.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noImaging)
          : visible.map((o) => radOrderTile(o, { onClick: () => ctx.openScreen('rad-order', { id: o.id, onClose: load }) })),
      }));
    };
    draw();
    load();
  },

  // PatientLabSection (lab_screens.dart)
  lab(slot, p) {
    let orders = null;
    const load = async () => {
      try { orders = await api.all('/api/lab/orders', { pid: p.pid, status: 'all' }); } catch { orders = []; }
      draw();
    };
    const draw = () => {
      const results = (orders || []).filter((o) => o.status === 'resulted');
      const visible = (orders || []).filter((o) => o.status !== 'cancelled');
      slot.replaceChildren(sectionCard({
        title: s.labResults, icon: 'biotech_outlined',
        trailing: h('div', { style: { display: 'flex', alignItems: 'center' } },
          results.length ? h('button.icon-btn', { type: 'button', title: s.printLabReport, onclick: () => import('../print/lab_simple.js').then((m) => m.printLabReport(p, results)) }, icon('print_outlined', 20)) : null,
          perms.canOrderLab() && !p.discharged ? button(s.orderTests, { kind: 'text', icon: 'add_rounded', small: true, onClick: async () => { if (await orderTestsDialog(p)) load(); } }) : null),
        children: orders == null ? spinner() : !visible.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noLabResults)
          : visible.map((o) => labOrderTile(o, {
            onResult: perms.canResultLab() ? async () => { if (await enterResultDialog(o)) load(); } : null,
            onCancel: o.status === 'ordered' && (perms.canOrderLab() || state.user.role === 'Lab') ? async () => { try { await api.post(`/api/lab/orders/${o.id}/cancel`); load(); } catch { /* ignore */ } } : null,
          })),
      }));
    };
    draw();
    load();
  },

  // PatientTasksSection (widgets/task_widgets.dart)
  tasks(slot, p) {
    let tasks = null;
    let error = null;
    const load = async () => {
      try { tasks = await api.all('/api/tasks', { pid: p.pid, status: 'all' }); error = null; } catch (e) { error = e.message; }
      draw();
    };
    const after = async (pr) => { if (await pr) load(); };
    const draw = () => {
      const open = (tasks || []).filter((t) => t.status === 'open');
      const closed = (tasks || []).filter((t) => t.status !== 'open').slice(0, 10);
      slot.replaceChildren(sectionCard({
        title: s.nurseTasksAndNotes, icon: 'checklist_rounded',
        trailing: p.discharged ? null : button(s.add, { kind: 'text', icon: 'add_rounded', small: true, onClick: () => after(addTaskDialog(p)) }),
        children: tasks == null && !error ? spinner()
          : error ? h('div', { style: { color: 'var(--surgery)' } }, s.couldNotLoad(error))
            : !open.length && !closed.length ? h('div.faint', { style: { fontSize: '13px' } }, s.noOpenTasks)
              : [
                open.map((t) => taskTile(t, {
                  onDone: canCompleteTasks() ? () => after(completeTask(t)) : null,
                  onCancel: canCancelTask(t) ? () => after(cancelTask(t)) : null,
                })),
                closed.length ? [h('div.history-title', s.earlierTasks), closed.map((t) => taskTile(t))] : null,
              ],
      }));
    };
    draw();
    load();
  },
};

function notYet(kind) {
  const titles = {
    lab: [s.labTests || s.deptLab, 'biotech_outlined'],
    imaging: [s.imagingTitle || s.deptImaging, 'medical_information_outlined'],
    blood: [s.bloodBank, 'bloodtype_outlined'],
    documents: [s.patientDocuments, 'description_outlined'],
    'stay-account': [s.stayAccount || s.accounts, 'account_balance_wallet_outlined'],
    invoices: [s.tabInvoices, 'receipt_long_outlined'],
    insurance: [s.healthInsurance, 'health_and_safety_outlined'],
  };
  return (slot) => {
    const [title, ic] = titles[kind] || [kind, 'construction_rounded'];
    slot.replaceChildren(sectionCard({
      title, icon: ic,
      children: h('div.faint', { style: { fontSize: '13px' } }, isArabic() ? 'هذا القسم قيد البناء في نسخة المتصفح.' : 'This part is still being built in the browser version.'),
    }));
  };
}
