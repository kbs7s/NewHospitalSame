# Patient Flow — Setup guide

## 1. Server PC (once)
1. Pick one PC that stays on (reception or a small server). Connect it to the hospital network by cable if you can.
2. In Windows **Settings → Network**, set the hospital network to **Private**.
3. Unzip **PatientFlow-Server-x.y.z.zip**. Right-click **Install.cmd → Run as administrator**.
   - This installs to `C:\PatientFlowServer`, starts the server automatically when Windows starts (even if nobody signs in), restarts it if it stops, and opens port 8080 on Private networks only.
   - **Moving from an old PC?** Before installing, stop the old server and copy its `hospital.db` into `C:\PatientFlowServer\data\`. The installer never replaces an existing database.
4. The window lists the addresses to use, for example `http://192.168.1.20:8080`. Write this down.
   - Ask IT to give this PC a **fixed IP address** (a router "DHCP reservation") so the address never changes.
5. Plug in a USB drive for backups. Then in the app, go to **Admin tools → Backups → Change folder**, for example `E:\HospitalBackups`.

To update the server, unzip the new version and run **Install.cmd** again (your data is kept). To remove it, run `uninstall-server.ps1`; your data folder is never deleted.

## 2. Windows PCs (each one)
Unzip **PatientFlow-Windows-x.y.z.zip** and double-click **Install.cmd**. Open **Patient Flow** from the Start menu and enter the server address.

## 3. Android phones (each one)
1. Copy **PatientFlow-x.y.z.apk** to the phone and open it. Allow "Install unknown apps" for the file manager when asked.
2. **If an older test version is installed, uninstall it first**, because this release is signed differently.
3. Open Patient Flow, enter the server address, and sign in. The phone must be on the hospital WiFi.

## 4. First sign-in
User `admin`, password `admin123`. You must choose a new password straight away. Then go to **Admin tools** and set:
- Hospital profile (name, logo, currency, and the footer printed on letters and documents: address, phone, email)
- Users (the **Writer** role is for the hospital's official letters; it sees no medical or billing data)
- Rooms
- Doctors
- Price list
- Backups folder
- Printing & PDFs (print the registration paper automatically, save a PDF of every paper on the server, offer WhatsApp after registering)

**Print station (the PC with the printer):** open Patient Flow on that PC, go to **Settings → Print station**, switch on **Use this PC as the print station** and choose the printer. Keep the app open and signed in there. Papers sent from other PCs and phones (registrations, documents, letters, receipts) print on it automatically; if it is off, they wait and print when it is back. Saved PDFs are in `C:\PatientFlowServer\data\pdfs\` and are part of the backups.

Access from outside the hospital: see **REMOTE_ACCESS.md**. Use a VPN and never open router ports.

## 5. Keep safe
- **Backups:** check **Admin tools → Backups** weekly. A red or amber warning means backups failed or are older than 2 days.
- **Is the server running?** On any device on the hospital network, open `http://<server address>/api/health` in a browser (for example `http://192.168.1.20:8080/api/health`). It should show `"ok":true`.
- **Server logs:** if something goes wrong, the server writes what happened to `C:\PatientFlowServer\data\logs\server.log` (older entries in `server.1.log` … `server.4.log`; about 25 MB at most). Send this file to IT. To keep logs somewhere else, install with `install-server.ps1 -LogDir D:\PatientFlowLogs`.
- **Android signing key** (`C:\Projects\PatientFlow-signing-key\`, on the PC used to build the app): keep two copies, for example on a USB drive and in a safe. Without it, phones cannot receive app updates.

---

<div dir="rtl">

# متابعة المرضى — دليل التثبيت

## ١. حاسوب الخادم (مرة واحدة)
١. اختر حاسوباً يبقى يعمل دائماً (الاستقبال أو خادم صغير)، ويُفضّل توصيله بالشبكة بسلك.
٢. من **الإعدادات ← الشبكة** في ويندوز اجعل شبكة المستشفى **خاصة (Private)**.
٣. فك ضغط **PatientFlow-Server-x.y.z.zip**، ثم انقر بالزر الأيمن على **Install.cmd ← تشغيل كمسؤول**.
   - يُثبَّت الخادم في `C:\PatientFlowServer`، ويعمل تلقائياً عند تشغيل ويندوز حتى دون تسجيل دخول أي مستخدم، ويُعاد تشغيله تلقائياً إذا توقف، ويُفتح المنفذ 8080 على الشبكات الخاصة فقط.
   - **إذا كنت تنقل الخادم من حاسوب قديم:** أوقف الخادم القديم وانسخ ملف `hospital.db` إلى `C:\PatientFlowServer\data\` قبل التثبيت. المثبّت لا يستبدل قاعدة بيانات موجودة أبداً.
٤. تعرض النافذة عناوين الخادم، مثل `http://192.168.1.20:8080`. احتفظ بهذا العنوان.
   - اطلب من قسم تقنية المعلومات تثبيت عنوان IP لهذا الحاسوب (حجز DHCP في الراوتر) كي لا يتغير العنوان.
٥. صِل ذاكرة USB للنسخ الاحتياطي، ثم من التطبيق: **أدوات المدير ← النسخ الاحتياطي ← تغيير المجلد**، مثل `E:\HospitalBackups`.

لتحديث الخادم: فك ضغط النسخة الجديدة وشغّل **Install.cmd** مرة أخرى، وستبقى البيانات كما هي. لإزالته شغّل `uninstall-server.ps1`، ولن يُحذف مجلد البيانات أبداً.

## ٢. حواسيب ويندوز (لكل حاسوب)
فك ضغط **PatientFlow-Windows-x.y.z.zip** وانقر مرتين على **Install.cmd**. افتح **Patient Flow** من قائمة ابدأ وأدخل عنوان الخادم.

## ٣. هواتف أندرويد (لكل هاتف)
١. انسخ **PatientFlow-x.y.z.apk** إلى الهاتف وافتحه، ووافق على "تثبيت تطبيقات غير معروفة" عند الطلب.
٢. **إذا كانت نسخة تجريبية قديمة مثبّتة فاحذفها أولاً**، لأن هذه النسخة موقّعة بمفتاح مختلف.
٣. افتح التطبيق وأدخل عنوان الخادم ثم سجّل الدخول. يجب أن يكون الهاتف متصلاً بشبكة WiFi المستشفى.

## ٤. أول تسجيل دخول
اسم المستخدم `admin` وكلمة المرور `admin123`، وسيُطلب منك اختيار كلمة مرور جديدة فوراً. ثم اضبط من **أدوات المدير**:
- ملف المستشفى (الاسم والشعار والعملة، والتذييل الذي يُطبع على الكتب والمستندات: العنوان والهاتف والبريد)
- المستخدمين (دور **الكاتب** مخصص للكتب الرسمية للمستشفى، ولا يرى أي بيانات طبية أو مالية)
- الغرف
- الأطباء
- قائمة الأسعار
- مجلد النسخ الاحتياطي
- الطباعة وملفات PDF (طباعة ورقة التسجيل تلقائياً، حفظ نسخة PDF من كل ورقة على الخادم، عرض رسالة واتساب بعد التسجيل)

**محطة الطباعة (الحاسوب المتصل بالطابعة):** افتح التطبيق على هذا الحاسوب، ثم **الإعدادات ← محطة الطباعة**، وفعّل **استخدام هذا الحاسوب كمحطة طباعة** واختر الطابعة. أبقِ التطبيق مفتوحاً ومسجلاً. الأوراق المرسلة من الحواسيب والهواتف الأخرى (التسجيل والمستندات والكتب ووصولات القبض) تُطبع عليه تلقائياً، وإذا كان مطفأً تنتظر حتى يعود. ملفات PDF المحفوظة موجودة في `C:\PatientFlowServer\data\pdfs\` وهي ضمن النسخ الاحتياطي.

للوصول من خارج المستشفى راجع **REMOTE_ACCESS.md**: استخدم VPN ولا تفتح منافذ الراوتر أبداً.

## ٥. للحفظ والأمان
- **النسخ الاحتياطي:** راجع **أدوات المدير ← النسخ الاحتياطي** أسبوعياً. التحذير الأحمر أو البرتقالي يعني أن النسخ فشل أو أنه أقدم من يومين.
- **هل الخادم يعمل؟** من أي جهاز على شبكة المستشفى افتح في المتصفح `http://<عنوان الخادم>/api/health` (مثلاً `http://192.168.1.20:8080/api/health`)، ويجب أن يظهر `"ok":true`.
- **سجلات الخادم:** عند حدوث مشكلة يكتب الخادم ما جرى في `C:\PatientFlowServer\data\logs\server.log` (والأقدم في `server.1.log` … `server.4.log`، بحد أقصى نحو 25 ميغابايت). أرسل هذا الملف إلى قسم تقنية المعلومات. لحفظ السجلات في مكان آخر ثبّت الخادم بالأمر `install-server.ps1 -LogDir D:\PatientFlowLogs`.
- **مفتاح توقيع تطبيق أندرويد** (`C:\Projects\PatientFlow-signing-key\` على الحاسوب الذي بُني عليه التطبيق): احتفظ بنسختين منه، مثلاً على ذاكرة USB وفي خزنة. بدونه لا يمكن تحديث التطبيق على الهواتف.

</div>
