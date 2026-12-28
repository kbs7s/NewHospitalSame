# Patient Flow — Setup guide

Patient Flow runs as one **server** on one PC. Every other PC opens it in **Chrome or Edge**. Nothing is installed on those PCs.

## 1. Server PC (once)
1. Pick one PC that stays on (reception or a small server). Connect it to the hospital network by cable if you can.
2. In Windows **Settings → Network**, set the hospital network to **Private**.
3. Unzip the server package and double-click **Install.cmd**. Say **Yes** when Windows asks for administrator rights.
   - This installs to `C:\PatientFlowServer`, starts the server automatically when Windows starts (even if nobody signs in), restarts it if it stops, and opens port 8080 on Private networks only.
   - Only administrators can open `C:\PatientFlowServer`, because it holds the patient records. Windows may say *"You don't currently have permission"* when you open it in Explorer. Click **Continue** (administrators only).
   - **Moving from an old PC?** Before installing, stop the old server and copy its `hospital.db` into `C:\PatientFlowServer\data\`. The installer never replaces an existing database.
4. The window lists the addresses to use, for example `http://192.168.1.20:8080`. Write this down.
   - Ask IT to give this PC a **fixed IP address** (a router "DHCP reservation") so the address never changes.
5. Plug in a USB drive for backups. Then go to **Admin tools → Backups → Change folder** and choose a folder on it, for example `E:\HospitalBackups`. The backups contain every patient record, so keep the drive locked away.

To update the server, unzip the new version and run **Install.cmd** again (your data is kept). To remove it, run `uninstall-server.ps1`; your data folder is never deleted.

## 2. The other PCs (each one)
1. Open **Chrome** or **Edge** and type the server's address, for example `http://192.168.1.20:8080`.
2. Add it to the bookmarks bar, or make a desktop shortcut (Edge: **… → Apps → Install this site as an app**).
3. Sign in with your username and password.

**Printing:** a print opens the browser's print window with the A4 page (or the receipt slip). Choose the printer there. Each PC prints on its own printer.
**Excel (CSV) files** are saved in the browser's **Downloads** folder.

## 3. First sign-in
A new install has one account, the **maintenance account**: user `maintenance`, password `admin123`. You must choose a new password straight away. Keep this account for the IT person: it can do everything an Admin can, the other Admins cannot see or change it, and only it has **Admin tools → Maintenance** (server, database check, server log).

Then create the hospital's **Admin** account: **Admin tools → Users → +**, role **Admin**. Sign in with it and go to **Admin tools** to set:
- Hospital profile (name, logo, currency, and the footer printed on letters and documents: address, phone, email)
- Users (the **Writer** role is for the hospital's official letters; it sees no medical or billing data)
- Rooms
- Doctors
- Price list
- Backups folder
- Printing (print the registration paper automatically on the PC that registers the patient, offer WhatsApp after registering)

Access from outside the hospital: see **REMOTE_ACCESS.md**. Use a VPN and never open router ports.

## 4. Keep safe
- **Backups:** check **Admin tools → Backups** weekly. A red or amber warning means backups failed or are older than 2 days.
- **Is the server running?** On any PC on the hospital network, open `http://<server address>/api/health` in the browser (for example `http://192.168.1.20:8080/api/health`). It should show `"ok":true`.
- **Server logs:** if something goes wrong, the server writes what happened to `C:\PatientFlowServer\data\logs\server.log` (older entries in `server.1.log` … `server.4.log`; about 25 MB at most). Send this file to IT. To keep logs somewhere else, install with `Install.cmd -LogDir D:\PatientFlowLogs`.
- **Shared PCs:** always **Sign out** when you leave a PC that others use.

---

<div dir="rtl">

# متابعة المرضى — دليل التثبيت

يعمل برنامج متابعة المرضى كـ**خادم** واحد على حاسوب واحد، وتفتحه بقية الحواسيب في متصفح **Chrome أو Edge**، دون تثبيت أي شيء عليها.

## ١. حاسوب الخادم (مرة واحدة)
١. اختر حاسوباً يبقى يعمل دائماً (الاستقبال أو خادم صغير)، ويُفضّل توصيله بالشبكة بسلك.
٢. من **الإعدادات ← الشبكة** في ويندوز اجعل شبكة المستشفى **خاصة (Private)**.
٣. فك ضغط حزمة الخادم وانقر مرتين على **Install.cmd**، ووافق بـ**نعم** عندما يطلب ويندوز صلاحيات المسؤول.
   - يُثبَّت الخادم في `C:\PatientFlowServer`، ويعمل تلقائياً عند تشغيل ويندوز حتى دون تسجيل دخول أي مستخدم، ويُعاد تشغيله تلقائياً إذا توقف، ويُفتح المنفذ 8080 على الشبكات الخاصة فقط.
   - لا يستطيع فتح المجلد `C:\PatientFlowServer` إلا المسؤولون، لأنه يحتوي سجلات المرضى. قد يظهر في مستكشف الملفات *«ليس لديك حالياً إذن»*، فاضغط **متابعة** (للمسؤولين فقط).
   - **إذا كنت تنقل الخادم من حاسوب قديم:** أوقف الخادم القديم وانسخ ملف `hospital.db` إلى `C:\PatientFlowServer\data\` قبل التثبيت. المثبّت لا يستبدل قاعدة بيانات موجودة أبداً.
٤. تعرض النافذة عناوين الخادم، مثل `http://192.168.1.20:8080`. احتفظ بهذا العنوان.
   - اطلب من قسم تقنية المعلومات تثبيت عنوان IP لهذا الحاسوب (حجز DHCP في الراوتر) كي لا يتغير العنوان.
٥. صِل ذاكرة USB للنسخ الاحتياطي، ثم من **أدوات المدير ← النسخ الاحتياطي ← تغيير المجلد** اختر مجلداً عليها، مثل `E:\HospitalBackups`. النسخ الاحتياطية تحتوي كل سجلات المرضى، فاحفظ الذاكرة في مكان مقفل.

لتحديث الخادم: فك ضغط النسخة الجديدة وشغّل **Install.cmd** مرة أخرى، وستبقى البيانات كما هي. لإزالته شغّل `uninstall-server.ps1`، ولن يُحذف مجلد البيانات أبداً.

## ٢. بقية الحواسيب (لكل حاسوب)
١. افتح **Chrome** أو **Edge** واكتب عنوان الخادم، مثل `http://192.168.1.20:8080`.
٢. أضفه إلى شريط الإشارات المرجعية، أو أنشئ اختصاراً على سطح المكتب (في Edge: **… ← التطبيقات ← تثبيت هذا الموقع كتطبيق**).
٣. سجّل الدخول باسم المستخدم وكلمة المرور.

**الطباعة:** تفتح نافذة الطباعة في المتصفح بصفحة A4 (أو ورقة الوصل)، ويُختار الطابعة منها. كل حاسوب يطبع على طابعته.
**ملفات Excel (CSV)** تُحفظ في مجلد **التنزيلات** في المتصفح.

## ٣. أول تسجيل دخول
التثبيت الجديد فيه حساب واحد هو **حساب الصيانة**: اسم المستخدم `maintenance` وكلمة المرور `admin123`، وسيُطلب منك اختيار كلمة مرور جديدة فوراً. احتفظ بهذا الحساب لمسؤول التقنية: يستطيع كل ما يستطيعه المدير، ولا يستطيع المدراء الآخرون رؤيته أو تغييره، وله وحده **أدوات المدير ← الصيانة** (الخادم، فحص قاعدة البيانات، سجل الخادم).

بعدها أنشئ حساب **المدير** للمستشفى: **أدوات المدير ← المستخدمون ← +**، والدور **مدير**. سجّل الدخول به واضبط من **أدوات المدير**:
- ملف المستشفى (الاسم والشعار والعملة، والتذييل الذي يُطبع على الكتب والمستندات: العنوان والهاتف والبريد)
- المستخدمين (دور **الكاتب** مخصص للكتب الرسمية للمستشفى، ولا يرى أي بيانات طبية أو مالية)
- الغرف
- الأطباء
- قائمة الأسعار
- مجلد النسخ الاحتياطي
- الطباعة (طباعة ورقة التسجيل تلقائياً على الحاسوب الذي يسجّل المريض، عرض رسالة واتساب بعد التسجيل)

للوصول من خارج المستشفى راجع **REMOTE_ACCESS.md**: استخدم VPN ولا تفتح منافذ الراوتر أبداً.

## ٤. للحفظ والأمان
- **النسخ الاحتياطي:** راجع **أدوات المدير ← النسخ الاحتياطي** أسبوعياً. التحذير الأحمر أو البرتقالي يعني أن النسخ فشل أو أنه أقدم من يومين.
- **هل الخادم يعمل؟** من أي حاسوب على شبكة المستشفى افتح في المتصفح `http://<عنوان الخادم>/api/health` (مثلاً `http://192.168.1.20:8080/api/health`)، ويجب أن يظهر `"ok":true`.
- **سجلات الخادم:** عند حدوث مشكلة يكتب الخادم ما جرى في `C:\PatientFlowServer\data\logs\server.log` (والأقدم في `server.1.log` … `server.4.log`، بحد أقصى نحو 25 ميغابايت). أرسل هذا الملف إلى قسم تقنية المعلومات. لحفظ السجلات في مكان آخر ثبّت الخادم بالأمر `Install.cmd -LogDir D:\PatientFlowLogs`.
- **الحواسيب المشتركة:** سجّل **الخروج** دائماً عند ترك حاسوب يستعمله غيرك.

</div>
