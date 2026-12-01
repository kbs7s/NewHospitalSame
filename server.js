// Patient Flow Clinical Suite — Node.js preview server (port 3000)
// Serves /web statically and provides a rich, stateful in-memory Hospital API
// compatible with the hospital_server.exe contract so every department works live.
import express from 'express';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const app = express();
const PORT = Number(process.env.PORT || 3000);
const HOST = process.env.HOST || '0.0.0.0';
const STARTED_AT = Date.now();

app.use(express.json({ limit: '10mb' }));

// ------------------------------------------------------------------ Helpers
const isoNow = (offsetMin = 0) => new Date(Date.now() + offsetMin * 60000).toISOString();
const dayStr = (offsetDays = 0) => {
  const d = new Date(Date.now() + offsetDays * 86400000);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
const fmtShortDt = (offsetMin = 0) => {
  const d = new Date(Date.now() + offsetMin * 60000);
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
};

// ------------------------------------------------------------------ In-Memory Hospital Store
let nextId = 500;
const uid = () => ++nextId;

const branding = {
  nameEn: 'Al-Shifa Medical Center',
  nameAr: 'مستشفى الشفاء التخصصي',
  brandColor: 'clinic',
  headerGradient: 'default',
  logoMime: null,
  logoBase64: null,
  currency: 'IQD',
  currencyDecimals: 0,
  footerText: 'Al-Shifa Medical Center · Baghdad · +964 770 123 4567',
};

const users = [
  { id: 1, username: 'admin', role: 'Admin', disabled: false, online: true },
  { id: 2, username: 'nurse', role: 'Nurse', disabled: false, online: true },
  { id: 3, username: 'doctor', role: 'Doctor', disabled: false, online: true },
  { id: 4, username: 'lab', role: 'Lab', disabled: false, online: true },
  { id: 5, username: 'pharmacy', role: 'Pharmacist', disabled: false, online: true },
  { id: 6, username: 'billing', role: 'Billing', disabled: false, online: true },
  { id: 7, username: 'reception', role: 'Reception', disabled: false, online: true },
  { id: 8, username: 'theatre', role: 'Theatre', disabled: false, online: true },
  { id: 9, username: 'writer', role: 'Writer', disabled: false, online: true },
  { id: 10, username: 'insurance', role: 'Insurance', disabled: false, online: true },
  { id: 11, username: 'radiology', role: 'Radiology', disabled: false, online: true },
  { id: 12, username: 'accountant', role: 'Accountant', disabled: false, online: false },
  { id: 13, username: 'resident', role: 'ResidentDoctor', disabled: false, online: true },
  { id: 14, username: 'rooms', role: 'RoomManager', disabled: false, online: true },
  { id: 15, username: 'display', role: 'Display', disabled: false, online: true },
];

const sessions = new Map();

const doctors = [
  { id: 1, name: 'Dr. Hassan Al-Khatib', specialty: 'General Surgery', phone: '+9647701112233', active: true },
  { id: 2, name: 'Dr. Nadia Mansour', specialty: 'Cardiology & Cath', phone: '+9647702223344', active: true },
  { id: 3, name: 'Dr. Tariq Al-Rawi', specialty: 'Orthopedics', phone: '+9647703334455', active: true },
  { id: 4, name: 'Dr. Layla Kareem', specialty: 'Obstetrics & Gynecology', phone: '+9647704445566', active: true },
  { id: 5, name: 'Dr. Omar Al-Jubouri', specialty: 'Internal Medicine', phone: '+9647705556677', active: true },
];

const rooms = [
  { id: 1, roomNumber: '101', floor: '1', bedCount: 2, dailyRate: 125000, active: true },
  { id: 2, roomNumber: '102', floor: '1', bedCount: 2, dailyRate: 125000, active: true },
  { id: 3, roomNumber: '104', floor: '1', bedCount: 1, dailyRate: 200000, active: true },
  { id: 4, roomNumber: '201', floor: '2', bedCount: 2, dailyRate: 150000, active: true },
  { id: 5, roomNumber: '202', floor: '2', bedCount: 2, dailyRate: 150000, active: true },
  { id: 6, roomNumber: '205', floor: '2', bedCount: 1, dailyRate: 250000, active: true },
  { id: 7, roomNumber: '301-ICU', floor: '3', bedCount: 4, dailyRate: 450000, active: true },
  { id: 8, roomNumber: '302-VIP', floor: '3', bedCount: 1, dailyRate: 350000, active: true },
];

const patients = [
  {
    pid: 'PF-2601', pName: 'Mustafa Ali Al-Saadi', pAge: 46, pSex: 'M', phone: '+9647701239801',
    momName: 'Fatima', location: 'Baghdad - Mansour', pWork: 'Civil Engineer',
    doctorName: 'Dr. Hassan Al-Khatib', drAnest: 'Dr. Rami Saeed', surgType: 'Laparoscopic Cholecystectomy',
    type: 'Regular', roomNumber: '201', floor: '2', inSurgery: true, surgeryFinished: false, discharged: false,
    timeIn: isoNow(-240), timeInSurgery: isoNow(-55), dt: fmtShortDt(-240),
    alerts: 'Allergy', bloodGroup: 'O+', balanceDue: 650000, unpaid: true, openCharges: 1, hasDocuments: true,
    conditionDescription: 'Acute calculous cholecystitis, stable vitals pre-op.', notes: 'Penicillin allergy documented.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2602', pName: 'Zainab Kareem Hussein', pAge: 31, pSex: 'F', phone: '+9647714502210',
    momName: 'Suad', location: 'Baghdad - Karrada', pWork: 'Pharmacist',
    doctorName: 'Dr. Layla Kareem', drAnest: 'Dr. Rami Saeed', surgType: 'Elective Cesarean Section',
    type: 'Insurance', roomNumber: '205', floor: '2', inSurgery: false, surgeryFinished: true, discharged: false,
    timeIn: isoNow(-520), timeInSurgery: isoNow(-400), timeOutSurgery: isoNow(-310), floorEntryTime: isoNow(-295), dt: fmtShortDt(-520),
    alerts: '', bloodGroup: 'A+', balanceDue: 0, unpaid: false, openCharges: 0, hasDocuments: true,
    insCase: { number: 'INS-441' }, conditionDescription: 'Post-op Day 1, recovering well.', notes: 'Monitor BP q4h.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2603', pName: 'Youssef Ibrahim Al-Ani', pAge: 62, pSex: 'M', phone: '+9647809981203',
    momName: 'Mariam', location: 'Baghdad - Jadriya', pWork: 'Retired',
    doctorName: 'Dr. Nadia Mansour', drAnest: 'Dr. Zaid Nabil', surgType: 'Coronary Angiography + Stent',
    type: 'Catheterization', roomNumber: '301-ICU', floor: '3', inSurgery: false, surgeryFinished: true, discharged: false,
    timeIn: isoNow(-780), timeInSurgery: isoNow(-680), timeOutSurgery: isoNow(-610), floorEntryTime: isoNow(-590), dt: fmtShortDt(-780),
    alerts: 'Diabetic,High Risk', bloodGroup: 'B+', balanceDue: 1200000, unpaid: true, openCharges: 1, hasDocuments: true,
    cath: { contrastAllergy: false }, conditionDescription: 'LAD stent placed successfully; continuous ECG telemetry.', notes: 'Dual antiplatelet therapy started.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2604', pName: 'Huda Mohammed Al-Tamimi', pAge: 28, pSex: 'F', phone: '+9647708821144',
    momName: 'Noor', location: 'Baghdad - Zayouna', pWork: 'Architect',
    doctorName: 'Dr. Tariq Al-Rawi', drAnest: 'Dr. Rami Saeed', surgType: 'ACL Arthroscopic Reconstruction',
    type: 'Regular', roomNumber: '', floor: '', inSurgery: false, surgeryFinished: false, discharged: false,
    timeIn: isoNow(-75), dt: fmtShortDt(-75),
    alerts: '', bloodGroup: 'AB+', balanceDue: 350000, unpaid: true, openCharges: 0, hasDocuments: false,
    conditionDescription: 'Awaiting ward room assignment prior to scheduled afternoon OR slot.', notes: 'NPO since 06:00.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2605', pName: 'Ali Ridha Salman', pAge: 54, pSex: 'M', phone: '+9647723004411',
    momName: 'Hanaa', location: 'Baghdad - Adhamiya', pWork: 'Business Owner',
    doctorName: 'Dr. Omar Al-Jubouri', drAnest: '', surgType: 'Internal Medicine Observation',
    type: 'Regular', roomNumber: '101', floor: '1', inSurgery: false, surgeryFinished: false, discharged: false,
    timeIn: isoNow(-360), floorEntryTime: isoNow(-330), dt: fmtShortDt(-360),
    alerts: 'Allergy', bloodGroup: 'O-', balanceDue: 185000, unpaid: true, openCharges: 0, hasDocuments: false,
    conditionDescription: 'Hypertensive urgency stabilized on IV labetalol.', notes: 'Sulfa drug allergy.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2606', pName: 'Noor Al-Huda Majid', pAge: 39, pSex: 'F', phone: '+9647717765544',
    momName: 'Amira', location: 'Baghdad - Yarmouk', pWork: 'Teacher',
    doctorName: 'Dr. Hassan Al-Khatib', drAnest: 'Dr. Zaid Nabil', surgType: 'Thyroidectomy',
    type: 'Insurance', roomNumber: '104', floor: '1', inSurgery: true, surgeryFinished: false, discharged: false,
    timeIn: isoNow(-190), timeInSurgery: isoNow(-38), dt: fmtShortDt(-190),
    alerts: '', bloodGroup: 'A-', balanceDue: 0, unpaid: false, openCharges: 0, hasDocuments: true,
    insCase: { number: 'INS-442' }, conditionDescription: 'Multinodular goiter, currently in OR-2.', notes: 'Check serum calcium post-op.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2607', pName: 'Saif Al-Din Abbas', pAge: 19, pSex: 'M', phone: '+9647812239900',
    momName: 'Zuhoor', location: 'Baghdad - Dora', pWork: 'University Student',
    doctorName: 'Dr. Tariq Al-Rawi', drAnest: 'Dr. Rami Saeed', surgType: 'ORIF Right Tibia',
    type: 'Regular', roomNumber: '102', floor: '1', inSurgery: false, surgeryFinished: true, discharged: false,
    timeIn: isoNow(-960), timeInSurgery: isoNow(-820), timeOutSurgery: isoNow(-700), floorEntryTime: isoNow(-680), dt: fmtShortDt(-960),
    alerts: '', bloodGroup: 'B-', balanceDue: 420000, unpaid: true, openCharges: 0, hasDocuments: false,
    conditionDescription: 'Post-op neurovascular intact, pain well controlled.', notes: 'Elevate limb.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2608', pName: 'Mariam Jawad Kadhim', pAge: 67, pSex: 'F', phone: '+9647705567788',
    momName: 'Zahra', location: 'Baghdad - Kadhimiya', pWork: 'Homemaker',
    doctorName: 'Dr. Omar Al-Jubouri', drAnest: '', surgType: 'Pneumonia Management',
    type: 'Regular', roomNumber: '', floor: '', inSurgery: false, surgeryFinished: false, discharged: false,
    timeIn: isoNow(-35), dt: fmtShortDt(-35),
    alerts: 'Fall Risk', bloodGroup: 'O+', balanceDue: 0, unpaid: false, openCharges: 0, hasDocuments: false,
    conditionDescription: 'Community-acquired pneumonia, awaiting ward bed on Floor 2.', notes: 'SpO2 94% on 2L O2.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2598', pName: 'Karrar Fadhil Nouri', pAge: 42, pSex: 'M', phone: '+9647709911223',
    momName: 'Salma', location: 'Baghdad - Mansour', pWork: 'Accountant',
    doctorName: 'Dr. Hassan Al-Khatib', drAnest: 'Dr. Rami Saeed', surgType: 'Inguinal Hernia Repair',
    type: 'Regular', roomNumber: '202', floor: '2', inSurgery: false, surgeryFinished: true, discharged: true,
    timeIn: isoNow(-1600), timeOut: isoNow(-140), dt: fmtShortDt(-1600),
    alerts: '', bloodGroup: 'A+', balanceDue: 0, unpaid: false, openCharges: 0, hasDocuments: true,
    conditionDescription: 'Discharged home in good condition.', notes: 'Follow-up in 7 days.', enteredByUser: 'reception',
  },
  {
    pid: 'PF-2599', pName: 'Dina Samir Al-Douri', pAge: 35, pSex: 'F', phone: '+9647713348899',
    momName: 'Maha', location: 'Baghdad - Karada', pWork: 'Designer',
    doctorName: 'Dr. Layla Kareem', drAnest: 'Dr. Zaid Nabil', surgType: 'Diagnostic Laparoscopy',
    type: 'Insurance', roomNumber: '302-VIP', floor: '3', inSurgery: false, surgeryFinished: true, discharged: true,
    timeIn: isoNow(-1500), timeOut: isoNow(-95), dt: fmtShortDt(-1500),
    alerts: '', bloodGroup: 'B+', balanceDue: 0, unpaid: false, openCharges: 0, hasDocuments: true,
    conditionDescription: 'Uneventful recovery, cleared for discharge.', notes: '', enteredByUser: 'reception',
  },
];

const tasks = [
  { id: 101, pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', roomNumber: '201', floor: '2', type: 'medication', text: 'Ceftriaxone 1g IV slow push (Check allergy!)', dueAt: isoNow(-32), overdue: true, status: 'open', repeatHours: 12, createdBy: 'doctor' },
  { id: 102, pid: 'PF-2603', patientName: 'Youssef Ibrahim Al-Ani', roomNumber: '301-ICU', floor: '3', type: 'vitals', text: 'Full vitals + 12-lead ECG & troponin check', dueAt: isoNow(-14), overdue: true, status: 'open', repeatHours: 4, createdBy: 'doctor' },
  { id: 103, pid: 'PF-2605', patientName: 'Ali Ridha Salman', roomNumber: '101', floor: '1', type: 'medication', text: 'Amlodipine 5mg PO + check BP before dose', dueAt: isoNow(18), dueSoon: true, status: 'open', repeatHours: 24, createdBy: 'doctor' },
  { id: 104, pid: 'PF-2602', patientName: 'Zainab Kareem Hussein', roomNumber: '205', floor: '2', type: 'medication', text: 'Paracetamol 1g IV infusion for post-op analgesia', dueAt: isoNow(35), dueSoon: true, status: 'open', repeatHours: 8, createdBy: 'doctor' },
  { id: 105, pid: 'PF-2607', patientName: 'Saif Al-Din Abbas', roomNumber: '102', floor: '1', type: 'note', text: 'Check distal pulse, capillary refill & dressing site', dueAt: isoNow(95), status: 'open', repeatHours: 6, createdBy: 'nurse' },
  { id: 106, pid: 'PF-2603', patientName: 'Youssef Ibrahim Al-Ani', roomNumber: '301-ICU', floor: '3', type: 'medication', text: 'Clopidogrel 75mg + Aspirin 100mg PO', dueAt: isoNow(140), status: 'open', repeatHours: 24, createdBy: 'doctor' },
];

const notifications = [
  { id: 1, type: 'lab_result', pid: 'PF-2603', read: false, createdAt: isoNow(-12), params: { name: 'Youssef Ibrahim Al-Ani', test: 'Potassium (K+)', value: '6.3 mmol/L', abnormal: true } },
  { id: 2, type: 'medication_due', pid: 'PF-2601', read: false, createdAt: isoNow(-25), params: { name: 'Mustafa Ali Al-Saadi', task: 'Ceftriaxone 1g IV (Allergy flagged)' } },
  { id: 3, type: 'blood_request', pid: 'PF-2606', read: false, createdAt: isoNow(-40), params: { name: 'Noor Al-Huda Majid', urgency: 'urgent', bags: 2, component: 'PRBC' } },
  { id: 4, type: 'patient_admitted', pid: 'PF-2608', read: true, createdAt: isoNow(-45), params: { name: 'Mariam Jawad Kadhim' } },
  { id: 5, type: 'change_pending', pid: 'PF-2603', read: false, createdAt: isoNow(-60), params: { kind: 'discount', number: 'INV-2026-0812', name: 'Youssef Ibrahim Al-Ani' } },
];

const labTests = [
  { id: 1, code: 'CBC-WBC', name: 'WBC', group: 'CBC', department: 'Hematology', unit: '10^9/L', refMale: '4.0-11.0', refFemale: '4.0-11.0', refChild: '5.0-13.5', active: true },
  { id: 2, code: 'HGB', name: 'Hemoglobin (Hgb)', group: 'CBC', department: 'Hematology', unit: 'g/dL', refMale: '13.5-17.5', refFemale: '12.0-15.5', refChild: '11.5-14.5', active: true },
  { id: 3, code: 'PLT', name: 'Platelets', group: 'CBC', department: 'Hematology', unit: '10^9/L', refMale: '150-400', refFemale: '150-400', refChild: '150-450', active: true },
  { id: 4, code: 'K', name: 'Potassium (K+)', group: 'Electrolytes', department: 'Chemistry', unit: 'mmol/L', refMale: '3.5-5.1', refFemale: '3.5-5.1', refChild: '3.4-4.7', active: true },
  { id: 5, code: 'NA', name: 'Sodium (Na+)', group: 'Electrolytes', department: 'Chemistry', unit: 'mmol/L', refMale: '136-145', refFemale: '136-145', refChild: '136-145', active: true },
  { id: 6, code: 'CREA', name: 'Creatinine', group: 'Renal Profile', department: 'Chemistry', unit: 'mg/dL', refMale: '0.7-1.3', refFemale: '0.6-1.1', refChild: '0.3-0.7', active: true },
  { id: 7, code: 'GLU', name: 'Fasting Glucose', group: 'Chemistry', department: 'Chemistry', unit: 'mg/dL', refMale: '70-100', refFemale: '70-100', refChild: '70-100', active: true },
  { id: 8, code: 'TSH', name: 'TSH', group: 'Thyroid Panel', department: 'Hormones', unit: 'mIU/L', refMale: '0.4-4.0', refFemale: '0.4-4.0', refChild: '0.7-6.4', active: true },
];

const labOrders = [
  { id: 301, pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', patientAge: '46', patientSex: 'M', patientDoctor: 'Dr. Hassan Al-Khatib', code: 'CBC-WBC', testName: 'WBC', priority: 'urgent', status: 'ordered', orderedAt: isoNow(-45) },
  { id: 302, pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', patientAge: '46', patientSex: 'M', patientDoctor: 'Dr. Hassan Al-Khatib', code: 'HGB', testName: 'Hemoglobin (Hgb)', priority: 'urgent', status: 'ordered', orderedAt: isoNow(-45) },
  { id: 303, pid: 'PF-2608', patientName: 'Mariam Jawad Kadhim', patientAge: '67', patientSex: 'F', patientDoctor: 'Dr. Omar Al-Jubouri', code: 'CREA', testName: 'Creatinine', priority: 'routine', status: 'ordered', orderedAt: isoNow(-25) },
  { id: 304, pid: 'PF-2603', patientName: 'Youssef Ibrahim Al-Ani', patientAge: '62', patientSex: 'M', patientDoctor: 'Dr. Nadia Mansour', code: 'K', testName: 'Potassium (K+)', priority: 'urgent', status: 'resulted', orderedAt: isoNow(-120), resultedAt: isoNow(-82) },
];

const labReports = [
  { id: 401, sampleId: 'LAB-2611-4012', pid: 'PF-2603', patientName: 'Youssef Ibrahim Al-Ani', age: '62', ageUnit: 'Years', gender: 'Male', doctor: 'Dr. Nadia Mansour', day: dayStr(0), panels: ['Electrolytes', 'Renal Profile'], results: { 4: '6.3', 5: '139', 6: '1.6' }, notes: 'Critical K+ phoned to ICU resident.' },
  { id: 402, sampleId: 'LAB-2611-4013', pid: 'PF-2602', patientName: 'Zainab Kareem Hussein', age: '31', ageUnit: 'Years', gender: 'Female', doctor: 'Dr. Layla Kareem', day: dayStr(0), panels: ['CBC'], results: { 1: '9.4', 2: '11.2', 3: '245' }, notes: 'Post-op Day 1 check.' },
  { id: 403, sampleId: 'LAB-2611-3998', pid: 'PF-2605', patientName: 'Ali Ridha Salman', age: '54', ageUnit: 'Years', gender: 'Male', doctor: 'Dr. Omar Al-Jubouri', day: dayStr(-1), panels: ['Chemistry'], results: { 7: '148', 6: '1.1' }, notes: '' },
  { id: 404, sampleId: 'LAB-2611-3981', pid: 'PF-2607', patientName: 'Saif Al-Din Abbas', age: '19', ageUnit: 'Years', gender: 'Male', doctor: 'Dr. Tariq Al-Rawi', day: dayStr(-2), panels: ['CBC'], results: { 1: '7.8', 2: '14.1', 3: '290' }, notes: '' },
];

const pharmacyDrugs = [
  { id: 1, name: 'Ceftriaxone IV', strength: '1g Vial', dosage: '1g IV q12h', unitPrice: 6000, stock: 140 },
  { id: 2, name: 'Paracetamol IV', strength: '1g / 100mL', dosage: '1g IV q8h PRN', unitPrice: 4500, stock: 220 },
  { id: 3, name: 'Omeprazole IV', strength: '40mg Vial', dosage: '40mg IV OD', unitPrice: 5000, stock: 95 },
  { id: 4, name: 'Clopidogrel', strength: '75mg Tab', dosage: '1 tab PO OD', unitPrice: 12000, stock: 80 },
  { id: 5, name: 'Enoxaparin', strength: '40mg Prefilled', dosage: '40mg SC OD', unitPrice: 9500, stock: 64 },
  { id: 6, name: 'Amlodipine', strength: '5mg Tab', dosage: '1 tab PO OD', unitPrice: 7000, stock: 110 },
];

const pharmacyRx = [
  { id: 1, number: 1041, day: dayStr(0), pid: 'PF-2602', patient: 'Zainab Kareem Hussein', age: '31', sex: 'F', doctor: 'Dr. Layla Kareem', pharmacist: 'pharmacy', status: 'account', discount: 0, taxPct: 0, subtotal: 23000, tax: 0, total: 23000, cancelled: false, lines: [{ drugId: 2, name: 'Paracetamol IV', strength: '1g / 100mL', count: 3, dosage: 'q8h', unitPrice: 4500 }, { drugId: 5, name: 'Enoxaparin', strength: '40mg', count: 1, dosage: 'SC OD', unitPrice: 9500 }] },
  { id: 2, number: 1042, day: dayStr(0), pid: 'PF-2605', patient: 'Ali Ridha Salman', age: '54', sex: 'M', doctor: 'Dr. Omar Al-Jubouri', pharmacist: 'pharmacy', status: 'cash', discount: 0, taxPct: 0, subtotal: 14000, tax: 0, total: 14000, cancelled: false, allergy: 'Sulfa', lines: [{ drugId: 6, name: 'Amlodipine', strength: '5mg Tab', count: 2, dosage: 'OD', unitPrice: 7000 }] },
];

const billingServices = [
  { id: 1, name: 'Laparoscopic Cholecystectomy Package', category: 'Surgery', price: 1450000, active: true },
  { id: 2, name: 'Coronary Angiography + Stent', category: 'Cath Lab', price: 2800000, active: true },
  { id: 3, name: 'Private Ward Room (Per Night)', category: 'Accommodation', price: 200000, active: true },
  { id: 4, name: 'ICU Monitoring (Per Night)', category: 'Accommodation', price: 450000, active: true },
  { id: 5, name: 'Complete Blood Count (CBC)', category: 'Laboratory', price: 15000, active: true },
  { id: 6, name: 'Chest CT Scan (High Resolution)', category: 'Imaging', price: 140000, active: true },
  { id: 7, name: 'Crossmatched PRBC Unit', category: 'Blood Bank', price: 85000, active: true },
];

const invoices = [
  { id: 1, number: 'INV-2026-0811', pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', doctorName: 'Dr. Hassan Al-Khatib', createdAt: isoNow(-210), subtotal: 1450000, discount: 0, total: 1450000, paid: 800000, balance: 650000, status: 'partial', items: [{ description: 'Laparoscopic Cholecystectomy Package', amount: 1450000 }] },
  { id: 2, number: 'INV-2026-0812', pid: 'PF-2603', patientName: 'Youssef Ibrahim Al-Ani', doctorName: 'Dr. Nadia Mansour', createdAt: isoNow(-620), subtotal: 3250000, discount: 50000, total: 3200000, paid: 2000000, balance: 1200000, status: 'partial', items: [{ description: 'Coronary Angiography + Stent', amount: 2800000 }, { description: 'ICU Monitoring (1 Night)', amount: 450000 }] },
  { id: 3, number: 'INV-2026-0813', pid: 'PF-2598', patientName: 'Karrar Fadhil Nouri', doctorName: 'Dr. Hassan Al-Khatib', createdAt: isoNow(-320), subtotal: 950000, discount: 0, total: 950000, paid: 950000, balance: 0, status: 'paid', items: [{ description: 'Inguinal Hernia Repair', amount: 950000 }] },
  { id: 4, number: 'INV-2026-0814', pid: 'PF-2607', patientName: 'Saif Al-Din Abbas', doctorName: 'Dr. Tariq Al-Rawi', createdAt: isoNow(-740), subtotal: 1120000, discount: 0, total: 1120000, paid: 700000, balance: 420000, status: 'partial', items: [{ description: 'ORIF Right Tibia', amount: 1120000 }] },
];

const bloodUnits = [
  { id: 1, unitNo: 'BB-9901', group: 'O+', component: 'PRBC', status: 'available', usable: true, expiryDate: dayStr(12), collectedAt: dayStr(-18) },
  { id: 2, unitNo: 'BB-9902', group: 'O+', component: 'PRBC', status: 'available', usable: true, expiryDate: dayStr(4), collectedAt: dayStr(-26) },
  { id: 3, unitNo: 'BB-9903', group: 'A+', component: 'PRBC', status: 'reserved', usable: true, expiryDate: dayStr(15), crossmatch: { id: 1, patientName: 'Noor Al-Huda Majid' } },
  { id: 4, unitNo: 'BB-9904', group: 'A-', component: 'PRBC', status: 'available', usable: true, expiryDate: dayStr(9) },
  { id: 5, unitNo: 'BB-9905', group: 'B+', component: 'FFP', status: 'available', usable: true, expiryDate: dayStr(60) },
  { id: 6, unitNo: 'BB-9906', group: 'O-', component: 'PRBC', status: 'available', usable: true, expiryDate: dayStr(6) },
];

const radOrders = [
  { id: 1, pid: 'PF-2608', patientName: 'Mariam Jawad Kadhim', examName: 'Chest X-Ray PA', modality: 'X-Ray', priority: 'urgent', status: 'ordered', doctorName: 'Dr. Omar Al-Jubouri', patientDoctor: 'Dr. Omar Al-Jubouri', roomNumber: '104', floor: '1', orderedAt: isoNow(-30) },
  { id: 2, pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', examName: 'Abdominal Ultrasound (Post-Op)', modality: 'US', priority: 'routine', status: 'ordered', doctorName: 'Dr. Hassan Al-Khatib', patientDoctor: 'Dr. Hassan Al-Khatib', roomNumber: '201', floor: '2', orderedAt: isoNow(-18) },
  { id: 3, pid: 'PF-2607', patientName: 'Saif Al-Din Abbas', examName: 'Right Tibia Post-Op AP/Lat', modality: 'X-Ray', priority: 'routine', status: 'reported', doctorName: 'Dr. Tariq Al-Rawi', patientDoctor: 'Dr. Tariq Al-Rawi', roomNumber: '302', floor: '3', orderedAt: isoNow(-420), reportedAt: isoNow(-360), findings: 'Satisfactory plate and screw alignment. No hardware complication.' },
];

const orRooms = [
  { id: 1, name: 'OR-1 (General & Lap)', active: true },
  { id: 2, name: 'OR-2 (Endocrine & ENT)', active: true },
  { id: 3, name: 'OR-3 (Orthopedics)', active: true },
  { id: 4, name: 'Cath Lab 1', active: true },
];

const orBookings = [
  { id: 1, pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', roomId: 1, roomName: 'OR-1 (General & Lap)', surgeon: 'Dr. Hassan Al-Khatib', operation: 'Laparoscopic Cholecystectomy', startAt: isoNow(-55), endAt: isoNow(35), status: 'in_progress' },
  { id: 2, pid: 'PF-2606', patientName: 'Noor Al-Huda Majid', roomId: 2, roomName: 'OR-2 (Endocrine & ENT)', surgeon: 'Dr. Hassan Al-Khatib', operation: 'Thyroidectomy', startAt: isoNow(-38), endAt: isoNow(60), status: 'in_progress' },
  { id: 3, pid: 'PF-2604', patientName: 'Huda Mohammed Al-Tamimi', roomId: 3, roomName: 'OR-3 (Orthopedics)', surgeon: 'Dr. Tariq Al-Rawi', operation: 'ACL Arthroscopic Reconstruction', startAt: isoNow(90), endAt: isoNow(210), status: 'scheduled' },
];

const letters = [
  { id: 1, number: 'LTR-2026-0194', direction: 'outgoing', kind: 'medical_report', letterType: 'medical_report', date: dayStr(0), issuedAt: isoNow(-95), pid: 'PF-2602', patientName: 'Zainab Kareem Hussein', subject: 'Medical Report — Zainab Kareem Hussein', recipient: 'Ministry of Health', correspondent: 'Ministry of Health', writer: 'writer', writerName: 'Writer Desk', createdBy: 'writer', status: 'issued', body: 'This is to certify that the above-mentioned patient underwent an elective procedure and is recovering well.' },
  { id: 2, number: 'LTR-2026-0195', direction: 'outgoing', kind: 'confirmation', letterType: 'confirmation', date: dayStr(0), issuedAt: isoNow(-45), pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', subject: 'Admission Confirmation — Mustafa Ali Al-Saadi', recipient: 'Employer HR Department', correspondent: 'Employer HR Department', writer: 'writer', writerName: 'Writer Desk', createdBy: 'writer', status: 'draft', body: 'Patient admitted for laparoscopic surgery on today\'s date.' },
  { id: 3, number: 'LTR-2026-0193', direction: 'outgoing', kind: 'sick_leave', letterType: 'sick_leave', date: dayStr(-1), issuedAt: isoNow(-1440), pid: 'PF-2607', patientName: 'Saif Al-Din Abbas', subject: 'Post-Operative Medical Leave (14 Days)', recipient: 'University Administration', correspondent: 'University Administration', writer: 'writer', writerName: 'Writer Desk', createdBy: 'writer', status: 'issued', body: 'Recommended 14 days rest following right tibia internal fixation.' },
];

const insuranceCases = [
  { number: 441, date: dayStr(0), day: dayStr(0), pid: 'PF-2602', name: 'Zainab Kareem Hussein', patientName: 'Zainab Kareem Hussein', doctor: 'Dr. Layla Kareem', operation: 'C-Section Delivery', insurer: 'National Health Fund', status: 'approved', total: 1850000, covered: 1480000, dirShare: 1480000, patientShare: 370000 },
  { number: 442, date: dayStr(0), day: dayStr(0), pid: 'PF-2606', name: 'Noor Al-Huda Majid', patientName: 'Noor Al-Huda Majid', doctor: 'Dr. Hassan Al-Khatib', operation: 'Thyroidectomy', insurer: 'Al-Rafidain Insurance', status: 'pending', total: 1320000, covered: 1056000, dirShare: 1056000, patientShare: 264000 },
  { number: 443, date: dayStr(-1), day: dayStr(-1), pid: 'PF-2603', name: 'Youssef Ibrahim Al-Ani', patientName: 'Youssef Ibrahim Al-Ani', doctor: 'Dr. Nadia Mansour', operation: 'Coronary Angiography', insurer: 'National Health Fund', status: 'approved', total: 2800000, covered: 2240000, dirShare: 2240000, patientShare: 560000 },
];

const theatreRecords = [
  { id: 1, number: 201, pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', operation: 'Laparoscopic Cholecystectomy', opDay: dayStr(0), opTime: '09:30', surgeon: 'Dr. Hassan Al-Khatib', theatre: 'OR-1', anaesthetist: 'Dr. Rami Saeed', status: 'open', waiting: false, items: [{ id: 1, name: 'Trocar 10mm', count: 2 }, { id: 2, name: 'Endo-Clip Cartridge', count: 1 }] },
  { id: 2, number: 202, pid: 'PF-2606', patientName: 'Noor Al-Huda Majid', operation: 'Thyroidectomy', opDay: dayStr(0), opTime: '10:15', surgeon: 'Dr. Hassan Al-Khatib', theatre: 'OR-2', anaesthetist: 'Dr. Zaid Nabil', status: 'open', waiting: false, items: [{ id: 3, name: 'Vicryl 3-0 Suture', count: 3 }] },
];

const theatreSupplies = [
  { id: 1, name: 'Trocar 10mm' }, { id: 2, name: 'Endo-Clip Cartridge' }, { id: 3, name: 'Vicryl 3-0 Suture' },
  { id: 4, name: 'Surgical Gauze Pack' }, { id: 5, name: 'Endotracheal Tube 7.5' }, { id: 6, name: 'Harmonic Scalpel Tip' },
];

// ------------------------------------------------------------------ Auth Middleware
function getUser(req) {
  const auth = req.headers.authorization || '';
  const token = auth.startsWith('Bearer ') ? auth.slice(7).trim() : null;
  if (!token) return null;
  return sessions.get(token) || null;
}

function requireAuth(req, res, next) {
  const u = getUser(req);
  if (!u) return res.status(401).json({ error: 'Unauthorized', code: 'unauthorized' });
  req.user = u;
  next();
}

// ------------------------------------------------------------------ Public Routes
app.get('/api/health', (_req, res) => {
  res.json({
    ok: true,
    demo: true,
    version: '1.26.0-advanced-ui',
    uptimeSeconds: Math.floor((Date.now() - STARTED_AT) / 1000),
    database: true,
  });
});

app.get('/api/settings/branding', (_req, res) => res.json(branding));

app.post('/api/login', (req, res) => {
  const username = String(req.body?.username || '').trim().toLowerCase();
  const found = users.find((u) => u.username.toLowerCase() === username && !u.disabled);
  if (!found) {
    return res.status(401).json({ error: 'Invalid username or password', code: 'invalid_credentials' });
  }
  const token = crypto.randomBytes(24).toString('hex');
  sessions.set(token, found);
  res.json({ token, user: { id: found.id, username: found.username, role: found.role, mustChangePassword: false } });
});

app.post('/api/logout', (req, res) => {
  const auth = req.headers.authorization || '';
  if (auth.startsWith('Bearer ')) sessions.delete(auth.slice(7).trim());
  res.json({ ok: true });
});

// ------------------------------------------------------------------ Authenticated API
app.use('/api', requireAuth);

app.get('/api/me', (req, res) => res.json({ id: req.user.id, username: req.user.username, role: req.user.role, mustChangePassword: false }));
app.get('/api/access', (_req, res) => res.json({ features: {} }));
app.get('/api/backup/status', (_req, res) => res.json({ failed: false, stale: false, lastSuccessAt: isoNow(-90) }));

// Dashboard & Roles
function computeRoleCards() {
  const active = patients.filter((p) => !p.discharged);
  const inSurg = active.filter((p) => p.inSurgery).length;
  const openTasks = tasks.filter((t) => t.status === 'open');
  const lateTasks = openTasks.filter((t) => t.overdue).length;
  const pendingLab = labOrders.filter((o) => o.status === 'ordered').length;
  const pendingRad = radOrders.filter((o) => o.status === 'ordered').length;
  const unpaidInv = invoices.filter((i) => i.balance > 0).length;

  return [
    { role: 'Admin', users: 1, online: 1, alerts: 1, metrics: { changesWaiting: 1 }, series: {} },
    { role: 'Reception', users: 2, online: 2, alerts: 0, metrics: { registrationsToday: 6 }, series: { registrationsToday: [4, 6] } },
    { role: 'Nurse', users: 6, online: 4, alerts: lateTasks, metrics: { inHospital: active.length, overdueTasks: lateTasks }, series: { inHospital: [7, active.length] } },
    { role: 'Doctor', users: 5, online: 3, alerts: 0, metrics: { inSurgery: inSurg }, series: { inSurgery: [1, inSurg] } },
    { role: 'Theatre', users: 3, online: 2, alerts: 0, metrics: { inTheatre: theatreRecords.filter((r) => r.status === 'open').length }, series: {} },
    { role: 'Lab', users: 3, online: 2, alerts: pendingLab > 0 ? 1 : 0, metrics: { pendingOrders: pendingLab, resultsToday: labReports.filter((r) => r.day === dayStr(0)).length, bloodCheckDone: 1 }, series: { resultsToday: [2, 2] } },
    { role: 'Radiology', users: 2, online: 1, alerts: 0, metrics: { pendingExams: pendingRad, reportsToday: 1 }, series: { reportsToday: [1, 1] } },
    { role: 'Pharmacist', users: 3, online: 2, alerts: 0, metrics: { rxToday: pharmacyRx.length }, series: {} },
    { role: 'Billing', users: 3, online: 2, alerts: unpaidInv > 0 ? 1 : 0, metrics: { unpaidInvoices: unpaidInv }, series: {} },
    { role: 'Accountant', users: 1, online: 0, alerts: 0, metrics: { sheetsToday: 2 }, series: {} },
    { role: 'Writer', users: 2, online: 1, alerts: 0, metrics: { lettersToday: letters.length }, series: { lettersToday: [1, letters.length] } },
    { role: 'Insurance', users: 2, online: 1, alerts: 0, metrics: { casesToday: insuranceCases.length }, series: { casesToday: [1, insuranceCases.length] } },
  ];
}

app.get('/api/admin/roles', (_req, res) => res.json(computeRoleCards()));
app.get('/api/admin/roles/:role', (req, res) => {
  const role = req.params.role;
  res.json({
    role,
    users: users.filter((u) => u.role === role),
    access: {},
    notifications: {},
    metrics: computeRoleCards().find((c) => c.role === role)?.metrics || {},
  });
});

app.get('/api/dashboard/summary', (_req, res) => {
  const active = patients.filter((p) => !p.discharged);
  const assigned = active.filter((p) => p.roomNumber || p.floor);
  const occupiedSet = new Set(assigned.map((p) => `${p.floor}-${p.roomNumber}`));
  res.json({
    totalActive: active.length,
    todayAdmissions: 6,
    todayDischarges: patients.filter((p) => p.discharged).length,
    inSurgeryCount: active.filter((p) => p.inSurgery).length,
    assignedCount: assigned.length,
    unassignedCount: active.length - assigned.length,
    occupiedRooms: occupiedSet.size,
    recent: patients.slice(0, 10),
  });
});

app.get('/api/dept/:dept', (req, res) => {
  const dept = req.params.dept;
  const active = patients.filter((p) => !p.discharged);
  const noRoom = active.filter((p) => !(p.roomNumber || p.floor)).length;
  const overdueTasks = tasks.filter((t) => t.status === 'open' && t.overdue).length;
  const pendingLab = labOrders.filter((o) => o.status === 'ordered').length;
  const pendingRad = radOrders.filter((o) => o.status !== 'reported' && o.status !== 'cancelled').length;
  const sevenDays = (vals) => vals.map((count, i) => ({ date: dayStr(i - 6), count }));

  if (dept === 'lab') {
    return res.json({
      dept,
      metrics: {
        pendingOrders: pendingLab,
        resultsToday: labReports.filter((r) => r.day === dayStr(0)).length,
        bloodCheckDone: 1,
        inHospital: active.length,
      },
      series: { pendingOrders: [4, pendingLab], resultsToday: [5, 7] },
      alerts: pendingLab > 0 ? 1 : 0,
      days: sevenDays([9, 12, 8, 14, 11, 10, 13]),
    });
  }
  if (dept === 'imaging') {
    return res.json({
      dept,
      metrics: {
        pendingExams: pendingRad,
        reportsToday: radOrders.filter((o) => o.status === 'reported').length,
        inHospital: active.length,
      },
      series: { pendingExams: [3, pendingRad], reportsToday: [4, 5] },
      alerts: pendingRad > 0 ? 1 : 0,
      days: sevenDays([4, 6, 5, 7, 6, 5, 8]),
    });
  }
  return res.json({
    dept,
    metrics: {
      inHospital: active.length,
      waitingForRoom: noRoom,
      inSurgery: active.filter((p) => p.inSurgery).length,
      overdueTasks,
    },
    series: { inHospital: [7, active.length], waitingForRoom: [2, noRoom], overdueTasks: [2, overdueTasks] },
    alerts: overdueTasks,
    days: sevenDays([6, 8, 7, 9, 8, 7, active.length]),
    items: active.slice(0, 6),
  });
});

// Patients
app.get('/api/patients/sync', (_req, res) => {
  res.json({
    full: true,
    cursor: Date.now(),
    patients: patients.filter((p) => !p.discharged),
    removed: [],
  });
});

app.get('/api/patients/doctor-names', (_req, res) => res.json(doctors.map((d) => d.name)));

app.get('/api/patients/lookup', (req, res) => {
  const q = String(req.query.q || '').trim().toLowerCase();
  const list = patients.filter((p) => !q || [p.pName, p.pid, p.phone].some((v) => String(v || '').toLowerCase().includes(q)));
  res.json(list.slice(0, 20));
});

app.get('/api/patients/search', (req, res) => {
  const { q = '', stay = 'active', surgery = 'all', room = 'all', sex = 'all', doctor = 'all', type = 'all', sort = 'newest', offset = '0', limit = '50' } = req.query;
  const needle = String(q).trim().toLowerCase();
  let list = patients.filter((p) => {
    if (stay === 'active' && p.discharged) return false;
    if (stay === 'discharged' && !p.discharged) return false;
    if (surgery === 'inSurgery' && !p.inSurgery) return false;
    if (surgery === 'finished' && !p.surgeryFinished) return false;
    if (room === 'assigned' && !(p.roomNumber || p.floor)) return false;
    if (room === 'unassigned' && (p.roomNumber || p.floor)) return false;
    if (sex !== 'all' && p.pSex !== sex) return false;
    if (doctor !== 'all' && p.doctorName !== doctor) return false;
    if (type !== 'all' && p.type !== type) return false;
    if (needle && ![p.pName, p.pid, p.phone, p.doctorName, p.roomNumber, p.surgType].some((v) => String(v || '').toLowerCase().includes(needle))) return false;
    return true;
  });
  if (sort === 'nameAsc') list = list.slice().sort((a, b) => String(a.pName).localeCompare(String(b.pName)));
  else if (sort === 'nameDesc') list = list.slice().sort((a, b) => String(b.pName).localeCompare(String(a.pName)));
  else if (sort === 'oldest') list = list.slice().reverse();
  const off = Math.max(0, parseInt(offset, 10) || 0);
  const lim = Math.max(1, parseInt(limit, 10) || 50);
  const slice = list.slice(off, off + lim);
  res.setHeader('x-total-count', String(list.length));
  res.setHeader('x-has-more', off + slice.length < list.length ? '1' : '0');
  res.json(slice);
});

app.post('/api/patients/register', (req, res) => {
  const b = req.body || {};
  const pid = b.pid || `PF-${2610 + patients.length}`;
  const created = {
    pid,
    pName: b.pName || 'Unnamed Patient',
    pAge: Number(b.pAge) || null,
    pSex: b.pSex || 'M',
    phone: b.phone || '',
    momName: b.momName || '',
    location: b.location || '',
    pWork: b.pWork || '',
    doctorName: b.doctorName || doctors[0].name,
    drAnest: b.drAnest || '',
    surgType: b.surgType || '',
    type: b.type || 'Regular',
    roomNumber: b.roomNumber || '',
    floor: b.floor || '',
    inSurgery: !!b.inSurgery,
    surgeryFinished: false,
    discharged: false,
    timeIn: isoNow(0),
    dt: fmtShortDt(0),
    alerts: b.alerts || '',
    bloodGroup: b.bloodGroup || '',
    balanceDue: 0,
    unpaid: false,
    openCharges: 0,
    conditionDescription: b.conditionDescription || '',
    notes: b.notes || '',
    enteredByUser: req.user.username,
  };
  patients.unshift(created);
  res.status(201).json(created);
});

app.get('/api/patients/:pid', (req, res) => {
  const p = patients.find((x) => x.pid === req.params.pid);
  if (!p) return res.status(404).json({ error: 'Patient not found' });
  res.json(p);
});

app.put('/api/patients/:pid', (req, res) => {
  const p = patients.find((x) => x.pid === req.params.pid);
  if (!p) return res.status(404).json({ error: 'Patient not found' });
  Object.assign(p, req.body || {});
  res.json(p);
});

app.delete('/api/patients/:pid', (req, res) => {
  const i = patients.findIndex((x) => x.pid === req.params.pid);
  if (i >= 0) patients.splice(i, 1);
  res.json({ ok: true });
});

app.get('/api/patients/:pid/movements', (req, res) => {
  const p = patients.find((x) => x.pid === req.params.pid);
  if (!p) return res.json([]);
  const out = [{ action: 'Registered', at: p.timeIn, by: p.enteredByUser || 'reception' }];
  if (p.roomNumber) out.push({ action: 'Room assigned', at: p.floorEntryTime || p.timeIn, by: 'rooms', details: `Room ${p.roomNumber} · Floor ${p.floor}` });
  if (p.surgeryFinished) out.push({ action: 'Surgery finished', at: p.timeOutSurgery || isoNow(-60), by: 'doctor' });
  if (p.discharged) out.push({ action: 'Discharged', at: p.timeOut || isoNow(-30), by: 'nurse' });
  res.json(out);
});

app.post('/api/patients/:pid/assign-floor', (req, res) => {
  const p = patients.find((x) => x.pid === req.params.pid);
  if (!p) return res.status(404).json({ error: 'Patient not found' });
  p.roomNumber = req.body?.roomNumber ?? p.roomNumber;
  p.floor = req.body?.floor ?? p.floor;
  p.floorEntryTime = isoNow(0);
  res.json(p);
});

app.post('/api/patients/:pid/finish-surgery', (req, res) => {
  const p = patients.find((x) => x.pid === req.params.pid);
  if (!p) return res.status(404).json({ error: 'Patient not found' });
  p.inSurgery = false;
  p.surgeryFinished = true;
  p.timeOutSurgery = isoNow(0);
  res.json(p);
});

app.post('/api/patients/:pid/discharge', (req, res) => {
  const p = patients.find((x) => x.pid === req.params.pid);
  if (!p) return res.status(404).json({ error: 'Patient not found' });
  p.discharged = true;
  p.inSurgery = false;
  p.timeOut = isoNow(0);
  res.json(p);
});

// Rooms
function enrichRooms() {
  const active = patients.filter((p) => !p.discharged);
  return rooms.map((r) => {
    const occupied = active.filter((p) => String(p.roomNumber) === String(r.roomNumber) && String(p.floor) === String(r.floor)).length;
    return { ...r, occupied, available: Math.max(0, r.bedCount - occupied) };
  });
}
app.get('/api/rooms', (_req, res) => res.json(enrichRooms()));
app.post('/api/rooms', (req, res) => {
  const r = { id: uid(), roomNumber: req.body.roomNumber, floor: req.body.floor, bedCount: Number(req.body.bedCount) || 1, dailyRate: req.body.dailyRate ?? null, active: true };
  rooms.push(r);
  res.status(201).json(r);
});
app.put('/api/rooms/:id', (req, res) => {
  const r = rooms.find((x) => x.id === Number(req.params.id));
  if (!r) return res.status(404).json({ error: 'Room not found' });
  Object.assign(r, req.body || {});
  res.json(r);
});

// Nursing Tasks
app.get('/api/tasks', (req, res) => {
  const pid = req.query.pid;
  const list = pid ? tasks.filter((t) => t.pid === pid) : tasks;
  res.setHeader('x-total-count', String(list.length));
  res.setHeader('x-has-more', '0');
  res.json(list);
});
app.post('/api/tasks', (req, res) => {
  const p = patients.find((x) => x.pid === req.body.pid);
  const t = { id: uid(), pid: req.body.pid, patientName: p?.pName || req.body.patientName || req.body.pid, roomNumber: p?.roomNumber || '', floor: p?.floor || '', type: req.body.type || 'medication', text: req.body.text || '', dueAt: req.body.dueAt || isoNow(30), repeatHours: req.body.repeatHours ?? null, status: 'open', createdBy: req.user.username };
  tasks.unshift(t);
  res.status(201).json(t);
});
app.post('/api/tasks/:id/done', (req, res) => {
  const t = tasks.find((x) => x.id === Number(req.params.id));
  if (t) { t.status = 'done'; t.completedAt = isoNow(0); t.outcome = req.body?.outcome || 'given'; }
  res.json(t || { ok: true });
});
app.delete('/api/tasks/:id', (req, res) => {
  const t = tasks.find((x) => x.id === Number(req.params.id));
  if (t) t.status = 'cancelled';
  res.json({ ok: true });
});

// Notifications
app.get('/api/notifications', (_req, res) => {
  res.json({ items: notifications, unread: notifications.filter((n) => !n.read).length });
});
app.post('/api/notifications/:id/read', (req, res) => {
  const n = notifications.find((x) => x.id === Number(req.params.id));
  if (n) n.read = true;
  res.json({ unread: notifications.filter((x) => !x.read).length });
});
app.post('/api/notifications/read-all', (_req, res) => {
  notifications.forEach((n) => { n.read = true; });
  res.json({ unread: 0 });
});

// OR & Theatre
app.get('/api/or/rooms', (_req, res) => res.json(orRooms));
app.get('/api/or/bookings', (_req, res) => {
  res.setHeader('x-total-count', String(orBookings.length));
  res.setHeader('x-has-more', '0');
  res.json(orBookings);
});
app.get('/api/theatre/patients', (_req, res) => res.json(patients.filter((p) => !p.discharged)));
app.get('/api/theatre/records', (_req, res) => res.json(theatreRecords));
app.get('/api/theatre/records/:id', (req, res) => res.json(theatreRecords.find((r) => r.id === Number(req.params.id)) || theatreRecords[0]));
app.get('/api/theatre/supplies', (_req, res) => res.json(theatreSupplies));
app.get('/api/theatre/settings', (_req, res) => res.json({ orientation: 'portrait', hospital: branding.nameEn }));

// Lab
app.get('/api/lab/tests', (_req, res) => res.json(labTests));
app.get('/api/lab/tests/catalog', (_req, res) => res.json(labTests));
app.get('/api/lab/settings', (_req, res) => res.json({ hospital: branding.nameEn, includeEmpty: false }));
app.get('/api/lab/orders', (req, res) => {
  const st = req.query.status;
  const list = st ? labOrders.filter((o) => o.status === st) : labOrders;
  res.setHeader('x-total-count', String(list.length));
  res.setHeader('x-has-more', '0');
  res.json(list);
});
app.get('/api/lab/reports', (req, res) => {
  const { day, pid } = req.query;
  const list = labReports.filter((r) => (!day || r.day === day) && (!pid || r.pid === pid));
  res.json(list);
});
app.post('/api/lab/reports', (req, res) => {
  const rep = { id: uid(), ...req.body };
  labReports.unshift(rep);
  res.status(201).json(rep);
});

// Pharmacy
app.get('/api/pharmacy/drugs', (_req, res) => res.json(pharmacyDrugs));
app.post('/api/pharmacy/drugs', (req, res) => {
  const d = { id: uid(), ...req.body };
  pharmacyDrugs.push(d);
  res.status(201).json(d);
});
app.get('/api/pharmacy/next-number', (_req, res) => res.json({ number: 1041 + pharmacyRx.length }));
app.get('/api/pharmacy/rx', (_req, res) => {
  res.setHeader('x-total-count', String(pharmacyRx.length));
  res.setHeader('x-has-more', '0');
  res.json(pharmacyRx);
});
app.post('/api/pharmacy/rx', (req, res) => {
  const r = { id: uid(), number: 1041 + pharmacyRx.length, ...req.body };
  pharmacyRx.unshift(r);
  res.status(201).json(r);
});
app.get('/api/pharmacy/patients', (_req, res) => res.json(patients.filter((p) => !p.discharged).map((p) => ({ pid: p.pid, patient: p.pName, age: p.pAge, sex: p.pSex, phone: p.phone, allergy: p.alerts }))) );
app.get('/api/pharmacy/settings', (_req, res) => res.json({ paper: 'a5', hospital: branding.nameEn }));

// Billing & Money
app.get('/api/money/dashboard', (_req, res) => {
  res.json({
    todayInIqd: 4450000,
    todayOutIqd: 180000,
    todayUsdCents: 25000,
    owedByPatients: invoices.reduce((n, i) => n + i.balance, 0),
    owedByInsurers: 2536000,
    openStays: patients.filter((p) => !p.discharged).length,
    openStaysAmount: 3850000,
    depositsHeld: 1200000,
    openShifts: [{ id: 1, username: 'billing', openedAt: isoNow(-320), expectedIqd: 2850000, expectedUsdCents: 25000 }],
  });
});
app.get('/api/billing/invoices', (_req, res) => {
  res.setHeader('x-total-count', String(invoices.length));
  res.setHeader('x-has-more', '0');
  res.json(invoices);
});
app.get('/api/billing/invoices/:id', (req, res) => res.json(invoices.find((i) => i.id === Number(req.params.id)) || invoices[0]));
app.get('/api/billing/services', (_req, res) => res.json(billingServices));
app.get('/api/billing/approvals', (_req, res) => res.json([]));
app.get('/api/billing/insurers', (_req, res) => res.json([{ id: 1, name: 'National Health Fund', discountPct: 20 }, { id: 2, name: 'Al-Rafidain Insurance', discountPct: 15 }]));
app.get('/api/changes', (_req, res) => res.json([{ id: 1, kind: 'discount', status: 'pending', requestedBy: 'billing', details: { number: 'INV-2026-0812' } }]));
app.get('/api/charges', (_req, res) => res.json([{ id: 1, pid: 'PF-2601', patientName: 'Mustafa Ali Al-Saadi', department: 'Lab', status: 'open', amount: 45000, createdBy: 'lab', createdAt: isoNow(-40), items: [{ description: 'CBC + Electrolytes Urgent Panel', amount: 45000 }] }]));

// Blood Bank
app.get('/api/blood/dashboard', (_req, res) => {
  const stock = {};
  for (const c of ['PRBC', 'FFP', 'PLT']) {
    stock[c] = {};
    for (const g of ['O+', 'O-', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-']) {
      stock[c][g] = bloodUnits.filter((u) => u.status === 'available' && u.component === c && u.group === g).length;
    }
  }
  res.json({
    available: bloodUnits.filter((u) => u.status === 'available').length,
    reserved: bloodUnits.filter((u) => u.status === 'reserved').length,
    soon: 1,
    openRequests: 1,
    todayCheck: { fridge: 4.1, freezer: -24.5, doneAt: isoNow(-120) },
    stock,
    alerts: [],
    waiting: [{ id: 1, unitNo: 'BB-9903', group: 'A+', component: 'PRBC', pid: 'PF-2606', patientName: 'Noor Al-Huda Majid' }],
    useFirst: bloodUnits.filter((u) => u.status === 'available').slice(0, 3),
  });
});
app.get('/api/blood/units', (_req, res) => res.json(bloodUnits));
app.get('/api/blood/requests', (_req, res) => res.json([{ id: 1, pid: 'PF-2606', patientName: 'Noor Al-Huda Majid', group: 'A-', component: 'PRBC', bags: 2, urgency: 'urgent', status: 'open', createdAt: isoNow(-40) }]));
app.get('/api/blood/crossmatches', (_req, res) => res.json([{ id: 1, unitNo: 'BB-9903', group: 'A+', component: 'PRBC', pid: 'PF-2606', patientName: 'Noor Al-Huda Majid', status: 'reserved' }]));
app.get('/api/blood/checks', (_req, res) => res.json([{ id: 1, day: dayStr(0), fridge: 4.1, freezer: -24.5, result: 'ok', checkedBy: 'lab' }]));

// Radiology, Letters, Insurance, Accounts, Display, Users
app.get('/api/radiology/orders', (req, res) => {
  const st = req.query.status;
  const list = st === 'open'
    ? radOrders.filter((o) => o.status !== 'reported' && o.status !== 'cancelled')
    : st ? radOrders.filter((o) => o.status === st) : radOrders;
  res.setHeader('x-total-count', String(list.length));
  res.setHeader('x-has-more', '0');
  res.json(list);
});
app.get('/api/radiology/exams', (_req, res) => res.json([{ id: 1, name: 'Chest X-Ray PA', modality: 'X-Ray' }, { id: 2, name: 'Abdominal Ultrasound', modality: 'US' }, { id: 3, name: 'Chest CT High-Res', modality: 'CT' }]));

app.get('/api/letters', (req, res) => {
  const { direction, status, letterType, q = '', page, pageSize } = req.query;
  const needle = String(q).trim().toLowerCase();
  const filtered = letters.filter((l) => {
    if (direction && l.direction !== direction) return false;
    if (status && l.status !== status) return false;
    if (letterType && (l.letterType || l.kind) !== letterType) return false;
    if (needle && ![l.number, l.patientName, l.subject, l.correspondent, l.recipient].some((v) => String(v || '').toLowerCase().includes(needle))) return false;
    return true;
  });
  res.setHeader('x-total-count', String(filtered.length));
  res.setHeader('x-has-more', '0');
  if (page != null || pageSize != null) {
    const p = Math.max(1, parseInt(page, 10) || 1);
    const sz = Math.max(1, parseInt(pageSize, 10) || 50);
    return res.json({ items: filtered.slice((p - 1) * sz, p * sz), total: filtered.length });
  }
  res.json(filtered);
});
app.get('/api/letters/stats', (_req, res) => {
  const byType = { medical_report: 184, confirmation: 96, sick_leave: 72, free: 44, birth: 16 };
  res.json({
    today: letters.filter((l) => l.date === dayStr(0)).length,
    month: 28,
    thisMonth: 28,
    lastMonth: 24,
    all: 412,
    total: 412,
    byType,
    unanswered: 1,
    drafts: letters.filter((l) => l.status === 'draft').length,
  });
});
app.get('/api/letters/next-number', (_req, res) => {
  const next = `LTR-2026-0${196 + letters.length}`;
  res.json({ next, number: next });
});
app.get('/api/letters/templates', (_req, res) => res.json([{ id: 1, name: 'Medical Leave Certificate', kind: 'medical_report', body: 'This certifies that {{Patient Name}} requires {{Days}} days of medical rest.' }]));
app.get('/api/settings/letters', (_req, res) => res.json({ hospitalEn: branding.nameEn, hospitalAr: branding.nameAr, nextNumber: 196 }));
app.get('/api/licenses', (_req, res) => res.json([]));

app.get('/api/insurance/home', (_req, res) => {
  const todayList = insuranceCases.filter((c) => c.day === dayStr(0));
  const sum = (arr, key) => arr.reduce((n, x) => n + (Number(x[key]) || 0), 0);
  res.json({
    today: {
      count: todayList.length,
      total: sum(todayList, 'total'),
      dirShare: sum(todayList, 'dirShare'),
      patientShare: sum(todayList, 'patientShare'),
    },
    month: {
      count: 34,
      total: 46850000,
      labFee: 3420000,
      cancelled: 2,
    },
    days: [4, 6, 5, 7, 5, 4, todayList.length].map((count, i) => ({ date: dayStr(i - 6), count })),
    topDoctors: [
      { name: 'Dr. Hassan Al-Khatib', count: 14 },
      { name: 'Dr. Layla Kareem', count: 11 },
      { name: 'Dr. Nadia Mansour', count: 9 },
    ],
    topOperations: [
      { name: 'Laparoscopic Cholecystectomy', count: 12 },
      { name: 'C-Section Delivery', count: 10 },
      { name: 'Coronary Angiography', count: 7 },
    ],
    alerts: { noWhatsapp: 1, needsReview: 1 },
    recent: insuranceCases,
  });
});
app.get('/api/insurance/cases', (_req, res) => res.json(insuranceCases));
app.get('/api/accounts/home', (_req, res) => res.json({ sheetsToday: 2, totalIqd: 4450000, recent: [] }));
app.get('/api/accounts/invoices', (_req, res) => res.json(invoices));
app.get('/api/documents', (_req, res) => res.json([]));
app.get('/api/users', (_req, res) => res.json(users));
app.get('/api/doctors', (_req, res) => res.json(doctors));
app.get('/api/display/board', (_req, res) => res.json({ patients: patients.filter((p) => !p.discharged), updatedAt: isoNow(0) }));
app.get('/api/display/settings', (_req, res) => res.json({ refreshSeconds: 15, showDoctor: true, showRoom: true }));

// Safe fallback for any secondary API routes so no screen breaks
app.use('/api', (req, res) => {
  if (req.method === 'GET') {
    const plural = /(s|list|log|items|orders|cases|jobs|edits|audit|errors|shifts|reports|templates|drugs|units|exams|checks|bookings|records|supplies)$/.test(req.path);
    return res.json(plural ? [] : { ok: true });
  }
  res.json({ ok: true, id: uid() });
});

// ------------------------------------------------------------------ Static Web App
const webDir = path.join(__dirname, 'web');
app.use(express.static(webDir, {
  etag: true,
  setHeaders: (res, filePath) => {
    if (filePath.endsWith('.html')) res.setHeader('Cache-Control', 'no-cache');
  },
}));

app.use((_req, res) => {
  res.sendFile(path.join(webDir, 'index.html'));
});

app.listen(PORT, HOST, () => {
  console.log(`Patient Flow Clinical Suite running on http://${HOST}:${PORT}`);
});
