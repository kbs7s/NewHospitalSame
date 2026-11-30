// The app's texts that tools/gen_strings.py can't convert (bodies with
// more than one statement), written by hand from app/lib/l10n/strings.dart.
// `base` is the generated set, for texts built from other texts.
export function extraStrings(t, isArabic, base) {
  const pad = (n) => String(n).padStart(2, '0');
  return {
    greeting(hour, name) {
      const who = !name ? '' : (isArabic ? `، ${name}` : `, ${name}`);
      if (hour < 12) return t(`Good morning${who}`, `صباح الخير${who}`);
      if (hour < 17) return t(`Good afternoon${who}`, `مساء الخير${who}`);
      return t(`Good evening${who}`, `مساء الخير${who}`);
    },
    /** d in milliseconds */
    elapsed(ms) {
      const mins = Math.max(0, Math.floor(ms / 60000));
      const h = Math.floor(mins / 60);
      const m = mins % 60;
      if (h <= 0) return t(`${m}m`, `${m} د`);
      return t(`${h}h ${m}m`, `${h} س ${m} د`);
    },
    longDate(d) {
      const wd = (d.getDay() + 6) % 7; // Monday = 0, as Dart's weekday - 1
      const day = isArabic
        ? ['الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد'][wd]
        : ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][wd];
      return `${day} ${pad(d.getDate())}/${pad(d.getMonth() + 1)}/${d.getFullYear()}`;
    },
    /** weekday as Dart's: 1 = Monday … 7 = Sunday */
    weekdayShort(weekday) {
      return isArabic ? ['ن', 'ث', 'ر', 'خ', 'ج', 'س', 'ح'][weekday - 1] : ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][weekday - 1];
    },
    monthShort(m) {
      return isArabic
        ? ['كانون الثاني', 'شباط', 'آذار', 'نيسان', 'أيار', 'حزيران', 'تموز', 'آب', 'أيلول', 'تشرين الأول', 'تشرين الثاني', 'كانون الأول'][(m - 1) % 12]
        : ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][(m - 1) % 12];
    },
    minutes(m) {
      const h = Math.trunc(m / 60);
      if (m % 60 === 0) return t(`${h} h`, `${h} س`);
      return m > 60 ? t(`${h} h ${m % 60} min`, `${h} س ${m % 60} د`) : t(`${m} min`, `${m} د`);
    },
    notificationTitle(type, { approved = false, abnormal = false } = {}) {
      switch (type) {
        case 'lab_result': return abnormal ? t('Abnormal lab result', 'نتيجة تحليل غير طبيعية') : t('Lab result', 'نتيجة تحليل');
        case 'discount_decided': return approved ? t('Discount approved', 'تمت الموافقة على الخصم') : t('Discount refused', 'رُفض الخصم');
        case 'rad_result': return abnormal ? t('Abnormal imaging report', 'تقرير أشعة غير طبيعي') : t('Imaging report ready', 'تقرير الأشعة جاهز');
        default: return ({
          discharge_approved: t('Discharge allowed', 'تم السماح بالخروج'),
          patient_cleared: t('Nothing owed', 'لا يوجد مبلغ متبقٍ'),
          paper_ready: t('Ready to print', 'جاهز للطباعة'),
          appointments_today: t("Today's appointments", 'مواعيد اليوم'),
          patient_admitted: t('New patient', 'مريض جديد'),
          room_assigned: t('Room assigned', 'تم تخصيص غرفة'),
          transfer: t('Patient moved', 'نقل مريض'),
          bed_to_clean: t('Bed to clean', 'سرير يحتاج تنظيفاً'),
          doctor_order: t("Doctor's order", 'أمر الطبيب'),
          medication_due: t('Medication due', 'موعد دواء'),
          patient_assigned: t('New patient for you', 'مريض جديد لك'),
          or_booking_changed: t('Operating-room booking', 'حجز صالة العمليات'),
          lab_order: t('New lab order', 'طلب تحليل جديد'),
          discharge_blocked: t('Discharge waiting for payment', 'خروج بانتظار الدفع'),
          stay_invoice_final: t('Stay invoice ready', 'فاتورة الإقامة جاهزة'),
          shift_left_open: t('Cash shift still open', 'الصندوق ما زال مفتوحاً'),
          letter_unanswered: t('Letter not answered', 'كتاب بلا رد'),
          document_issued: t('Document issued', 'صدر مستند'),
          discount_pending: t('Discount waiting for you', 'خصم بانتظار موافقتك'),
          change_pending: t('A money change waits for you', 'تعديل مالي بانتظار موافقتك'),
          change_decided: t('Your change was answered', 'صدر قرار بشأن تعديلك'),
          discharge_override: t('Discharge needs approval', 'خروج يحتاج موافقة'),
          account_locked: t('Account locked', 'حساب مقفل'),
          backup_failed: t('Backup failed', 'فشل النسخ الاحتياطي'),
          print_failed: t('Print job failed', 'فشلت مهمة طباعة'),
          rad_order: t('New imaging order', 'طلب أشعة جديد'),
          rad_cancelled: t('Imaging cancelled', 'أُلغي فحص الأشعة'),
          blood_request: t('Blood requested', 'طلب دم'),
          blood_ready: t('Blood ready (crossmatched)', 'الدم جاهز (مُطابَق)'),
          blood_low: t('Low blood stock', 'نقص في مخزون الدم'),
          blood_temp: t('Blood fridge temperature', 'حرارة ثلاجة الدم'),
          blood_check_due: t('Blood bank daily check not done', 'لم يُنجز فحص مصرف الدم اليومي'),
          insurance_approved: t('Insurance case approved', 'تمت الموافقة على قيد الضمان'),
          insurance_cancelled: t('Insurance case cancelled', 'أُلغي قيد الضمان'),
          charge_request: t('Payment request from a department', 'طلب حساب من قسم'),
        })[type] || type;
      }
    },
    get letterPhrases() {
      return [
        [t('+ Greeting', '+ تحية افتتاحية'), 'تهديكم مستشفانا أطيب التحايا...\n'],
        [t('+ Your letter', '+ إشارة لكتاب'), 'إشارة إلى كتابكم ذي العدد (   ) المؤرخ في   /  /      '],
        [t('+ Enclosed', '+ نرفق طياً'), 'نرفق لكم طياً '],
        [t('+ For action', '+ الاطلاع واتخاذ اللازم'), 'يرجى التفضل بالاطلاع واتخاذ ما يلزم.'],
        [t('+ Your opinion', '+ بيان الرأي'), 'راجين بيان الرأي وإعلامنا... مع التقدير.'],
      ];
    },
    lockedRules() {
      return [
        t('Patient information: Reception edits it.', 'معلومات المريض: يعدّلها الاستقبال.'),
        t("The registration's clinical text: Doctor and Reception.", 'النص السريري في التسجيل: الطبيب والاستقبال.'),
        t('Rooms and beds for a patient: Nurse and Room manager.', 'غرفة المريض وسريره: الممرض/ة ومسؤول الغرف.'),
        t('Money (invoices, payments, shifts): Billing.', 'الأموال (الفواتير والدفعات والصناديق): الحسابات.'),
        t('Letters: Writer.', 'الكتب: الكاتب.'),
      ];
    },
    licLeft(days, renewed) {
      if (renewed) return t('Renewed with a new licence', 'تم تجديدها بكتاب جديد');
      if (days < 0) return t(`Ended ${base.licDays(-days)} ago`, `انتهت منذ ${base.licDays(-days)}`);
      if (days === 0) return t('Ends today', 'تنتهي اليوم');
      return t(`${base.licDays(days)} left`, `متبقٍ ${base.licDays(days)}`);
    },
    get licKinds() {
      return isArabic
        ? ['إجازة المستشفى', 'إجازة ممارسة المهنة', 'رخصة عمل', 'إجازة الصيدلية', 'إجازة المختبر', 'إجازة الوقاية من الإشعاع', 'إجازة مصرف الدم', 'إجازة الدفاع المدني', 'الموافقة البيئية', 'هوية نقابة الأطباء']
        : ['Hospital licence', 'Practice licence', 'Work permit', 'Pharmacy licence', 'Laboratory licence', 'Radiation protection licence', 'Blood bank licence', 'Civil defence licence', 'Environmental approval', 'Medical union card'];
    },
    bloodAlert(a) {
      const c = (x) => base.component(String(x));
      const g = base.bg(a.group);
      const bag = `${a.unitNo} (${c(a.component)} ${g})`;
      switch (a.alert) {
        case 'no_check': return t("Today's daily check is not done yet.", 'لم يُنجز الفحص اليومي لهذا اليوم بعد.');
        case 'temp_fridge': return t(`Last check: the fridge was ${a.value} °C (allowed ${a.min} – ${a.max}).`, `آخر فحص: الثلاجة كانت ${a.value} °م (المسموح ${a.min} – ${a.max}).`);
        case 'temp_freezer': return t(`Last check: the freezer was ${a.value} °C (allowed ≤ ${a.max}).`, `آخر فحص: المجمدة كانت ${a.value} °م (المسموح ≤ ${a.max}).`);
        case 'expired': return t(`Bag ${bag} expired on ${a.date}. Discard it.`, `الكيس ${bag} انتهى في ${a.date}. يجب إتلافه.`);
        case 'flagged': return t(`Bag ${bag} failed the daily check: ${base.checkResult(String(a.reason))}. Discard it or re-check it.`, `الكيس ${bag} فشل في الفحص اليومي: ${base.checkResult(String(a.reason))}. أتلفه أو أعد فحصه.`);
        case 'soon': return a.days === 0
          ? t(`Bag ${bag} expires today.`, `الكيس ${bag} ينتهي اليوم.`)
          : t(`Bag ${bag} expires in ${a.days} day(s).`, `الكيس ${bag} ينتهي خلال ${a.days} يوم.`);
        case 'low': return t(`Low stock of ${c(a.component)}: ${(a.groups || []).map((l) => `${l.group} ${l.n}/${l.min}`).join(', ')} (in stock / minimum).`,
          `نقص في مخزون ${c(a.component)}: ${(a.groups || []).map((l) => `${base.bg(l.group)} ${l.n}/${l.min}`).join('، ')} (المتوفر / الحد الأدنى).`);
        case 'xm_old': return t(`Bag ${a.unitNo} was crossmatched for ${a.patient} ${a.hours} hours ago. Issue it or cancel the crossmatch.`, `الكيس ${a.unitNo} مُطابَق للمريض ${a.patient} منذ ${a.hours} ساعة. اصرفه أو ألغِ المطابقة.`);
        default: return String(a.alert);
      }
    },
    licComputed(days, remindFrom) {
      return t(`Valid for ${base.licDays(days)}; the reminder shows from ${remindFrom}`,
        `مدة الصلاحية ${base.licDays(days)} — سيظهر التذكير ابتداءً من ${remindFrom}`);
    },
    changeWaitingBanner(kind, by) {
      return t(`Waiting for Admin's approval: ${base.changeKindLabel(kind).toLowerCase()} asked by ${by}. No payment or other change until then.`,
        `بانتظار موافقة المدير: ${base.changeKindLabel(kind)} طلبه ${by}. لا دفع ولا تعديل آخر حتى يقرر.`);
    },
    insChangeWaitingBanner(kind, by) {
      return t(`Waiting for Admin's approval: ${base.changeKindLabel(kind).toLowerCase()} asked by ${by}. No other change until then.`,
        `بانتظار موافقة المدير: ${base.changeKindLabel(kind)} طلبه ${by}. لا تعديل آخر حتى يقرر.`);
    },
  };
}
