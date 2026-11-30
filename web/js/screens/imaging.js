// Imaging pages (radiology_screens.dart): the worklist and the reports
// (RadOrdersScreen), and one exam (RadOrderScreen) with its images.
import { api } from '../api.js';
import { s, fmtDateTime } from '../i18n.js';
import { h, icon, iconButton, button, dialog, toast, emptyState, spinner } from '../ui.js';
import { perms } from '../perms.js';
import { sectionCard, statusBadge } from './patient_detail.js';
import { requestTable } from '../dash.js';
import { chip, askReason } from '../kit.js';
import { avatar } from '../patient_status.js';
import { cardGrid } from '../patient_card.js';
import { radOrderTile, radTone, examOf, modalityIcon, reportDialog } from '../imaging.js';

export function render(el, ctx) {
  return ctx.name === 'rad-order' ? orderPage(el, ctx) : ordersPage(el, ctx);
}

function ordersPage(outer, ctx) {
  const el = h('div');
  if (ctx.layer) outer.append(h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }), h('h1', s.radiologyWorklist)));
  outer.append(el);
  const status = ctx.params.status || 'open';
  const worklist = status === 'open';
  let orders = null;
  let total = 0;
  let hasMore = false;
  let abnormalOnly = false;
  let error = null;
  const load = async () => {
    try { const p = await api.page('/api/radiology/orders', { status }, 0, 100); orders = p.items; total = p.total; hasMore = p.hasMore; error = null; } catch (e) { error = e.message; }
    draw();
  };
  const more = async () => {
    try { const p = await api.page('/api/radiology/orders', { status }, orders.length, 100); orders = orders.concat(p.items); hasMore = p.hasMore; draw(); } catch (e) { error = e.message; draw(); }
  };
  const open = (o) => ctx.openScreen('rad-order', { id: o.id, onClose: load });
  function draw() {
    if (error) return el.replaceChildren(h('div.empty', s.couldNotLoad(error)));
    if (!orders) return el.replaceChildren(spinner());
    const list = orders.filter((o) => !abnormalOnly || o.abnormal);
    let body;
    if (!list.length) body = h('div', { style: { height: '320px' } }, emptyState('medical_information_outlined', worklist ? s.noImagingWork : s.noImaging));
    else if (worklist && window.innerWidth >= 900) {
      body = h('div.card.card-pad', requestTable({
        nameHeader: s.patientName, timeHeader: s.requestedAt, typeHeader: s.examLabel, statusHeader: s.status, empty: s.noImagingWork,
        rows: list.map((o) => ({
          name: o.patientName || o.pid, sub: [o.roomNumber ? s.roomFloorShort(o.roomNumber, o.floor) : null, o.patientDoctor ? s.drName(o.patientDoctor) : null].filter(Boolean).join(' · '),
          time: fmtDateTime(o.orderedAt), type: examOf(o), status: o.priority === 'urgent' ? s.urgent : s.radStatus(o.status), tone: o.priority === 'urgent' ? 'surgery' : radTone(o.status),
          avatar: avatar(o.patientName || o.pid, 30), onClick: () => open(o),
        })),
      }));
    } else body = cardGrid(list.map((o) => radOrderTile(o, { showPatient: true, onClick: () => open(o) })));
    el.replaceChildren(h('div.page-pad', { style: { paddingBottom: '96px' } },
      worklist ? null : h('div', chip(s.abnormalLabel, abnormalOnly, () => { abnormalOnly = !abnormalOnly; draw(); })),
      body,
      h('div.load-more-row', h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(orders.length, total)), hasMore ? button(s.loadMore, { kind: 'outlined', small: true, onClick: more }) : null)));
  }
  draw();
  load();
}

function orderPage(el, ctx) {
  let o = null;
  let error = null;
  let busy = false;
  const urls = {};
  const staff = perms.canWorkImaging();
  const head = h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close(true) }), h('h1', s.imaging), h('div.head-actions'));
  const body = h('div', { style: { maxWidth: '820px', margin: '0 auto', padding: '12px', display: 'flex', flexDirection: 'column', gap: '12px' } }, spinner());
  el.append(head, body);

  const imageUrl = async (img) => {
    if (urls[img.id]) return urls[img.id];
    const res = await api.request('GET', `/api/radiology/orders/${o.id}/images/${img.id}`, { raw: true });
    const blob = await res.blob();
    urls[img.id] = URL.createObjectURL(blob);
    return urls[img.id];
  };
  const isPicture = (i) => i.mime === 'image/jpeg' || i.mime === 'image/png';
  const run = async (fn) => { busy = true; try { await fn(); } catch (e) { toast(s.actionFailed(e.message), 'error'); } busy = false; };

  async function load() {
    try { o = await api.get(`/api/radiology/orders/${ctx.params.id}`); error = null; } catch (e) { error = e.message; }
    draw();
    for (const i of (o?.images || []).filter(isPicture)) {
      if (!urls[i.id]) imageUrl(i).then(() => draw()).catch(() => {});
    }
  }

  async function upload() {
    const input = h('input', { type: 'file', accept: '.jpg,.jpeg,.png,.pdf,.dcm' });
    // The upload sends the file's own bytes (application/octet-stream).
    input.onchange = async () => {
      const f = input.files[0];
      if (!f) return;
      busy = true;
      try {
        const r = await fetch(`${api.base}/api/radiology/orders/${o.id}/images`, {
          method: 'POST', body: f,
          headers: { Authorization: `Bearer ${api.token}`, 'Content-Type': 'application/octet-stream', 'X-File-Name': encodeURIComponent(f.name), 'X-App-Platform': 'web' },
        });
        if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || `HTTP ${r.status}`);
        await load();
      } catch (e) { toast(s.actionFailed(e.message), 'error'); }
      busy = false;
    };
    input.click();
  }

  async function openImage(i) {
    const url = await imageUrl(i);
    if (i.mime === 'application/pdf') return window.open(url, '_blank');
    if (i.mime === 'application/dicom') { const a = h('a', { href: url, download: i.fileName }); document.body.append(a); a.click(); a.remove(); return; }
    dialog({ wide: true, content: () => h('img', { src: url, alt: '', style: { width: '100%', height: 'auto' } }), actions: (close) => [button(s.close || 'Close', { kind: 'text', onClick: () => close() })] });
  }

  function draw() {
    if (error) return body.replaceChildren(h('div.empty', s.couldNotLoad(error)));
    if (!o) return;
    head.querySelector('h1').textContent = examOf(o);
    head.querySelector('.head-actions').replaceChildren(o.status === 'reported'
      ? iconButton('print_outlined', { title: s.printReport, onClick: () => import('../print/lab_simple.js').then((m) => m.printRadiologyReport(o)) }) : '');
    const thumb = (i) => h('button.rad-thumb', { type: 'button', title: i.mime === 'application/dicom' ? `${i.fileName}\n${s.dicomDownload}` : i.fileName, onclick: () => openImage(i) },
      isPicture(i) && urls[i.id] ? h('img', { src: urls[i.id], alt: '' })
        : [icon(i.mime === 'application/pdf' ? 'picture_as_pdf_outlined' : i.mime === 'application/dicom' ? 'download_rounded' : 'image_outlined', 32, 'var(--brand)'), h('span', i.fileName)]);
    body.replaceChildren(
      sectionCard({
        title: examOf(o), icon: modalityIcon(o.modality),
        children: [
          h('div.badges', { style: { marginTop: 0 } }, statusBadge(s.modality(o.modality), 'brand', { dense: true }), statusBadge(s.radStatus(o.status), radTone(o.status), { dense: true }), o.priority === 'urgent' ? statusBadge(s.urgent, 'surgery', { dense: true }) : null),
          h('button.link', { type: 'button', style: { marginTop: '8px' }, onclick: () => ctx.openScreen('patient', { pid: o.pid }) }, `${o.patientName || o.pid}  ·  ${o.pid}`),
          h('div.muted', { style: { fontSize: '12.5px', whiteSpace: 'pre-line' } }, [o.patientDoctor ? s.drName(o.patientDoctor) : null, o.roomNumber ? s.roomFloorShort(o.roomNumber, o.floor) : null,
            `${s.orderedByLabel}: ${o.orderedBy} · ${fmtDateTime(o.orderedAt)}`, o.doneAt ? `${s.radMarkDone}: ${o.doneBy || ''} · ${fmtDateTime(o.doneAt)}` : null].filter(Boolean).join('\n')),
          o.notes ? h('div', { style: { marginTop: '8px' } }, `${s.clinicalNote}: ${o.notes}`) : null,
          o.status === 'cancelled' ? h('div', { style: { color: 'var(--surgery)' } }, `${s.radStatus('cancelled')}: ${o.cancelReason || ''} (${o.cancelledBy || ''})`) : null,
          o.status !== 'cancelled' ? h('div.record-actions', { style: { marginTop: '12px' } },
            staff && o.status === 'ordered' ? button(s.radMarkDone, { icon: 'check_rounded', onClick: () => run(async () => { o = await api.post(`/api/radiology/orders/${o.id}/done`); await load(); }) }) : null,
            staff ? button(o.status === 'reported' ? s.correctReport : s.writeReport, { kind: 'outlined', icon: 'edit_note_rounded', onClick: async () => { if (await reportDialog(o)) load(); } }) : null,
            staff ? button(s.attachImages, { kind: 'outlined', icon: 'attach_file_rounded', onClick: upload }) : null,
            o.status === 'ordered' && perms.canCancelImaging() ? h('button.btn.btn-text', { type: 'button', style: { color: 'var(--surgery)' }, onclick: async () => {
              const why = await askReason({ title: s.cancelExam, action: s.cancelExam });
              if (why) run(async () => { await api.post(`/api/radiology/orders/${o.id}/cancel`, { reason: why }); await load(); });
            } }, icon('close_rounded', 19), h('span', s.cancelExam)) : null) : null,
        ],
      }),
      sectionCard({ title: s.imagesLabel, icon: 'image_outlined', children: (o.images || []).length ? h('div.rad-thumbs', o.images.map(thumb)) : h('div.faint', { style: { fontSize: '13px' } }, s.noImages) }),
      o.findings ? sectionCard({
        title: s.imagingReport, icon: 'description_outlined', trailing: statusBadge(o.abnormal ? s.abnormalLabel : s.normalLabel, o.abnormal ? 'surgery' : 'success'),
        children: [
          h('b', s.findings), h('div', { style: { whiteSpace: 'pre-wrap', userSelect: 'text' } }, o.findings),
          o.impression ? [h('b', { style: { display: 'block', marginTop: '8px' } }, s.impression), h('div', { style: { whiteSpace: 'pre-wrap' } }, o.impression)] : null,
          h('div.muted', { style: { fontSize: '12.5px', marginTop: '8px' } }, `${s.reportedByLabel}: ${o.reportedBy || ''} · ${fmtDateTime(o.reportedAt)}${o.version > 1 ? ` · ${s.versionN(o.version)}` : ''}`),
          (o.versions || []).length > 1 ? h('details', { style: { marginTop: '8px' } }, h('summary', s.reportVersions),
            o.versions.filter((v) => v.version !== o.version).map((v) => h('div', { style: { padding: '6px 0', borderTop: '1px solid var(--divider)' } },
              h('b', `${s.versionN(v.version)} · ${v.reportedBy} · ${fmtDateTime(v.reportedAt)}${v.abnormal ? ` · ${s.abnormalLabel}` : ''}`),
              h('div.muted', { style: { whiteSpace: 'pre-wrap' } }, [v.findings, v.impression].filter(Boolean).join('\n'))))) : null,
        ],
      }) : null);
  }

  load();
  return () => Object.values(urls).forEach((u) => URL.revokeObjectURL(u));
}
