/// The hospital's lab program's test catalog (1.18.0, BioMed LIS): its
/// panels and tests with units and the normal ranges for men (or anyone),
/// women and children. Not put in by itself: Admin or the lab adds it
/// from the tests manager ("Add the program's catalog"), and only the
/// tests not already there (by code or name) go in.
///
/// Each test: code, name, unit, [low, high] (men / anyone), female and
/// child ranges when they differ, the choices of a pick-one result, and
/// whether it is worked out from others (MCV, MCH, MCHC, globulin, LDL).
class LabCatalogTest {
  final String code;
  final String name;
  final String unit;
  final List<double>? range;
  final List<double>? female;
  final List<double>? child;
  final List<String> options;
  final String? refText;
  final bool calculated;
  const LabCatalogTest(this.code, this.name, this.unit,
      {this.range, this.female, this.child, this.options = const [], this.refText, this.calculated = false});
}

class LabCatalogPanel {
  final String group;
  final String category;
  final List<LabCatalogTest> tests;
  const LabCatalogPanel(this.group, this.category, this.tests);
}

/// 1.22: the lab's three departments; every test is in one of them.
const labDepartments = ['Hematology', 'Hormones', 'Chemistry'];

/// 1.22: the serology tests of the 1.18 catalog, put away (not deleted)
/// when a 1.21 database is upgraded.
const labRetiredCodes = ['crp', 'aso', 'rf', 'widal_o', 'widal_h', 'hpylori_ab', 'hpylori_ag', 'brucella'];

/// The department of a catalog test [code], or null.
String? labCatalogDept(String? code) {
  for (final p in labProgramCatalog) {
    for (final t in p.tests) {
      if (t.code == code) return p.category;
    }
  }
  return null;
}

/// The catalog panel of [code], or null.
String? labCatalogGroup(String? code) {
  for (final p in labProgramCatalog) {
    for (final t in p.tests) {
      if (t.code == code) return p.group;
    }
  }
  return null;
}

const labProgramCatalog = [
  LabCatalogPanel('Complete Blood Count (CBC)', 'Hematology', [
    LabCatalogTest('wbc', 'Total White Blood Cells (WBC)', 'x10³/µL', range: [4.0, 11.0], child: [5.0, 14.5]),
    LabCatalogTest('rbc', 'Red Blood Cells (RBC)', 'x10⁶/µL', range: [4.5, 5.9], female: [4.0, 5.2], child: [3.8, 5.2]),
    LabCatalogTest('hgb', 'Hemoglobin (HGB)', 'g/dL', range: [13.5, 17.5], female: [12.0, 16.0], child: [11.5, 15.5]),
    LabCatalogTest('hct', 'Hematocrit (HCT / PCV)', '%', range: [41.0, 53.0], female: [36.0, 46.0], child: [34.0, 44.0]),
    LabCatalogTest('mcv', 'Mean Corpuscular Volume (MCV)', 'fL', range: [80.0, 100.0], child: [75.0, 95.0], calculated: true),
    LabCatalogTest('mch', 'Mean Corpuscular Hemoglobin (MCH)', 'pg', range: [27.0, 33.0], calculated: true),
    LabCatalogTest('mchc', 'Mean Corpuscular HGB Conc. (MCHC)', 'g/dL', range: [32.0, 36.0], calculated: true),
    LabCatalogTest('rdw', 'RBC Distribution Width (RDW-CV)', '%', range: [11.5, 14.5]),
    LabCatalogTest('plt', 'Platelet Count (PLT)', 'x10³/µL', range: [150, 450]),
    LabCatalogTest('neut', 'Neutrophils (Relative %)', '%', range: [40.0, 75.0], child: [30.0, 60.0]),
    LabCatalogTest('lymph', 'Lymphocytes (Relative %)', '%', range: [20.0, 45.0], child: [30.0, 60.0]),
    LabCatalogTest('mono', 'Monocytes (Relative %)', '%', range: [2.0, 10.0]),
    LabCatalogTest('eos', 'Eosinophils (Relative %)', '%', range: [1.0, 6.0]),
    LabCatalogTest('baso', 'Basophils (Relative %)', '%', range: [0.0, 1.0]),
  ]),
  LabCatalogPanel('ESR, Blood Grouping & Reticulocytes', 'Hematology', [
    LabCatalogTest('esr', 'Erythrocyte Sedimentation Rate (ESR)', 'mm/1st hr', range: [0, 15], female: [0, 20], child: [0, 10]),
    LabCatalogTest('retic', 'Reticulocyte Count', '%', range: [0.5, 2.5]),
    LabCatalogTest('abo', 'ABO Blood Group & Rh Factor', '',
        options: ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'], refText: 'Blood Type'),
  ]),
  LabCatalogPanel('Coagulation Profile (PT / INR / aPTT)', 'Hematology', [
    LabCatalogTest('pt', 'Prothrombin Time (PT)', 'sec', range: [11.0, 13.5]),
    LabCatalogTest('inr', 'International Normalized Ratio (INR)', 'Ratio', range: [0.8, 1.2]),
    LabCatalogTest('aptt', 'Activated Partial Thromboplastin Time (aPTT)', 'sec', range: [25.0, 35.0]),
    LabCatalogTest('ddimer', 'D-Dimer Quantitative', 'ng/mL', range: [0, 500]),
  ]),
  LabCatalogPanel('Glucose & Diabetes Monitoring', 'Chemistry', [
    LabCatalogTest('fbs', 'Fasting Blood Glucose (FBS)', 'mg/dL', range: [70, 99]),
    LabCatalogTest('rbs', 'Random Blood Glucose (RBS)', 'mg/dL', range: [70, 140]),
    LabCatalogTest('hba1c', 'Glycated Hemoglobin (HbA1c)', '%', range: [4.0, 5.6]),
  ]),
  LabCatalogPanel('Renal Function Profile (RFT & Electrolytes)', 'Chemistry', [
    LabCatalogTest('urea', 'Blood Urea', 'mg/dL', range: [15, 45], child: [10, 38]),
    LabCatalogTest('creat', 'Serum Creatinine', 'mg/dL', range: [0.70, 1.30], female: [0.50, 1.10], child: [0.30, 0.70]),
    LabCatalogTest('uric', 'Serum Uric Acid', 'mg/dL', range: [3.5, 7.2], female: [2.6, 6.0], child: [2.0, 5.5]),
    LabCatalogTest('na', 'Serum Sodium (Na⁺)', 'mmol/L', range: [135, 145]),
    LabCatalogTest('k', 'Serum Potassium (K⁺)', 'mmol/L', range: [3.5, 5.1]),
    LabCatalogTest('calc', 'Total Serum Calcium (Ca²⁺)', 'mg/dL', range: [8.5, 10.5]),
    LabCatalogTest('cl', 'Serum Chloride (Cl⁻)', 'mmol/L', range: [98, 107]),
    LabCatalogTest('mg', 'Serum Magnesium (Mg²⁺)', 'mg/dL', range: [1.6, 2.6]),
    LabCatalogTest('phos', 'Serum Phosphorus', 'mg/dL', range: [2.5, 4.5], child: [4.0, 7.0]),
  ]),
  LabCatalogPanel('Liver Function Profile (LFT)', 'Chemistry', [
    LabCatalogTest('alt', 'ALT (SGPT)', 'U/L', range: [7, 45], female: [7, 35], child: [5, 35]),
    LabCatalogTest('ast', 'AST (SGOT)', 'U/L', range: [8, 40], female: [8, 32], child: [10, 40]),
    LabCatalogTest('alp', 'Alkaline Phosphatase (ALP)', 'U/L', range: [44, 147], child: [100, 350]),
    LabCatalogTest('tbili', 'Total Bilirubin (T.Bili)', 'mg/dL', range: [0.2, 1.2]),
    LabCatalogTest('dbili', 'Direct Bilirubin (D.Bili)', 'mg/dL', range: [0.0, 0.3]),
    LabCatalogTest('alb', 'Serum Albumin', 'g/dL', range: [3.5, 5.2]),
    LabCatalogTest('tprot', 'Total Serum Protein', 'g/dL', range: [6.0, 8.3]),
    LabCatalogTest('glob', 'Serum Globulin', 'g/dL', range: [2.0, 3.5], calculated: true),
  ]),
  LabCatalogPanel('Lipid Profile (Cardiovascular Risk)', 'Chemistry', [
    LabCatalogTest('chol', 'Total Cholesterol', 'mg/dL', range: [120, 200]),
    LabCatalogTest('trig', 'Serum Triglycerides (TG)', 'mg/dL', range: [40, 150]),
    LabCatalogTest('hdl', 'HDL Cholesterol (Good)', 'mg/dL', range: [40, 80], female: [50, 90]),
    LabCatalogTest('ldl', 'LDL Cholesterol (Friedewald)', 'mg/dL', range: [0, 130], calculated: true),
  ]),
  LabCatalogPanel('Iron Studies & Vitamins', 'Chemistry', [
    LabCatalogTest('iron', 'Serum Iron', 'µg/dL', range: [65, 175], female: [50, 170]),
    LabCatalogTest('tibc', 'Total Iron Binding Capacity (TIBC)', 'µg/dL', range: [250, 450]),
    LabCatalogTest('ferritin', 'Serum Ferritin', 'ng/mL', range: [30, 400], female: [15, 150], child: [7, 140]),
    LabCatalogTest('b12', 'Vitamin B12', 'pg/mL', range: [197, 771]),
    LabCatalogTest('vitd', '25-OH Vitamin D (Total)', 'ng/mL', range: [30.0, 100.0]),
  ]),
  LabCatalogPanel('Pancreas & Cardiac Enzymes', 'Chemistry', [
    LabCatalogTest('amylase', 'Serum Amylase', 'U/L', range: [28, 100]),
    LabCatalogTest('lipase', 'Serum Lipase', 'U/L', range: [13, 60]),
    LabCatalogTest('ck', 'Creatine Kinase (CK)', 'U/L', range: [39, 308], female: [26, 192]),
    LabCatalogTest('ckmb', 'CK-MB', 'U/L', range: [0, 25]),
    LabCatalogTest('ldh', 'Lactate Dehydrogenase (LDH)', 'U/L', range: [135, 225]),
  ]),
  LabCatalogPanel('Thyroid Function (TFT)', 'Hormones', [
    LabCatalogTest('tsh', 'Thyroid Stimulating Hormone (TSH)', 'µIU/mL', range: [0.27, 4.2]),
    LabCatalogTest('ft4', 'Free Thyroxine (FT4)', 'ng/dL', range: [0.93, 1.7]),
    LabCatalogTest('ft3', 'Free Triiodothyronine (FT3)', 'pg/mL', range: [2.0, 4.4]),
    LabCatalogTest('t4', 'Total Thyroxine (T4)', 'µg/dL', range: [5.1, 14.1]),
    LabCatalogTest('t3', 'Total Triiodothyronine (T3)', 'ng/mL', range: [0.8, 2.0]),
  ]),
  // The women's ranges of FSH, LH, estradiol and progesterone follow the
  // cycle, so they print as text and are not flagged by themselves.
  LabCatalogPanel('Fertility Hormones', 'Hormones', [
    LabCatalogTest('fsh', 'Follicle Stimulating Hormone (FSH)', 'mIU/mL',
        refText: 'M 1.5–12.4 · F: Fol 3.5–12.5, Ovu 4.7–21.5, Lut 1.7–7.7, PM 25.8–134.8'),
    LabCatalogTest('lh', 'Luteinizing Hormone (LH)', 'mIU/mL',
        refText: 'M 1.7–8.6 · F: Fol 2.4–12.6, Ovu 14.0–95.6, Lut 1.0–11.4, PM 7.7–58.5'),
    LabCatalogTest('prl', 'Prolactin (PRL)', 'ng/mL', range: [4.0, 15.2], female: [4.8, 23.3]),
    LabCatalogTest('testo', 'Total Testosterone', 'ng/dL', range: [249, 836], female: [8.4, 48.1]),
    LabCatalogTest('e2', 'Estradiol (E2)', 'pg/mL',
        refText: 'M 25.8–60.7 · F: Fol 30.9–90.4, Ovu 60.4–533, Lut 60.4–232, PM < 138'),
    LabCatalogTest('prog', 'Progesterone', 'ng/mL',
        refText: 'M 0.2–1.4 · F: Fol 0.2–1.5, Ovu 0.8–3.0, Lut 1.7–27.0, PM 0.1–0.8'),
    LabCatalogTest('bhcg', 'Beta-hCG (Quantitative)', 'mIU/mL', refText: 'Non-pregnant < 5'),
  ]),
  LabCatalogPanel('Other Hormones', 'Hormones', [
    LabCatalogTest('cortisol', 'Cortisol (Morning)', 'µg/dL', range: [6.2, 19.4]),
    LabCatalogTest('pth', 'Parathyroid Hormone (PTH)', 'pg/mL', range: [15, 65]),
    LabCatalogTest('insulin', 'Fasting Insulin', 'µIU/mL', range: [2.6, 24.9]),
    LabCatalogTest('cpep', 'C-Peptide', 'ng/mL', range: [1.1, 4.4]),
  ]),
];

/// Which range a result is read against: 'Male', 'Female' or 'Child'
/// from the patient's sex and age (under 12 years, or an age in months or
/// days, is a child), as the lab program picks it.
String labProfileOf(String? sex, String? age) {
  final a = _westernDigits((age ?? '').trim().toLowerCase());
  final n = double.tryParse(RegExp(r'\d+(\.\d+)?').firstMatch(a)?.group(0) ?? '');
  final notYears = RegExp(r'month|day|week|شهر|اشهر|أشهر|يوم|ايام|أيام|اسبوع|أسبوع').hasMatch(a);
  if (n != null && n > 0 && (notYears || n < 12)) return 'Child';
  return (sex ?? '').toUpperCase().startsWith('F') ? 'Female' : 'Male';
}

String _westernDigits(String s) {
  const ar = '٠١٢٣٤٥٦٧٨٩';
  return s.split('').map((c) => ar.contains(c) ? '${ar.indexOf(c)}' : c).join();
}
