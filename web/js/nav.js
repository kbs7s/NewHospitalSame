// Each role's departments and their pages — the app's _groupsFor()
// (app/lib/screens/dashboard_screen.dart), page for page.
import { s, isArabic } from './i18n.js';

const tab = (title, label, ic, selectedIcon, screen, opts = {}) => ({ title, label, icon: ic, selectedIcon, screen, ...opts });

export function groupsFor(user, urgentTasks = 0) {
  if (!user) return [];
  const on = (t, feature) => ({ ...t, feature });
  const tasks = tab(s.tabTasksTitle, s.tabTasks, 'checklist_rounded', 'checklist_rounded', 'tasks', { badge: urgentTasks });
  const overview = tab(s.tabOverview, s.tabOverview, 'space_dashboard_outlined', 'space_dashboard_rounded', 'overview');
  const surgery = tab(s.tabSurgeryTitle, s.tabSurgery, 'medical_services_outlined', 'medical_services_rounded', 'surgery');
  const floor = tab(s.tabFloorTitle, s.tabFloor, 'bed_outlined', 'bed_rounded', 'floor');
  const station = tab(isArabic() ? 'محطة التمريض' : 'Nursing station', isArabic() ? 'محطة التمريض' : 'Nursing station', 'local_hospital_outlined', 'local_hospital_rounded', 'nursing', { badge: urgentTasks });
  const patients = tab(s.tabPatientsTitle, s.tabPatients, 'people_outline', 'people_rounded', 'patients');
  const residentPatients = tab(s.inpatients, s.inpatients, 'people_outline', 'people_rounded', 'patients', { params: { inpatientsOnly: true, mode: 'round' } });
  const nursePatients = tab(s.inpatients, s.inpatients, 'people_outline', 'people_rounded', 'patients', { params: { inpatientsOnly: true, mode: 'nurse' } });
  const documents = tab(s.patientDocuments, s.tabDocuments, 'description_outlined', 'description_rounded', 'documents', { ownFab: true });
  const blood = tab(s.bloodBank, s.tabBlood, 'bloodtype_outlined', 'bloodtype_rounded', 'blood', { ownFab: true });
  const roles = tab(s.rolesHome, s.rolesHome, 'admin_panel_settings_outlined', 'admin_panel_settings_rounded', 'roles', { ownFab: true });

  const withHome = new Set(['floor', 'lab', 'imaging']);
  const g = (id, title, ic, tabs) => ({
    id, title, icon: ic,
    tabs: [
      ...(withHome.has(id) && tabs.length > 1
        ? [tab(title, s.tabOverview, 'dashboard_outlined', 'dashboard_rounded', 'dept-home', { homeOf: id })]
        : []),
      ...tabs,
    ],
  });
  const patientsG = g('patients', s.deptPatients, 'people_outline', [patients]);
  const bloodG = g('blood', s.bloodBank, 'bloodtype_outlined', [on(blood, 'blood_bank')]);
  const rooms = tab(s.manageRooms, s.tabRooms, 'meeting_room_outlined', 'meeting_room_rounded', 'rooms', { ownFab: true, feature: 'manage_rooms' });
  const labTabs = [tab(s.deptLab, s.labWorkstation, 'biotech_outlined', 'biotech_rounded', 'lab', { feature: 'lab' })];
  const imagingTabs = [
    tab(s.radiologyWorklist, s.tabWorklistShort, 'medical_information_outlined', 'medical_information_rounded', 'rad-orders', { feature: 'imaging' }),
    tab(s.imagingReport, s.tabReports, 'fact_check_outlined', 'fact_check_rounded', 'rad-orders', { feature: 'imaging', params: { status: 'reported' } }),
  ];
  const billingTabs = [
    tab(s.billingDashboard, s.tabOverview, 'space_dashboard_outlined', 'space_dashboard_rounded', 'billing-home', { feature: 'invoices' }),
    tab(s.tabInvoices, s.tabInvoices, 'receipt_long_outlined', 'receipt_long_rounded', 'invoices', { feature: 'invoices' }),
    tab(s.priceList, s.tabPrices, 'sell_outlined', 'sell_rounded', 'prices', { feature: 'invoices' }),
    tab(s.billingReport, s.reports, 'insights_outlined', 'insights_rounded', 'billing-report', { feature: 'invoices' }),
  ];
  const accounts = tab(s.accounts, s.accounts, 'calculate_outlined', 'calculate_rounded', 'accounts', { ownFab: true, feature: 'accounts' });
  const accInvoices = tab(s.accInvoicesTitle, s.tabInvoices, 'receipt_long_outlined', 'receipt_long_rounded', 'acc-invoices', { ownFab: true, feature: 'accounts' });
  const licenses = tab(s.licRegister, s.licTab, 'event_repeat_outlined', 'event_repeat_rounded', 'licenses', { ownFab: true, feature: 'letters' });
  const lettersHome = tab(s.lettersHomeTitle, s.dashHome, 'space_dashboard_outlined', 'space_dashboard_rounded', 'letters-home', { ownFab: true, feature: 'letters', lettersHome: true });
  const insHome = tab(s.healthInsurance, s.tabOverview, 'health_and_safety_outlined', 'health_and_safety_rounded', 'ins-home', { ownFab: true, feature: 'insurance' });
  const insTabs = [
    tab(s.insNewCase, s.insNewCase, 'add_circle_outline_rounded', 'add_circle_rounded', 'ins-case-form', { ownFab: true, feature: 'insurance' }),
    tab(s.insTodayList, s.insTodayList, 'today_outlined', 'today_rounded', 'ins-today', { ownFab: true, feature: 'insurance' }),
    tab(s.insSearch, s.insSearch, 'manage_search_outlined', 'manage_search_rounded', 'ins-search', { ownFab: true, feature: 'insurance' }),
    tab(s.insReports, s.insReports, 'insights_outlined', 'insights_rounded', 'ins-reports', { ownFab: true, feature: 'insurance' }),
  ];
  const theatreTabs = [
    tab(s.theatreInRoom, s.theatreInRoom, 'masks_outlined', 'masks_rounded', 'theatre-room', { feature: 'theatre' }),
    tab(s.theatrePatients, s.theatrePatients, 'people_outline', 'people_rounded', 'theatre-patients', { feature: 'theatre' }),
    tab(s.theatreRecords, s.theatreRecords, 'folder_open_outlined', 'folder_rounded', 'theatre-records', { feature: 'theatre' }),
    tab(s.theatreSupplies, s.theatreSupplies, 'vaccines_outlined', 'vaccines_rounded', 'theatre-supplies', { ownFab: true, feature: 'theatre' }),
  ];
  const theatreG = g('theatre', s.deptTheatre, 'masks_outlined', theatreTabs);
  const pharmacyG = g('pharmacy', s.deptPharmacy, 'local_pharmacy_outlined', [
    tab(s.pharmacyNewRx, s.pharmacyNewRx, 'note_add_outlined', 'note_add_rounded', 'rx-form', { feature: 'pharmacy' }),
    tab(s.pharmacyLog, s.pharmacyLog, 'inventory_2_outlined', 'inventory_2_rounded', 'rx-log', { feature: 'pharmacy' }),
    tab(s.pharmacyDrugs, s.pharmacyDrugs, 'medication_outlined', 'medication_rounded', 'rx-drugs', { ownFab: true, feature: 'pharmacy' }),
    tab(s.pharmacyPatients, s.pharmacyPatients, 'people_outline', 'people_rounded', 'rx-patients', { feature: 'pharmacy' }),
    tab(s.pharmacySettings, s.pharmacySettings, 'settings_outlined', 'settings_rounded', 'rx-settings', { feature: 'pharmacy' }),
  ]);

  switch (user.role) {
    case 'Theatre': return [theatreG];
    case 'Pharmacist': return [pharmacyG];
    case 'Doctor':
      return [
        g('clinic', s.deptOperations, 'medical_services_outlined', [surgery, on(documents, 'documents')]),
        g('patients', s.deptPatients, 'people_outline', [on(residentPatients, 'patient_list')]),
      ];
    case 'ResidentDoctor':
      return [
        g('patients', s.deptPatients, 'people_outline', [on(residentPatients, 'patient_list')]),
        g('floor', s.deptFloor, 'bed_outlined', [floor, on(tasks, 'tasks')]),
      ];
    case 'Nurse':
      return [
        g('floor', s.deptFloor, 'bed_outlined', [on(station, 'tasks'), floor, on(tasks, 'tasks')]),
        g('patients', s.deptPatients, 'people_outline', [on(nursePatients, 'patient_list')]),
      ];
    case 'RoomManager':
      return [
        g('floor', s.deptFloor, 'bed_outlined', [floor, rooms]),
        g('patients', s.deptPatients, 'people_outline', [on(patients, 'patient_list')]),
      ];
    case 'Reception':
      return [g('patients', s.deptPatients, 'people_outline', [on(patients, 'patient_list')])];
    case 'Billing':
      return [g('billing', s.deptBilling, 'point_of_sale_outlined', billingTabs)];
    case 'Lab':
      return [g('lab', s.deptLab, 'biotech_outlined', labTabs), bloodG];
    case 'Radiology':
      return [
        g('imaging', s.deptImaging, 'medical_information_outlined', imagingTabs),
        g('patients', s.deptPatients, 'people_outline', [on(patients, 'patient_list')]),
      ];
    case 'Accountant':
      return [g('accounts', s.accounts, 'calculate_outlined', [accounts, accInvoices])];
    case 'Insurance':
      return [g('insurance', s.healthInsurance, 'health_and_safety_outlined', [insHome, ...insTabs]), patientsG];
    case 'Writer':
      return [g('letters', s.letters, 'mail_outline_rounded', [lettersHome, licenses])];
    case 'Admin':
      return [
        g('admin', s.deptAdmin, 'admin_panel_settings_outlined', [
          tab(s.dashHomeTitle, s.dashHome, 'space_dashboard_outlined', 'space_dashboard_rounded', 'admin-home', { adminHome: true }),
          roles,
          tab(s.adminTools, s.adminTools, 'handyman_outlined', 'handyman_rounded', 'admin-tools', { push: true }),
        ]),
        patientsG,
        g('floor', s.deptFloor, 'bed_outlined', [floor, station, tasks, rooms]),
        g('clinic', s.deptOperations, 'medical_services_outlined', [surgery, documents]),
        theatreG,
        pharmacyG,
        g('lab', s.deptLab, 'biotech_outlined', labTabs),
        g('imaging', s.deptImaging, 'medical_information_outlined', imagingTabs),
        bloodG,
        g('billing', s.deptBilling, 'point_of_sale_outlined', billingTabs),
        g('accounts', s.accounts, 'calculate_outlined', [accounts, accInvoices]),
        g('letters', s.letters, 'mail_outline_rounded', [lettersHome, licenses]),
        g('insurance', s.healthInsurance, 'health_and_safety_outlined', [insHome, ...insTabs.slice(1)]),
      ];
    default:
      return [g('clinic', s.deptClinic, 'medical_services_outlined', [overview, surgery, floor, patients])];
  }
}
