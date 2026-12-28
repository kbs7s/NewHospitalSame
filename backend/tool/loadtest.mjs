import { randomUUID } from 'node:crypto';
// Load test of the whole server (1.29.2): 500 patients, then 9 devices
// (reception, nurse, doctor, lab, pharmacy, billing, theatre, letters,
// radiology) working at the same time for DURATION seconds. It reports
// requests per second, response times per page, and every error.
//
// ONLY on an EMPTY TEST server — it creates users, rooms, prices, 500
// patients and thousands of records. It refuses to run unless the server
// still has the first-start admin password (maintenance / admin123).
//
//   hospital_server.exe --port 8810 --db test\hospital.db      (a new, empty file)
//   node loadtest.mjs http://localhost:8810 300 result.json
//
// Node.js 18 or newer. THINK=ms sets the pause between a device's actions
// (default 150-500 ms; 0 = as fast as possible). BACKUP_EVERY=s takes a
// backup every s seconds during the test.
import fs from 'node:fs';
const B = process.argv[2] || 'http://localhost:8810';
const DURATION = Number(process.argv[3] || 300) * 1000;
const OUT = process.argv[4] || 'result.json';
const PATIENTS = 500;
const FAIL_CAP = 2000;
const stats = new Map();
const failures = [];
const tpl = (m, p) => `${m} ${p.split('?')[0].replace(/\/(\d+|P-\d+|OUT-[\w-]+|LP-[\w-]+|SMP-[\w-]+)(?=\/|$)/g, '/:id')}`;

async function call(m, p, body, tok, { expect } = {}) {
  const t0 = performance.now();
  let s = 0; let j = null; let text = '';
  try {
    // 1.30.0: every change carries a one-time Idempotency-Key, as the browser does.
    const headers = { 'content-type': 'application/json', 'x-app-version': '1.30.0', ...(tok ? { authorization: 'Bearer ' + tok } : {}) };
    if (m !== 'GET') headers['idempotency-key'] = 'lt' + randomUUID().replace(/-/g, '');
    const r = await fetch(B + p, { method: m, headers, body: body ? JSON.stringify(body) : undefined });
    s = r.status; text = await r.text();
    try { j = JSON.parse(text); } catch { j = text; }
  } catch (e) { s = 0; text = String(e.message); }
  const ms = performance.now() - t0;
  const k = tpl(m, p);
  const st = stats.get(k) || { n: 0, ms: [], codes: {} };
  st.n++; st.ms.push(ms); st.codes[s] = (st.codes[s] || 0) + 1; stats.set(k, st);
  if (s === 0 || s >= 500 || (s >= 400 && !(expect || []).includes(s))) {
    if (failures.length < FAIL_CAP) failures.push({ k, s, body: body ? JSON.stringify(body).slice(0, 200) : null, resp: text.slice(0, 300) });
  }
  return { s, j };
}
const rnd = (a) => a[Math.floor(Math.random() * a.length)];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const THINK = process.env.THINK ? Number(process.env.THINK) : null;
const think = () => sleep(THINK != null ? Math.random() * THINK : 150 + Math.random() * 350);
const iso = (d) => d.toISOString();

const NAMES = ['علي', 'حسن', 'زينب', 'فاطمة', 'محمد', 'أحمد', 'مريم', 'حسين', 'نور', 'سارة', 'كاظم', 'عباس', 'رقية', 'يوسف', 'ليلى'];
const FAM = ['الجبوري', 'العبيدي', 'التميمي', 'الربيعي', 'الشمري', 'الدليمي', 'الحسيني', 'الكعبي'];
const name = () => `${rnd(NAMES)} ${rnd(NAMES)} ${rnd(FAM)}`;

async function login(u, p) { const r = await call('POST', '/api/login', { username: u, password: p }); return r.j?.token; }

async function setup() {
  let admin = await login('maintenance', 'admin123');
  if (!admin) {
    console.error('Refused: this server is not a new, empty test server (maintenance / admin123 does not sign in). Never run this on the hospital database.');
    process.exit(2);
  }
  await call('POST', '/api/users/me/password', { currentPassword: 'admin123', newPassword: 'admin-pass' }, admin);
  admin = await login('maintenance', 'admin-pass');
  // 1.30.0: creating accounts needs the password again (step-up).
  await call('POST', '/api/security/step-up', { password: 'admin-pass' }, admin);
  const roles = { recep: 'Reception', nurse: 'Nurse', doc: 'Doctor', lab: 'Lab', pharm: 'Pharmacist', bill: 'Billing', theat: 'Theatre', writer: 'Writer', rad: 'Radiology' };
  const tok = { admin };
  for (const [u, role] of Object.entries(roles)) {
    await call('POST', '/api/users', { username: u, password: 'first-pw12', role }, admin);
    const t = await login(u, 'first-pw12');
    await call('POST', '/api/users/me/password', { currentPassword: 'first-pw12', newPassword: `${u}-pass1` }, t);
    tok[u] = await login(u, `${u}-pass1`);
  }
  for (let f = 1; f <= 3; f++) for (let r = 1; r <= 12; r++) await call('POST', '/api/rooms', { roomNumber: `${f}${String(r).padStart(2, '0')}`, floor: String(f), bedCount: 4, dailyRate: 50000 }, admin);
  for (const d of ['كمال ناصر', 'رنا يوسف', 'جليل حسين', 'سارة الربيعي', 'حيدر الشمري', 'عمر الدليمي']) await call('POST', '/api/doctors', { name: d, type: 'surgeon' }, admin);
  await call('POST', '/api/lab/tests/catalog', {}, admin);
  const tests = (await call('GET', '/api/lab/tests', null, admin)).j || [];
  for (const t of tests.slice(0, 40)) await call('POST', '/api/billing/services', { name: `Lab: ${t.name}`, price: 3000 + (t.id % 7) * 1000, labTestId: t.id, category: 'Lab' }, admin);
  for (const s of ['Consultation', 'Dressing', 'Injection', 'ECG', 'Bed day']) await call('POST', '/api/billing/services', { name: s, price: 10000 + s.length * 1000 }, admin);
  for (const [n, m] of [['Chest X-ray', 'xray'], ['Abdomen US', 'us'], ['CT Brain', 'ct']]) await call('POST', '/api/radiology/exams', { name: n, modality: m }, admin);
  for (let i = 1; i <= 30; i++) await call('POST', '/api/pharmacy/drugs', { name: `Drug ${i}`, strength: `${i * 50}mg`, unitPrice: 1000 + i * 250 }, tok.pharm);
  await call('POST', '/api/or/rooms', { name: 'OR 1' }, admin);
  await call('POST', '/api/or/rooms', { name: 'OR 2' }, admin);
  return { tok, tests };
}

async function seedPatients(tok) {
  const pids = [];
  let next = 0;
  const worker = async () => {
    while (next < PATIENTS) {
      const i = ++next;
      const pid = `P-${i}`;
      const r = await call('POST', '/api/patients', { pid, pName: name(), pAge: String(1 + (i % 85)), pSex: i % 2 ? 'M' : 'F', doctorName: rnd(['كمال ناصر', 'رنا يوسف', 'جليل حسين']), surgType: rnd(['استئصال المرارة', 'ولادة قيصرية', 'كسر الساعد', 'التهاب رئوي']), phone: `0770${String(1000000 + i)}`, alerts: i % 17 === 0 ? 'Allergy' : '' }, tok.recep);
      if (r.s === 201 || r.s === 200) pids.push(pid);
      // Most are admitted to a room.
      if (i % 5 !== 0) await call('POST', `/api/patients/${pid}/assign-floor`, { floor: String(1 + (i % 3)), roomNumber: `${1 + (i % 3)}${String(1 + (i % 12)).padStart(2, '0')}` }, tok.admin, { expect: [409] });
    }
  };
  await Promise.all(Array.from({ length: 9 }, worker));
  return pids;
}

// ---- the nine devices
function devices({ tok, tests }, pids) {
  const P = () => rnd(pids);
  const testIds = tests.filter((t) => t.active).map((t) => t.id);
  const end = Date.now() + DURATION;
  const loop = async (fn) => { while (Date.now() < end) { try { await fn(); } catch (e) { failures.push({ k: 'client', s: -1, resp: String(e.stack || e).slice(0, 300) }); } await think(); } };
  // What the browsers do every 10 s: the patients in hospital, then only the changes.
  const cursors = {};
  const sync = async (who) => { const r = (await call('GET', `/api/patients/sync${cursors[who] != null ? `?since=${cursors[who]}` : ''}`, null, tok[who])).j; if (r?.cursor != null) cursors[who] = r.cursor; };
  let counter = PATIENTS + (process.env.REUSE ? 100000 + Math.floor(Math.random() * 800000) : 0);
  return {
    reception: () => loop(async () => {
      const x = Math.random();
      if (x < 0.25) await sync('recep');
      else if (x < 0.45) await call('GET', `/api/patients/search?q=${encodeURIComponent(rnd(NAMES))}&offset=0&limit=30`, null, tok.recep);
      else if (x < 0.55) { const pid = `P-${++counter}`; await call('POST', '/api/patients', { pid, pName: name(), pAge: '30', pSex: 'F', doctorName: 'رنا يوسف' }, tok.recep); }
      else if (x < 0.65) await call('GET', `/api/patients/${P()}`, null, tok.recep);
      else if (x < 0.72) await call('GET', `/api/money/patients/${P()}/account`, null, tok.recep);
      else if (x < 0.78) await call('POST', `/api/money/patients/${P()}/deposits`, { amount: 25000, currency: 'IQD', method: 'cash' }, tok.recep, { expect: [400, 409] });
      else if (x < 0.85) { const d = new Date(Date.now() + Math.random() * 7 * 864e5); d.setMinutes(0, 0, 0); await call('POST', '/api/appointments', { doctorId: 1 + Math.floor(Math.random() * 6), patientName: name(), phone: '07701234567', startAt: iso(d), durationMin: 15 }, tok.recep, { expect: [409, 400] }); }
      else if (x < 0.92) await call('GET', '/api/home-stats', null, tok.recep);
      else await call('GET', '/api/display/board', null, tok.admin);
    }),
    nurse: () => loop(async () => {
      const x = Math.random();
      if (x < 0.3) await call('GET', '/api/tasks?status=open', null, tok.nurse);
      else if (x < 0.55) await call('POST', '/api/tasks', { pid: P(), type: rnd(['medication', 'vitals', 'note']), text: 'Paracetamol 1 g IV', dueAt: iso(new Date(Date.now() + (Math.random() - 0.5) * 4 * 3600e3)), repeatHours: rnd([null, 6, 8, 12]) }, tok.nurse, { expect: [400, 404] });
      else if (x < 0.75) { const t = (await call('GET', '/api/tasks?status=open', null, tok.nurse)).j; const list = Array.isArray(t) ? t : t?.items || []; if (list.length) { const one = rnd(list); await call('POST', `/api/tasks/${one.id}/done`, one.type === 'medication' ? { outcome: 'given' } : {}, tok.nurse, { expect: [400, 404, 409] }); } }
      else if (x < 0.9) await sync('nurse');
      else await call('GET', '/api/home-stats', null, tok.nurse);
    }),
    doctor: () => loop(async () => {
      const x = Math.random();
      const pid = P();
      if (x < 0.25) await call('GET', `/api/patients/${pid}`, null, tok.doc);
      else if (x < 0.45) await call('POST', '/api/lab/orders', { pid, testIds: [rnd(testIds), rnd(testIds)].filter((v, i, a) => a.indexOf(v) === i), priority: rnd(['routine', 'urgent']) }, tok.doc, { expect: [404, 400] });
      else if (x < 0.55) await call('POST', '/api/radiology/orders', { pid, examIds: [1 + Math.floor(Math.random() * 3)] }, tok.doc, { expect: [404, 400] });
      else if (x < 0.7) await call('POST', '/api/rounds', { pid, note: 'Stable, continue treatment' }, tok.doc, { expect: [403, 404] });
      else if (x < 0.8) { const d = (await call('POST', '/api/documents', { pid, type: 'medical_report', language: 'ar', content: { diagnosis: 'التهاب رئوي', reportText: 'المريض مستقر' } }, tok.doc, { expect: [403, 404] })).j; if (d?.id) await call('POST', `/api/documents/${d.id}/issue`, {}, tok.doc, { expect: [403] }); }
      else if (x < 0.9) await call('GET', `/api/lab/orders?pid=${pid}&status=all`, null, tok.doc);
      else await call('GET', `/api/patients/${pid}/movements`, null, tok.doc);
    }),
    lab: () => loop(async () => {
      const x = Math.random();
      if (x < 0.35) {
        // A walk-in or a hospital patient: register, sample with the label and invoice, results final at once.
        const pid = Math.random() < 0.5 ? P() : null;
        const p = (await call('POST', '/api/lis/patients', { nameEn: name(), gender: rnd(['Male', 'Female']), dob: '1985-05-05', pid }, tok.lab)).j;
        if (!p?.id) return;
        const ids = [...new Set(Array.from({ length: 2 + Math.floor(Math.random() * 6) }, () => rnd(testIds)))];
        const smp = (await call('POST', '/api/lis/samples', { labPatientId: p.id, tests: ids, status: 'Accepted' }, tok.lab)).j;
        if (!smp?.id) return;
        await call('PUT', `/api/lis/samples/${smp.id}/results`, { results: Object.fromEntries(ids.map((id) => [id, String((Math.random() * 100).toFixed(1))])), stage: 'released' }, tok.lab);
      } else if (x < 0.5) {
        const orders = (await call('GET', '/api/lab/orders?status=ordered&offset=0&limit=50', null, tok.lab)).j;
        const list = Array.isArray(orders) ? orders : orders?.items || [];
        if (list.length) { const o = rnd(list); await call('POST', `/api/lab/orders/${o.id}/result`, { value: '12.5', abnormal: false }, tok.lab, { expect: [400, 409] }); }
      } else if (x < 0.62) await call('GET', '/api/lis/summary', null, tok.lab);
      else if (x < 0.72) await call('GET', '/api/lis/samples?limit=300', null, tok.lab);
      else if (x < 0.8) await call('GET', `/api/lis/samples?q=${encodeURIComponent(rnd(NAMES))}&limit=100`, null, tok.lab);
      else if (x < 0.86) await call('GET', '/api/lis/patients', null, tok.lab);
      else if (x < 0.92) await call('GET', '/api/lis/critical', null, tok.lab);
      else { const d = new Date(); const day = d.toISOString().slice(0, 10); await call('GET', `/api/lis/samples?from=${day}&to=${day}&limit=5000`, null, tok.lab); }
    }),
    pharmacy: () => loop(async () => {
      const x = Math.random();
      if (x < 0.45) {
        const inHosp = Math.random() < 0.4;
        await call('POST', '/api/pharmacy/rx', { patient: name(), ...(inHosp ? { pid: P() } : {}), status: inHosp ? rnd(['cash', 'account']) : 'cash', doctor: 'كمال ناصر',
          lines: Array.from({ length: 1 + Math.floor(Math.random() * 4) }, (_, i) => ({ name: `Drug ${1 + Math.floor(Math.random() * 30)}`, count: 1 + i, dosage: 'قرص كل 8 ساعات', unitPrice: 1500 })) }, tok.pharm, { expect: [400, 404] });
      } else if (x < 0.7) await call('GET', '/api/pharmacy/rx?offset=0&limit=50', null, tok.pharm);
      else if (x < 0.85) await call('GET', `/api/pharmacy/lookup?q=${encodeURIComponent(rnd(NAMES))}`, null, tok.pharm);
      else await call('GET', '/api/pharmacy/drugs', null, tok.pharm);
    }),
    billing: () => loop(async () => {
      const x = Math.random();
      if (x < 0.3) {
        const inv = (await call('POST', '/api/billing/invoices', { pid: P(), items: [{ serviceId: 41 + Math.floor(Math.random() * 5), qty: 1 }, { description: 'Supplies', qty: 2, unitPrice: 5000 }] }, tok.bill, { expect: [400, 404] })).j;
        if (inv?.id && Math.random() < 0.7) await call('POST', `/api/billing/invoices/${inv.id}/payments`, { amount: inv.total, method: 'cash' }, tok.bill, { expect: [400, 409] });
      } else if (x < 0.5) await call('GET', '/api/billing/invoices?offset=0&limit=50', null, tok.bill);
      else if (x < 0.6) await call('GET', `/api/billing/invoices?kind=outside&offset=0&limit=50`, null, tok.bill);
      else if (x < 0.7) await call('GET', `/api/money/patients/${P()}/account`, null, tok.bill);
      else if (x < 0.8) { const d = new Date(); await call('GET', `/api/billing/report?from=${iso(new Date(d.getTime() - 864e5 * 30))}&to=${iso(d)}`, null, tok.bill); }
      else if (x < 0.9) await call('GET', '/api/money/shifts/current', null, tok.bill);
      else await call('GET', `/api/money/patients/${P()}/clearance`, null, tok.bill);
    }),
    theatre: () => loop(async () => {
      const x = Math.random();
      if (x < 0.3) {
        const pid = P();
        const r = (await call('POST', '/api/theatre/records', { pid, operation: 'استئصال المرارة', surgeon: 'جليل حسين', theatre: '1', waiting: true }, tok.theat, { expect: [404, 409] })).j;
        if (r?.id) {
          await call('POST', `/api/theatre/records/${r.id}/start`, {}, tok.theat, { expect: [409] });
          for (let i = 0; i < 3; i++) await call('POST', `/api/theatre/records/${r.id}/items`, { name: rnd(['سيت فرش', 'كفوف', 'كانيولا', 'سرنجات']) }, tok.theat);
          if (Math.random() < 0.8) await call('POST', `/api/theatre/records/${r.id}/end`, {}, tok.theat);
        }
      } else if (x < 0.55) await call('GET', '/api/theatre/records?status=open', null, tok.theat);
      else if (x < 0.75) await call('GET', '/api/theatre/records?status=closed&offset=0&limit=100', null, tok.theat);
      else if (x < 0.9) await call('GET', '/api/theatre/patients', null, tok.theat);
      else await call('GET', '/api/theatre/supplies', null, tok.theat);
    }),
    letters: () => loop(async () => {
      const x = Math.random();
      if (x < 0.35) await call('POST', '/api/letters', { direction: 'outgoing', language: 'ar', letterType: 'free', correspondent: 'دائرة صحة ديالى', subject: 'تأييد', patientName: name(), body: 'نؤيد أن المريض راجع المستشفى', issue: true }, tok.writer);
      else if (x < 0.6) await call('GET', '/api/letters?status=active&page=1&pageSize=50', null, tok.writer);
      else if (x < 0.8) await call('GET', `/api/letters?q=${encodeURIComponent(rnd(NAMES).replace('أ', 'ا'))}&page=1&pageSize=50`, null, tok.writer);
      else await call('GET', '/api/letters/stats', null, tok.writer);
    }),
    radiology: () => loop(async () => {
      const x = Math.random();
      const list = (await call('GET', '/api/radiology/orders?status=open', null, tok.rad)).j;
      const items = Array.isArray(list) ? list : list?.items || [];
      if (x < 0.4 && items.length) {
        const o = rnd(items);
        if (o.status === 'ordered') await call('POST', `/api/radiology/orders/${o.id}/done`, {}, tok.rad, { expect: [400, 409] });
        else await call('POST', `/api/radiology/orders/${o.id}/report`, { findings: 'No acute findings', impression: 'Normal study' }, tok.rad, { expect: [400, 409] });
      } else if (x < 0.7) await call('GET', '/api/radiology/orders?status=all', null, tok.rad);
      else await call('GET', '/api/home-stats', null, tok.rad);
    }),
  };
}

function pct(a, p) { if (!a.length) return 0; const s = [...a].sort((x, y) => x - y); return s[Math.min(s.length - 1, Math.floor((p / 100) * s.length))]; }

const t0 = Date.now();
let ctx; let pids;
if (process.env.REUSE) {
  // The database of an earlier run: sign the nine devices in again.
  const tok = { admin: await login('maintenance', 'admin-pass') };
  for (const u of ['recep', 'nurse', 'doc', 'lab', 'pharm', 'bill', 'theat', 'writer', 'rad']) tok[u] = await login(u, `${u}-pass1`);
  if (Object.values(tok).some((t) => !t)) {
    console.error('Refused: REUSE only works on a database this script made itself (its test users did not sign in).');
    process.exit(2);
  }
  ctx = { tok, tests: (await call('GET', '/api/lab/tests', null, tok.admin)).j };
  pids = Array.from({ length: PATIENTS }, (_, i) => `P-${i + 1}`);
} else {
  ctx = await setup();
  console.log('setup done', Math.round((Date.now() - t0) / 1000), 's; tests', ctx.tests.length);
  const t1 = Date.now();
  pids = await seedPatients(ctx.tok);
  console.log('seeded', pids.length, 'patients in', Math.round((Date.now() - t1) / 1000), 's');
}
stats.clear();
const t2 = Date.now();
const dev = devices(ctx, pids);
const extra = [];
if (process.env.BACKUP_EVERY) {
  // Backups taken while everyone works.
  extra.push((async () => { const stop = Date.now() + DURATION; while (Date.now() < stop) { await sleep(Number(process.env.BACKUP_EVERY) * 1000); const r = await call('POST', '/api/backup/create', {}, ctx.tok.admin); console.log('backup', r.s, JSON.stringify(r.j).slice(0, 120)); } })());
}
await Promise.all([...Object.values(dev).map((f) => f()), ...extra]);
const secs = (Date.now() - t2) / 1000;
const rows = [...stats.entries()].map(([k, v]) => ({ k, n: v.n, p50: Math.round(pct(v.ms, 50)), p95: Math.round(pct(v.ms, 95)), max: Math.round(Math.max(...v.ms)), codes: v.codes })).sort((a, b) => b.p95 - a.p95);
const total = rows.reduce((a, r) => a + r.n, 0);
const errs5 = rows.reduce((a, r) => a + Object.entries(r.codes).filter(([c]) => c === '0' || Number(c) >= 500).reduce((x, [, n]) => x + n, 0), 0);
fs.writeFileSync(OUT, JSON.stringify({ secs, total, rps: total / secs, errs5, rows, failures }, null, 1));
console.log(`load: ${total} requests in ${secs.toFixed(0)} s = ${(total / secs).toFixed(1)} req/s; 5xx/network errors: ${errs5}; unexpected: ${failures.length}`);
for (const r of rows.slice(0, 15)) console.log(`${r.k.padEnd(52)} n=${String(r.n).padStart(5)} p50=${String(r.p50).padStart(4)}ms p95=${String(r.p95).padStart(5)}ms max=${r.max}ms ${JSON.stringify(r.codes)}`);
