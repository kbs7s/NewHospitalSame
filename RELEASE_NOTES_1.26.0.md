# Patient Flow 1.26.0 — release notes

Patient Flow runs in a web browser. One server PC hands it out; every other PC opens it in Chrome or Edge.

## New: the browser version
The same program, with the same roles, departments, screens, colours, Arabic and English, and the same prints, now opens in Chrome or Edge on any PC of the hospital network, with nothing to install on that PC.

- **How to open it:** type the server's address in the browser, for example `http://192.168.1.20:8080`. Sign in with your usual username and password.
- **Same live data:** every browser works on the same server, so a patient registered on one PC is seen at once on the others.
- **Prints:** a print opens the browser's print window with the same A4 page as the app. Choose the printer there.
- **Excel (CSV) files** are saved in the browser's Downloads folder.
- **Not in the browser version:** the print station (a PC that prints automatically for the others) and PDF copies saved on the server. Each PC prints on its own printer, and alerts show inside the program.
- **View as this role (Admin):** opens in a new browser tab, read only. Closing it with Exit preview ends that session.
- **Light and fast:** the browser version is a small program written for the browser, so it opens quickly even on older PCs.
- **HTTPS:** with a self-signed certificate, the browser asks once to trust the server's address (Advanced → Continue).
- **Installing:** the server package has a new `web` folder. `install-server.ps1` copies it next to `hospital_server.exe` (in `C:\PatientFlowServer\web`), and the server hands it out by itself. The server's window says where it found it. Another folder can be chosen with `--web-dir`.

---

# متابعة المرضى 1.26.0 — ملاحظات الإصدار

يعمل برنامج متابعة المرضى في متصفح الإنترنت. حاسوب خادم واحد يقدّمه، وتفتحه بقية الحواسيب في Chrome أو Edge.

## جديد: نسخة المتصفح
البرنامج نفسه، بنفس الأدوار والأقسام والشاشات والألوان والعربية والإنجليزية، وبنفس المطبوعات، يفتح الآن في Chrome أو Edge على أي حاسوب في شبكة المستشفى بدون تثبيت أي شيء عليه.

- **طريقة فتحه:** اكتب عنوان الخادم في المتصفح، مثل `http://192.168.1.20:8080`، ثم سجّل الدخول باسم المستخدم وكلمة المرور المعتادة.
- **نفس البيانات مباشرة:** كل المتصفحات تعمل على نفس الخادم، فالمريض المسجّل على حاسوب يظهر فوراً على البقية.
- **الطباعة:** تفتح نافذة الطباعة في المتصفح بنفس صفحة A4 التي يطبعها التطبيق، ويُختار الطابعة منها.
- **ملفات Excel (CSV)** تُحفظ في مجلد التنزيلات في المتصفح.
- **غير موجود في نسخة المتصفح:** محطة الطباعة (حاسوب يطبع تلقائياً للبقية) ونسخ PDF المحفوظة على الخادم. كل حاسوب يطبع على طابعته، والتنبيهات تظهر داخل البرنامج.
- **عرض كهذا الدور (المدير):** يفتح في تبويب جديد في المتصفح للقراءة فقط، والخروج بزر «إنهاء المعاينة» ينهي تلك الجلسة.
- **خفيف وسريع:** نسخة المتصفح برنامج صغير مكتوب للمتصفح، فيفتح بسرعة حتى على الحواسيب القديمة.
- **HTTPS:** مع شهادة موقّعة ذاتياً يطلب المتصفح مرة واحدة الثقة بعنوان الخادم (خيارات متقدمة ← متابعة).
- **التثبيت:** في حزمة الخادم مجلد جديد `web`. يقوم `install-server.ps1` بنسخه بجانب `hospital_server.exe` (في `C:\PatientFlowServer\web`)، والخادم يقدّمه بنفسه، وتذكر نافذة الخادم أين وجده. يمكن اختيار مجلد آخر بـ `--web-dir`.
