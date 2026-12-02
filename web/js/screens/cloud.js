// 1.31.0: Admin → Firebase. The hospital server stays in the hospital;
// Firebase only keeps encrypted backup copies off-site and sends phone /
// browser alerts (with no patient details). Everything is checked and
// stored on the server; the service-account key is sealed there and is
// never shown again.
import { api } from '../api.js';
import { isArabic, fmtDateTime } from '../i18n.js';
import { h, put, button, field, toast, spinner, badge, confirmDialog } from '../ui.js';
import { adminPage } from './admin.js';

const tr = (en, ar) => (isArabic() ? ar : en);
const when = (v) => (v ? fmtDateTime(v) : '—');

const box = (title, sub, ...children) => h('div.card', { style: { padding: '18px', marginBottom: '14px' } },
  h('b', { style: { fontSize: '16px', display: 'block', marginBottom: sub ? '4px' : '12px' } }, title),
  sub ? h('div.muted', { style: { fontSize: '13px', marginBottom: '12px', lineHeight: 1.6 } }, sub) : null,
  ...children);
const row = (...c) => h('div', { style: { display: 'flex', flexWrap: 'wrap', gap: '8px', alignItems: 'center' } }, ...c);
const toggle = (checked, label) => {
  const c = h('input', { type: 'checkbox' });
  c.checked = !!checked;
  const l = h('label', { style: { display: 'flex', gap: '8px', alignItems: 'center', fontSize: '14px' } }, c, label);
  l.input = c;
  return l;
};

export function render(el, ctx) {
  const body = adminPage(el, ctx, 'Firebase', { maxWidth: 860 });
  body.style.padding = '20px 16px 80px';
  const host = h('div');
  body.append(host);

  async function load() {
    put(host, spinner());
    let st;
    try { st = await api.get('/api/cloud/status'); } catch (e) { put(host, h('div.empty', e.message)); return; }
    put(host, intro(), keyBox(st), offsiteBox(st), pushBox(st), crashBox());
  }

  const intro = () => h('div.card', { style: { padding: '14px 18px', marginBottom: '14px', fontSize: '13.5px', lineHeight: 1.7, background: 'color-mix(in srgb, var(--brand) 6%, transparent)' } },
    tr('The hospital server and all patient data stay here and keep working without internet. Firebase only receives (1) the backups, already encrypted with your key, which Google cannot read, and (2) alerts with a general title such as "New lab result", never a patient\'s name or details. Step-by-step setup: FIREBASE_SETUP.md.',
      'يبقى خادم المستشفى وكل بيانات المرضى هنا ويعمل دون إنترنت. يستلم Firebase فقط: (1) النسخ الاحتياطية مشفرة بمفتاحك ولا يستطيع Google قراءتها، و(2) تنبيهات بعنوان عام مثل «نتيجة مختبر جديدة» دون اسم المريض أو تفاصيله. خطوات الإعداد: FIREBASE_SETUP.md.'));

  function keyBox(st) {
    const fileIn = h('input', { type: 'file', accept: '.json,application/json', hidden: true });
    fileIn.onchange = async () => {
      const f = fileIn.files[0];
      fileIn.value = '';
      if (!f) return;
      try { await api.post('/api/cloud/credentials', { text: await f.text() }); toast(tr('Key saved (sealed on the server)', 'تم حفظ المفتاح (مشفّراً على الخادم)'), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
    };
    const c = st.credentials;
    return box(tr('1. Service-account key', '1. مفتاح حساب الخدمة'),
      tr('The JSON key of a Google service account of your Firebase project. Give it only "Storage Object Creator" on the bucket (it can add copies but not delete them) and "Firebase Cloud Messaging API Admin". Kept sealed on the server PC, never in backups, never shown again.',
        'مفتاح JSON لحساب خدمة في مشروع Firebase. امنحه فقط صلاحية «Storage Object Creator» على الحاوية (يضيف النسخ ولا يحذفها) و«Firebase Cloud Messaging API Admin». يُحفظ مشفراً على حاسوب الخادم ولا يدخل النسخ الاحتياطية ولا يُعرض مجدداً.'),
      c ? h('div', { style: { marginBottom: '10px' } }, badge(tr('Saved', 'محفوظ'), 'success'), ' ', h('span', { dir: 'ltr' }, `${c.clientEmail} · ${c.projectId}`)) : h('div', { style: { marginBottom: '10px' } }, badge(tr('Not set', 'غير مُعد'), 'neutral')),
      row(button(c ? tr('Replace key file', 'استبدال ملف المفتاح') : tr('Choose key file', 'اختيار ملف المفتاح'), { icon: 'upload_file_rounded', onClick: () => fileIn.click() }), fileIn,
        c ? button(tr('Remove', 'إزالة'), { kind: 'text', onClick: async () => {
          if (!await confirmDialog(tr('Remove the key?', 'إزالة المفتاح؟'), tr('Off-site copies and alerts stop until a key is saved again.', 'تتوقف النسخ الخارجية والتنبيهات حتى يُحفظ مفتاح من جديد.'), { danger: true })) return;
          try { await api.del('/api/cloud/credentials'); load(); } catch (e) { toast(e.message, 'error'); }
        } }) : null));
  }

  function offsiteBox(st) {
    const o = st.offsite;
    const bucket = field(tr('Storage bucket (e.g. my-hospital.firebasestorage.app)', 'حاوية التخزين (مثل my-hospital.firebasestorage.app)'), { value: st.bucket, dir: 'ltr' });
    const prefix = field(tr('Folder in the bucket', 'المجلد داخل الحاوية'), { value: st.prefix, dir: 'ltr' });
    const on = toggle(st.offsiteEnabled, tr('Copy every new encrypted backup off-site (checked every hour, and after each backup)', 'نسخ كل نسخة احتياطية مشفرة جديدة خارجياً (يُفحص كل ساعة وبعد كل نسخة)'));
    const last = o.lastUpload;
    const stateLine = o.lastError
      ? h('div', { style: { color: 'var(--surgery)', fontWeight: 600 } }, tr(`Last copy FAILED (${when(o.lastError.at)}): ${o.lastError.error}`, `فشلت آخر نسخة (${when(o.lastError.at)}): ${o.lastError.error}`))
      : last ? h('div', { style: { color: 'var(--floor, #0f766e)' } }, tr(`Last copy: ${last.uploaded} at ${when(last.at)} (${last.ms} ms). Copies sent: ${o.copies}. Waiting: ${o.pending}.`, `آخر نسخة: ${last.uploaded} في ${when(last.at)} (${last.ms} ms). النسخ المرسلة: ${o.copies}. بالانتظار: ${o.pending}.`))
        : h('div.muted', tr('No copy sent yet.', 'لم تُرسل أي نسخة بعد.'));
    return box(tr('2. Off-site backup copies', '2. نسخ احتياطية خارج المستشفى'),
      tr('Only encrypted backups (.db.enc) are sent; plain ones never. Copies are never overwritten. Delete old copies with a lifecycle rule on the bucket (e.g. after 90 days). To restore: download the file from the Firebase console into the backup folder, then Admin → Backups → Restore (the backup key is needed).',
        'تُرسل النسخ المشفرة فقط (.db.enc) ولا تُرسل غير المشفرة أبداً. لا يُكتب فوق أي نسخة. احذف القديمة بقاعدة «دورة الحياة» في الحاوية (مثلاً بعد 90 يوماً). للاسترجاع: نزّل الملف من لوحة Firebase إلى مجلد النسخ ثم المدير ← النسخ الاحتياطية ← استرجاع (يلزم مفتاح النسخ).'),
      h('div', { style: { display: 'grid', gap: '10px' } }, bucket, prefix, on, stateLine,
        row(button(tr('Save', 'حفظ'), { onClick: async () => {
          try { await api.put('/api/cloud/settings', { bucket: bucket.input.value, prefix: prefix.input.value, offsiteEnabled: on.input.checked }); toast(tr('Saved', 'تم الحفظ'), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
        } }),
        button(tr('Copy now', 'انسخ الآن'), { kind: 'outlined', icon: 'cloud_upload_outlined', onClick: async () => {
          toast(tr('Copying… large backups can take a few minutes', 'جارٍ النسخ… قد تستغرق النسخ الكبيرة دقائق'));
          try { const r = await api.post('/api/cloud/offsite/upload-now'); toast(r.ok ? (r.uploaded ? tr(`Copied: ${r.uploaded}`, `تم النسخ: ${r.uploaded}`) : tr('Nothing new to copy', 'لا جديد للنسخ')) : r.error, r.ok ? 'success' : 'error'); load(); } catch (e) { toast(e.message, 'error'); }
        } }))));
  }

  function pushBox(st) {
    const w = st.web || {};
    const f = (k, label) => { const x = field(label, { value: w[k] || '', dir: 'ltr' }); x.dataset.k = k; return x; };
    const fields = [f('apiKey', 'apiKey'), f('projectId', 'projectId'), f('messagingSenderId', 'messagingSenderId'), f('appId', 'appId'), f('vapidKey', tr('Web push key (VAPID public key)', 'مفتاح الإشعارات للويب (VAPID العام)'))];
    const on = toggle(st.pushEnabled, tr('Send alerts to registered phones and browsers', 'إرسال التنبيهات للهواتف والمتصفحات المسجلة'));
    return box(tr('3. Phone and browser alerts', '3. تنبيهات الهاتف والمتصفح'),
      tr(`Title only, by kind ("New lab result", "Patient arrived"), and "Open PatientFlow". Never a name, number or result. Devices registered: ${st.push.devices}. The values below are your Firebase web app's public settings (Project settings → Your apps; Cloud Messaging → Web Push certificates). Browsers allow alerts only over HTTPS.`,
        `عنوان عام فقط حسب النوع («نتيجة مختبر جديدة»، «وصول مريض») و«افتح PatientFlow». لا اسم ولا رقم ولا نتيجة. الأجهزة المسجلة: ${st.push.devices}. القيم أدناه إعدادات عامة لتطبيق الويب في Firebase. المتصفحات تسمح بالتنبيهات عبر HTTPS فقط.`),
      h('div', { style: { display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(240px, 1fr))', gap: '10px' } }, fields),
      h('div', { style: { margin: '12px 0' } }, on),
      row(button(tr('Save', 'حفظ'), { onClick: async () => {
        const web = {};
        for (const x of fields) web[x.dataset.k] = x.input.value.trim();
        try { await api.put('/api/cloud/settings', { web, pushEnabled: on.input.checked }); toast(tr('Saved', 'تم الحفظ'), 'success'); load(); } catch (e) { toast(e.message, 'error'); }
      } }),
      button(tr('Send me a test alert', 'أرسل لي تنبيه اختبار'), { kind: 'outlined', icon: 'notifications_active_outlined', onClick: async () => {
        try { const r = await api.post('/api/cloud/push/test'); toast(r.sent ? tr(`Sent to ${r.sent} device(s)`, `أُرسل إلى ${r.sent} جهاز`) : tr('None of your devices has alerts on (My security → Alerts on this device).', 'لا يوجد جهاز لك فعّل التنبيهات (أمان حسابي ← التنبيهات على هذا الجهاز).'), r.sent ? 'success' : 'warning'); } catch (e) { toast(e.message, 'error'); }
      } })));
  }

  const crashBox = () => box(tr('4. Crash reports', '4. تقارير الأعطال'),
    tr('Crashes of this browser version and of the server already go to Admin → Error log, inside the hospital. Firebase Crashlytics is for the phone app: it is added in the app\'s own code (see FIREBASE_SETUP.md). No patient data is ever put in crash reports.',
      'أعطال نسخة المتصفح والخادم تذهب أصلاً إلى المدير ← سجل الأخطاء داخل المستشفى. Firebase Crashlytics مخصص لتطبيق الهاتف ويُضاف في كود التطبيق نفسه (انظر FIREBASE_SETUP.md). لا تُوضع بيانات المرضى في تقارير الأعطال أبداً.'));

  load();
  return null;
}
