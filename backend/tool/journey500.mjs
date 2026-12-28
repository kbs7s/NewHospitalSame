import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
// Full-journey test (1.35.0): N patients (default 500) each go through a
// whole stay the way the staff do it in the browser, done by the right
// role at each step: registration (with the WhatsApp log), room, nurse
// tasks and medicines, rounds, lab, imaging, operating room and the
// theatre form, pharmacy, charge requests, insurance, invoices, deposits,
// payments, refunds, medical documents, letters, clearance and discharge.
// It keeps its own ledger of what it did, then checks the server's
// lists, counters, reports and money against it.
//
// ONLY on an EMPTY TEST server: it refuses to run unless maintenance/admin123
// still signs in (a new database).
//
//   hospital_server --port 8820 --db test/hospital.db
//   node journey500.mjs http://localhost:8820 [patients] [out.json]
const B = process.argv[2] || 'http://localhost:8820';
const N = Number(process.argv[3] || 500);
const OUT = process.argv[4] || 'journey.json';
const CONC = Number(process.env.CONC || 9);

const stats = new Map();
const problems = [];
const checks = [];
const tpl = (m, p) => `${m} ${p.split('?')[0].replace(/\/(\d+|J-\d+|[A-Z]+-[\w-]+)(?=\/|$)/g, '/:id')}`;
function problem(where, detail) { if (problems.length < 3000) problems.push({ where, detail: String(detail).slice(0, 400) }); }
function check(name, ok, detail = '') { checks.push({ name, ok: !!ok, detail: String(detail).slice(0, 300) }); if (!ok) console.log('CHECK FAILED:', name, detail); }

async function call(m, p, body, tok, { expect = [] } = {}) {
  const t0 = performance.now();
  let s = 0; let j = null; let text = ''; let total = null;
  try {
    const headers = { 'content-type': 'application/json', 'x-app-version': '1.35.0', 'x-app-platform': 'web', ...(tok ? { authorization: 'Bearer ' + tok } : {}) };
    if (m !== 'GET') headers['idempotency-key'] = 'jt' + randomUUID().replace(/-/g, '');
    const r = await fetch(B + p, { method: m, headers, body: body ? JSON.stringify(body) : undefined });
    s = r.status; text = await r.text(); total = r.headers.get('x-total-count');
    try { j = JSON.parse(text); } catch { j = text; }
  } catch (e) { text = String(e.message); }
  const ms = performance.now() - t0;
  const k = tpl(m, p);
  const st = stats.get(k) || { n: 0, ms: [], codes: {} };
  st.n++; st.ms.push(ms); st.codes[s] = (st.codes[s] || 0) + 1; stats.set(k, st);
  if (s === 0 || s >= 500 || (s >= 400 && !expect.includes(s))) problem(`${k} → ${s}`, `${body ? JSON.stringify(body).slice(0, 160) : ''} ⇒ ${text.slice(0, 220)}`);
  return { s, j, total: total == null ? null : Number(total) };
}
const items = (j) => (Array.isArray(j) ? j : j?.items || []);
const rnd = (a) => a[Math.floor(Math.random() * a.length)];
const NAMES = ['علي', 'حسن', 'زينب', 'فاطمة', 'محمد', 'أحمد', 'مريم', 'حسين', 'نور', 'سارة', 'كاظم', 'عباس', 'رقية', 'يوسف', 'ليلى'];
const FAM = ['الجبوري', 'العبيدي', 'التميمي', 'الربيعي', 'الشمري', 'الدليمي', 'الحسيني', 'الكعبي'];
const DOCTORS = ['كمال ناصر', 'رنا يوسف', 'جليل حسين', 'سارة الربيعي', 'حيدر الشمري', 'عمر الدليمي'];
const OPS = ['استئصال المرارة', 'ولادة قيصرية', 'كسر الساعد', 'فتق إربي', 'استئصال الزائدة'];

async function login(u, p) { return (await call('POST', '/api/login', { username: u, password: p })).j?.token; }

async function setup() {
  let admin = await login('maintenance', 'admin123');
  if (!admin) { console.error('Refused: not a new, empty test server (maintenance / admin123 does not sign in).'); process.exit(2); }
  await call('POST', '/api/users/me/password', { currentPassword: 'admin123', newPassword: 'admin-pass' }, admin);
  admin = await login('maintenance', 'admin-pass');
  await call('POST', '/api/security/step-up', { password: 'admin-pass' }, admin);
  // Everything runs from this one PC, many times faster than people work:
  // the per-account and per-address limits are raised for the test only
  // (defaults 1,800 / 3,600 a minute, plenty for real devices).
  await call('PUT', '/api/security/settings', { rateUserPerMinute: 100000, rateIpPerMinute: 100000 }, admin);
  const roles = { recep: 'Reception', nurse: 'Nurse', doc: 'Doctor', lab: 'Lab', pharm: 'Pharmacist', bill: 'Billing', theat: 'Theatre', writer: 'Writer', rad: 'Radiology', ins: 'Insurance', rooms: 'RoomManager', acc: 'Accountant' };
  const tok = { admin };
  for (const [u, role] of Object.entries(roles)) {
    await call('POST', '/api/users', { username: u, password: 'first-pw12', role }, admin);
    const t = await login(u, 'first-pw12');
    await call('POST', '/api/users/me/password', { currentPassword: 'first-pw12', newPassword: `${u}-pass1` }, t);
    tok[u] = await login(u, `${u}-pass1`);
    await call('POST', '/api/security/step-up', { password: `${u}-pass1` }, tok[u]);
  }
  // 3 floors × 12 rooms × 4 beds = 144 beds, 50,000 IQD a day.
  for (let f = 1; f <= 3; f++) for (let r = 1; r <= 12; r++) await call('POST', '/api/rooms', { roomNumber: `${f}${String(r).padStart(2, '0')}`, floor: String(f), bedCount: 4, dailyRate: 50000 }, admin);
  for (const [i, d] of DOCTORS.entries()) await call('POST', '/api/doctors', { name: d, type: 'surgeon', whatsapp: `0770000000${i}` }, admin);
  await call('POST', '/api/lab/tests/catalog', {}, admin);
  const tests = items((await call('GET', '/api/lab/tests', null, admin)).j).filter((t) => t.active);
  for (const t of tests.slice(0, 40)) await call('POST', '/api/billing/services', { name: `Lab: ${t.name}`, price: 3000 + (t.id % 7) * 1000, labTestId: t.id, category: 'Lab' }, admin);
  const services = [];
  for (const [n, p] of [['Consultation', 25000], ['Dressing', 10000], ['Injection', 5000], ['ECG', 15000], ['Surgery fee', 750000]]) {
    const r = (await call('POST', '/api/billing/services', { name: n, price: p }, admin)).j; if (r?.id) services.push(r);
  }
  const exams = [];
  for (const [n, m] of [['Chest X-ray', 'xray'], ['Abdomen US', 'us'], ['CT Brain', 'ct']]) { const r = (await call('POST', '/api/radiology/exams', { name: n, modality: m }, admin)).j; if (r?.id) exams.push(r); }
  const drugs = [];
  for (let i = 1; i <= 30; i++) { const r = (await call('POST', '/api/pharmacy/drugs', { name: `Drug ${i}`, strength: `${i * 50}mg`, unitPrice: 1000 + i * 250 }, tok.pharm)).j; if (r?.id) drugs.push(r); }
  const orRooms = [];
  for (const n of ['OR 1', 'OR 2', 'OR 3']) { const r = (await call('POST', '/api/or/rooms', { name: n }, admin)).j; if (r?.id) orRooms.push(r); }
  for (const op of OPS) await call('PUT', '/api/insurance/catalog', { name: op, total: 900000, labFee: 25000 }, admin);
  return { tok, tests, services, exams, drugs, orRooms };
}

// ---------------------------------------------------------------- the ledger
const L = { patients: [], rooms: 0, discharged: 0, surgeries: 0, labOrders: 0, labResults: 0, radOrders: 0, radReports: 0, tasksDone: 0, tasks: 0, rx: 0, rxTotal: 0, insCases: 0, invoices: 0, payments: 0, deposits: 0, depositSum: 0, refunds: 0, refundSum: 0, docs: 0, letters: 0, charges: 0, appointments: 0, rounds: 0, whatsapp: 0, blocked: 0, deleted: 0 };

async function journey(i, ctx) {
  const { tok, tests, services, exams, drugs, orRooms } = ctx;
  const pid = `J-${i}`;
  const kind = i % 10; // 0-3 surgical, 4-6 medical, 7 insurance surgical, 8 day case, 9 short stay
  const surgical = kind <= 3 || kind === 7;
  const doctor = DOCTORS[i % DOCTORS.length];
  const pat = { pid, kind, surgical, doctor, name: `${rnd(NAMES)} ${rnd(NAMES)} ${rnd(FAM)}` };
  L.patients.push(pat);

  // 1. Reception registers (the browser's one-save registration, with the WhatsApp log line).
  const reg = await call('POST', '/api/patients/register', {
    patient: { pid, pName: pat.name, pAge: String(1 + (i % 85)), pSex: i % 2 ? 'M' : 'F', doctorName: doctor, surgType: surgical ? OPS[i % OPS.length] : 'التهاب رئوي', inSurgery: surgical, phone: `0770${String(1000000 + i)}`, address: 'بعقوبة', alerts: i % 17 === 0 ? 'Allergy: penicillin' : '' },
    whatsapp: i % 3 === 0 ? [{ recipientNumber: '07700000000', message: `مريض جديد ${pid}` }] : [],
  }, tok.recep);
  if (reg.s !== 201) return;
  if (i % 3 === 0) L.whatsapp++;
  pat.registered = true;

  // 2. Deposit at the desk (most).
  if (i % 4 !== 3) { const a = 100000 + (i % 5) * 50000; const d = await call('POST', `/api/money/patients/${pid}/deposits`, { amount: a, currency: 'IQD', method: 'cash' }, tok.recep); if (d.s === 201 || d.s === 200) { L.deposits++; L.depositSum += a; } }

  // 3. Room (nurse or room manager); day cases stay without a room.
  if (kind !== 8) {
    const f = 1 + (i % 3); const r = 1 + (i % 12);
    const a = await call('POST', `/api/patients/${pid}/assign-floor`, { floor: String(f), roomNumber: `${f}${String(r).padStart(2, '0')}` }, i % 2 ? tok.nurse : tok.rooms, { expect: [409] });
    if (a.s === 200) { L.rooms++; pat.room = true; } else pat.roomRefused = a.s;
  }

  // 4. Doctor: rounds, lab and imaging orders.
  if ((await call('POST', '/api/rounds', { pid, note: 'Stable, continue treatment' }, tok.doc)).s < 300) L.rounds++;
  const testIds = [...new Set([rnd(tests).id, rnd(tests).id, rnd(tests).id])];
  const lo = await call('POST', '/api/lab/orders', { pid, testIds, priority: i % 7 === 0 ? 'urgent' : 'routine' }, tok.doc);
  if (lo.s < 300) L.labOrders += testIds.length;
  if (i % 2 === 0) { const ro = await call('POST', '/api/radiology/orders', { pid, examIds: [rnd(exams).id] }, tok.doc); if (ro.s < 300) L.radOrders++; }

  // 5. Nurse tasks: a medicine every 8 h and vitals, given/done.
  for (const [type, text] of [['medication', 'Ceftriaxone 1 g IV'], ['vitals', 'BP, pulse, temperature']]) {
    const t = await call('POST', '/api/tasks', { pid, type, text, dueAt: new Date(Date.now() - 600e3).toISOString(), repeatHours: type === 'medication' ? 8 : null }, tok.nurse);
    if (t.s < 300) {
      L.tasks++;
      const id = t.j?.id;
      if (id) { const d = await call('POST', `/api/tasks/${id}/done`, type === 'medication' ? { outcome: i % 11 === 0 ? 'refused' : 'given', note: i % 11 === 0 ? 'patient refused' : '' } : {}, tok.nurse); if (d.s < 300) L.tasksDone++; }
    }
  }

  // 6. Lab results for this patient's orders.
  const lab = items((await call('GET', `/api/lab/orders?pid=${pid}&status=all`, null, tok.lab)).j);
  for (const o of lab) {
    if (o.status === 'resulted' || o.status === 'done') continue;
    const r = await call('POST', `/api/lab/orders/${o.id}/result`, { value: (Math.random() * 100).toFixed(1), abnormal: i % 9 === 0 }, tok.lab, { expect: [409] });
    if (r.s < 300) L.labResults++;
  }

  // 7. Imaging: done, then the report.
  if (i % 2 === 0) {
    for (const o of items((await call('GET', `/api/radiology/orders?pid=${pid}&status=all`, null, tok.rad)).j).filter((x) => x.pid === pid)) {
      await call('POST', `/api/radiology/orders/${o.id}/done`, {}, tok.rad, { expect: [409] });
      const rr = await call('POST', `/api/radiology/orders/${o.id}/report`, { findings: 'No acute findings', impression: 'Normal study' }, tok.rad, { expect: [409] });
      if (rr.s < 300) L.radReports++;
    }
  }

  // 8. Operating room: booking → start (theatre form) → items → end.
  if (surgical) {
    const start = new Date(Date.now() + ((i % 40) - 20) * 3600e3); start.setMinutes(0, 0, 0);
    const room = orRooms[i % orRooms.length];
    const bk = await call('POST', '/api/or/bookings', { roomId: room.id, pid, surgeon: doctor, anaesthetist: 'د. أنس', surgeryType: OPS[i % OPS.length], startAt: start.toISOString(), endAt: new Date(start.getTime() + 3600e3).toISOString() }, i % 2 ? tok.doc : tok.recep, { expect: [409] });
    if (bk.j?.id) await call('POST', `/api/or/bookings/${bk.j.id}/start`, {}, tok.doc, { expect: [409] });
    const rec = await call('POST', '/api/theatre/records', { pid, operation: OPS[i % OPS.length], surgeon: doctor, theatre: String(1 + (i % 3)), waiting: true }, tok.theat, { expect: [409] });
    if (rec.j?.id) {
      await call('POST', `/api/theatre/records/${rec.j.id}/start`, {}, tok.theat, { expect: [409] });
      for (const n of ['سيت فرش', 'كفوف', 'كانيولا']) await call('POST', `/api/theatre/records/${rec.j.id}/items`, { name: n, count: 2 }, tok.theat);
      const e = await call('POST', `/api/theatre/records/${rec.j.id}/end`, {}, tok.theat);
      if (e.s < 300) { L.surgeries++; pat.operated = true; }
    }
    // End surgery on the theatre form already finished the booking (400 then).
    if (bk.j?.id) await call('POST', `/api/or/bookings/${bk.j.id}/finish`, {}, tok.doc, { expect: [400, 409] });
    pat.booking = bk.j?.id;
  }

  // 9. Pharmacy: medicines on the patient's account, or cash.
  const lines = Array.from({ length: 1 + (i % 3) }, (_, k) => { const d = drugs[(i + k) % drugs.length]; return { drugId: d.id, name: d.name, count: 1 + k, dosage: 'قرص كل 8 ساعات', unitPrice: d.unitPrice || 1500 }; });
  const rx = await call('POST', '/api/pharmacy/rx', { pid, patient: pat.name, doctor, status: i % 2 ? 'account' : 'cash', lines }, tok.pharm);
  if (rx.s < 300) { L.rx++; L.rxTotal += lines.reduce((a, l) => a + l.count * l.unitPrice, 0); }

  // 10. A department asks Billing to charge (dressing), Billing puts it on an invoice.
  if (i % 5 === 1) {
    const ch = await call('POST', '/api/charges', { pid, items: [{ serviceId: services[1].id, description: 'Dressing' }], note: 'ward' }, tok.nurse);
    if (ch.s < 300) L.charges++;
    pat.charge = ch.j?.id;
  }

  // 11. Insurance case for the insurance group.
  if (kind === 7) {
    const c = await call('POST', '/api/insurance/cases', { name: pat.name, pid, doctor, operation: OPS[i % OPS.length], total: 900000, phone: `0770${String(1000000 + i)}`, healthNo: String(500000 + i) }, tok.ins);
    if (c.s < 300) L.insCases++;
  }

  // 12. Billing: an invoice for services, part paid at once.
  const inv = (await call('POST', '/api/billing/invoices', { pid, items: [{ serviceId: services[0].id, qty: 1 }, ...(surgical ? [{ serviceId: services[4].id, qty: 1 }] : []), { description: 'Supplies', qty: 2, unitPrice: 5000 }, ...(pat.charge ? [{ serviceId: services[1].id, qty: 1 }] : [])] }, tok.bill)).j;
  if (inv?.id) {
    L.invoices++;
    if (pat.charge) await call('POST', `/api/charges/${pat.charge}/settle`, { invoiceId: inv.id }, tok.bill);
    if (i % 3 !== 0) { const p = await call('POST', `/api/billing/invoices/${inv.id}/payments`, { amount: Math.round(inv.total / 2), method: 'cash' }, tok.bill); if (p.s < 300) L.payments++; }
  }

  // 13. Doctor's documents: medical report or sick leave, issued.
  if (i % 4 === 0) {
    const d = (await call('POST', '/api/documents', { pid, type: 'medical_report', language: 'ar', content: { diagnosis: 'التهاب رئوي', reportText: 'المريض مستقر' } }, tok.doc)).j;
    if (d?.id && (await call('POST', `/api/documents/${d.id}/issue`, {}, tok.doc)).s < 300) L.docs++;
  }
  // 14. A letter from the Writer about some patients.
  if (i % 10 === 5) { if ((await call('POST', '/api/letters', { direction: 'outgoing', language: 'ar', letterType: 'free', correspondent: 'دائرة صحة ديالى', subject: 'تأييد', patientName: pat.name, body: 'نؤيد أن المريض راجع المستشفى', issue: true }, tok.writer)).s < 300) L.letters++; }
  // 15. A follow-up appointment for some.
  if (i % 6 === 0) { const d = new Date(Date.now() + (1 + (i % 14)) * 864e5); d.setHours(9 + (i % 8), (i % 4) * 15, 0, 0); if ((await call('POST', '/api/appointments', { doctorId: 1 + (i % DOCTORS.length), patientName: pat.name, pid, phone: `0770${String(1000000 + i)}`, startAt: d.toISOString(), durationMin: 15 }, tok.recep, { expect: [409] })).s < 300) L.appointments++; }

  // 16. Discharge for 70%: settle the account first (finalize, use the deposit, pay the rest), then the nurse discharges.
  if (i % 10 < 7) {
    await call('POST', `/api/money/patients/${pid}/finalize`, {}, tok.bill, { expect: [400, 409] });
    let acc = (await call('GET', `/api/money/patients/${pid}/account`, null, tok.bill)).j;
    for (const iv of acc?.invoices || []) {
      if (iv.patientBalance > 0 && acc.depositBalance > 0) {
        const use = Math.min(iv.patientBalance, acc.depositBalance);
        await call('POST', `/api/money/patients/${pid}/apply-deposit`, { invoiceId: iv.id, amount: use }, tok.bill);
        acc = (await call('GET', `/api/money/patients/${pid}/account`, null, tok.bill)).j;
      }
    }
    for (const iv of acc?.invoices || []) if (iv.patientBalance > 0) { const p = await call('POST', `/api/billing/invoices/${iv.id}/payments`, { amount: iv.patientBalance, method: 'cash' }, tok.bill); if (p.s < 300) L.payments++; }
    acc = (await call('GET', `/api/money/patients/${pid}/account`, null, tok.bill)).j;
    // Money left over is refunded.
    if (acc && acc.net < 0) {
      const amt = -acc.net;
      const rf = await call('POST', `/api/money/patients/${pid}/refunds`, { amount: amt, currency: 'IQD', method: 'cash', reason: 'باقي التأمينات' }, tok.bill);
      // A refund by Billing waits for Admin's approval (202); Admin approves it.
      if (rf.s === 202 && rf.j?.change?.id) { const ap = await call('POST', `/api/changes/${rf.j.change.id}/decide`, { decision: 'approve', note: 'ok' }, tok.admin); if (ap.s < 300) { L.refunds++; L.refundSum += amt; L.approvals = (L.approvals || 0) + 1; } }
      else if (rf.s < 300) { L.refunds++; L.refundSum += amt; }
    }
    const clr = (await call('GET', `/api/money/patients/${pid}/clearance`, null, tok.bill)).j;
    pat.clearance = clr;
    const dis = await call('POST', `/api/patients/${pid}/discharge`, {}, tok.nurse, { expect: [409] });
    if (dis.s === 200) { L.discharged++; pat.discharged = true; } else { L.blocked++; pat.dischargeRefused = `${dis.s} ${JSON.stringify(dis.j).slice(0, 120)}`; }
  }
}

function pct(a, p) { if (!a.length) return 0; const s = [...a].sort((x, y) => x - y); return s[Math.min(s.length - 1, Math.floor((p / 100) * s.length))]; }

const t0 = Date.now();
const ctx = await setup();
console.log(`setup ${((Date.now() - t0) / 1000).toFixed(0)} s: ${ctx.tests.length} lab tests, ${ctx.services.length} services, ${ctx.drugs.length} drugs`);
const t1 = Date.now();
let next = 0;
await Promise.all(Array.from({ length: CONC }, async () => { while (next < N) { const i = ++next; try { await journey(i, ctx); } catch (e) { problem('client', e.stack || e); } if (i % 50 === 0) console.log(`  ${i} patients … ${((Date.now() - t1) / 1000).toFixed(0)} s`); } }));
const journeySecs = (Date.now() - t1) / 1000;
console.log(`journeys: ${N} in ${journeySecs.toFixed(0)} s`);

// ---------------------------------------------------------------- checks against the ledger
const { tok } = ctx;
const reg = L.patients.filter((p) => p.registered);
check('every patient registered', reg.length === N, `${reg.length}/${N}`);
const inHosp = reg.length - L.discharged;
const sync = (await call('GET', '/api/patients/sync', null, tok.nurse)).j;
const syncList = sync?.patients || sync?.items || [];
check('sync lists the patients still in hospital', syncList.length === inHosp, `sync ${syncList.length}, expected ${inHosp}`);
const search = await call('GET', '/api/patients/search?stay=all&limit=1&offset=0', null, tok.recep);
check('search total counts every patient', search.total === reg.length, `total ${search.total}`);
const searchActive = await call('GET', '/api/patients/search?limit=1&offset=0', null, tok.recep);
check('search (in hospital) total', searchActive.total === inHosp, `total ${searchActive.total} vs ${inHosp}`);
let foundByName = 0;
for (const p of reg.slice(0, 60)) { const r = items((await call('GET', `/api/patients/search?q=${encodeURIComponent(p.pid)}&stay=all&limit=50&offset=0`, null, tok.recep)).j); if (r.some((x) => x.pid === p.pid)) foundByName++; }
check('search finds patients by file number (60 sampled)', foundByName === 60, `${foundByName}/60`);
const dash = (await call('GET', '/api/dashboard/summary', null, tok.admin)).j;
console.log('dashboard summary:', JSON.stringify(dash).slice(0, 400));
// 1.36.0: medical patients are registered as medical, so only surgical
// patients still in hospital whose surgery is not finished show "In surgery".
const medInSurgery = syncList.filter((x) => x.inSurgery && !L.patients.find((p) => p.pid === x.pid)?.surgical).length;
check('no medical patient shows "In surgery"', medInSurgery === 0, `${medInSurgery} medical patients in surgery`);
const hs = (await call('GET', '/api/home-stats', null, tok.admin)).j;
console.log('home-stats:', JSON.stringify(hs).slice(0, 400));
const mg = (await call('GET', '/api/reports/management?months=1', null, tok.admin)).j;
const month = (mg?.months || mg?.rows || []).slice(-1)[0] || {};
console.log('management this month:', JSON.stringify(month), 'now:', JSON.stringify(mg?.now));
check('management: admissions this month = registrations', month.admissions === reg.length, `${month.admissions} vs ${reg.length}`);
check('management: discharges this month = discharges', month.discharges === L.discharged, `${month.discharges} vs ${L.discharged}`);
check('management: operations this month = theatre records ended', month.operations === L.surgeries, `${month.operations} vs ${L.surgeries}`);
check('management: prescriptions this month', month.prescriptions === L.rx, `${month.prescriptions} vs ${L.rx}`);
const tasksOpen = items((await call('GET', '/api/tasks?status=open', null, tok.nurse)).j);
console.log('open nurse tasks (next doses of repeating medicines):', tasksOpen.length);
const ins = (await call('GET', '/api/insurance/cases?limit=1000', null, tok.ins)).j;
check('insurance cases listed', (ins?.cases || []).length === L.insCases, `${(ins?.cases || []).length} vs ${L.insCases}`);
const rxList = await call('GET', '/api/pharmacy/rx?offset=0&limit=1', null, tok.pharm);
check('pharmacy count', rxList.total === L.rx, `${rxList.total} vs ${L.rx}`);
const insChk = (await call('GET', '/api/insurance/check', null, tok.admin)).j;
check('insurance: no case whose amounts do not add up', items(insChk).length === 0, JSON.stringify(insChk).slice(0, 200));
// Money of every patient: invoices = lines, paid = payments, balances, discharged patients owe nothing.
let moneyBad = 0; let owingDischarged = 0; let totCharges = 0; let totPaid = 0;
for (const p of reg) {
  const a = (await call('GET', `/api/money/patients/${p.pid}/account`, null, tok.bill)).j;
  if (!a || !a.invoices) { moneyBad++; continue; }
  const sumInv = a.invoices.reduce((s, x) => s + x.total, 0);
  if (sumInv !== a.charges) moneyBad++;
  totCharges += a.charges; totPaid += a.paid;
  if (p.discharged && a.owed > 0) owingDischarged++;
  if (p.room && !a.invoices.length) moneyBad++;
}
check('every account adds up (invoice totals = charges; a patient with a room has a stay invoice)', moneyBad === 0, `${moneyBad} bad`);
check('no discharged patient still owes', owingDischarged === 0, `${owingDischarged}`);
const rep = (await call('GET', `/api/billing/report?from=${new Date(Date.now() - 864e5).toISOString()}&to=${new Date(Date.now() + 864e5).toISOString()}`, null, tok.bill)).j;
console.log('billing report:', JSON.stringify(rep).slice(0, 300), '| accounts charged', totCharges, 'paid', totPaid);
const audit = (await call('GET', '/api/security/audit/verify', null, tok.admin, { expect: [404] }));
console.log('audit chain verify:', audit.s, JSON.stringify(audit.j).slice(0, 200));

const rows = [...stats.entries()].map(([k, v]) => ({ k, n: v.n, p50: Math.round(pct(v.ms, 50)), p95: Math.round(pct(v.ms, 95)), max: Math.round(Math.max(...v.ms)), codes: v.codes })).sort((a, b) => b.p95 - a.p95);
const total = rows.reduce((a, r) => a + r.n, 0);
const err5 = rows.reduce((a, r) => a + Object.entries(r.codes).filter(([c]) => c === '0' || Number(c) >= 500).reduce((x, [, n]) => x + n, 0), 0);
const refused = L.patients.filter((p) => p.dischargeRefused).map((p) => `${p.pid}: ${p.dischargeRefused}`);
fs.writeFileSync(OUT, JSON.stringify({ journeySecs, ledger: { ...L, patients: undefined }, checks, problems, rows, refused, roomRefused: L.patients.filter((p) => p.roomRefused).map((p) => p.pid) }, null, 1));
console.log(`\nrequests ${total}, server/network errors ${err5}, unexpected answers ${problems.length}`);
console.log('ledger:', JSON.stringify({ ...L, patients: undefined }));
console.log(`checks: ${checks.filter((c) => c.ok).length}/${checks.length} passed`);
for (const r of rows.slice(0, 12)) console.log(`${r.k.padEnd(48)} n=${String(r.n).padStart(5)} p50=${String(r.p50).padStart(4)}ms p95=${String(r.p95).padStart(5)}ms max=${r.max}ms`);
const byKind = {};
for (const p of problems) { const k = p.where; byKind[k] = (byKind[k] || 0) + 1; }
console.log('unexpected answers by route:', JSON.stringify(byKind, null, 1).slice(0, 3000));
