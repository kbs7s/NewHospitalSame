# Patient Flow — Using it from outside the hospital

**Short version:** use a VPN (Tailscale or WireGuard). **Never** open a port on the hospital router ("port forwarding"). The server holds patient records and must not be reachable from the open internet.

## Recommended: Tailscale (easiest)
1. Create a free Tailscale account for the hospital (an IT/admin email, not a personal one).
2. Install Tailscale on the **server PC** and sign in. In the Tailscale admin page, turn on "key expiry disabled" for this machine only, so it stays connected.
3. Install Tailscale on each laptop that needs remote access, and sign in to the same account. Remove devices from the admin page when staff leave.
4. In the browser, open the server's Tailscale address, for example `http://100.x.y.z:8080`. You can see it in the Tailscale app on the server.
5. In the Tailscale admin page, use **Access controls** to allow only port 8080 to the server.

Traffic between devices is encrypted by the VPN itself, even with `http://`.

## Alternative: WireGuard
If the hospital router supports WireGuard (many MikroTik, OpenWrt, pfSense and UniFi devices do), IT can create a VPN profile for each device. This opens only the VPN's own UDP port, never port 8080. Open the server's normal LAN address in the browser while connected.

## HTTPS on the hospital network — automatic since 1.33.0

The server now makes its own **hospital certificate** and serves **https on port 8443** next to the normal port 8080. Port 8080 keeps working, so nothing stops while you switch.

1. **On the server PC:** the installer opens port 8443 in the firewall and makes this PC trust the certificate. It then prints the secure addresses, e.g. `https://192.168.1.20:8443`.
2. **On every other PC and phone, once:**
   1. Open `http://<server address>:8080/secure.html`.
   2. Download the certificate and check that its **fingerprint** matches the one in the server log (also shown on that page).
   3. Install it as shown for Windows, Android or iPhone, then open the https address and bookmark it.

   Until then, the program shows a small reminder at the bottom on plain http.
3. **Renewal is automatic.** The server certificate is renewed before it ends, or when the PC gets a new address. Devices don't need to do anything again, because they trust the same hospital certificate (valid 10 years).
4. **The hospital certificate can only vouch for this server's own names** (name constraints). It can't be used to fake Google, a bank or any public site.
5. **Turn it off:** `Install.cmd -HttpsPort 0`. **Use your own certificate instead:** `-CertFile` (below).
6. **Two-step sign-in and phone/browser alerts** work only over https.

## Optional: your own certificate (instead of the automatic one)
This adds encryption on the WiFi itself, for example if the WiFi is shared or old.
1. On the server PC, in the server folder: `powershell -ExecutionPolicy Bypass -File make-selfsigned-cert.ps1 -Out C:\PatientFlowServer\server.pfx` and choose a password. This saves `server.pfx` (private: it stays on the server) and `server.cer` (public: for the other PCs).
2. Reinstall the server with the certificate: `Install.cmd -CertFile C:\PatientFlowServer\server.pfx`. It asks for the password (hidden).
3. Make each PC trust the server once, so the browser shows no warning: copy `server.cer` to the PC, double-click it → **Install Certificate** → **Local Machine** → **Place all certificates in the following store** → **Trusted Root Certification Authorities** → Finish. (IT can do this for all PCs at once with a Group Policy.)
4. On each PC open `https://192.168.x.x:8080` (use the same address that the certificate lists).
5. To check that it is the real server, click the padlock → certificate: its **SHA-256 fingerprint** must match the one printed by `make-selfsigned-cert.ps1` and in the server's window and log.
6. If the certificate is renewed, install the new `server.cer` on each PC the same way.

## Do not
- Do not forward port 8080 (or any port) on the router to the server.
- Do not put the server in a router "DMZ".
- Do not share the Tailscale account password. Invite people instead, and remove them when they leave.
- Do not copy `server.pfx` to other PCs. Only `server.cer` goes to them.

---

<div dir="rtl">

# متابعة المرضى — الاستخدام من خارج المستشفى

**باختصار:** استخدم شبكة VPN (Tailscale أو WireGuard). **لا تفتح أبداً** أي منفذ في راوتر المستشفى (Port Forwarding). الخادم يحتوي على سجلات المرضى ويجب ألا يكون متاحاً على الإنترنت المفتوح.

## الطريقة الموصى بها: Tailscale (الأسهل)
١. أنشئ حساب Tailscale مجانياً للمستشفى ببريد قسم تقنية المعلومات، وليس ببريد شخصي.
٢. ثبّت Tailscale على **حاسوب الخادم** وسجّل الدخول. من صفحة الإدارة عطّل انتهاء صلاحية المفتاح (key expiry) لهذا الجهاز فقط كي يبقى متصلاً.
٣. ثبّت Tailscale على كل حاسوب محمول يحتاج الوصول من الخارج وسجّل الدخول بنفس الحساب. احذف الأجهزة من صفحة الإدارة عند مغادرة الموظفين.
٤. افتح في المتصفح عنوان الخادم في Tailscale، مثل `http://100.x.y.z:8080`، ويظهر هذا العنوان في تطبيق Tailscale على الخادم.
٥. من صفحة الإدارة استخدم **التحكم بالوصول (Access controls)** للسماح بالمنفذ 8080 فقط إلى الخادم.

الاتصال بين الأجهزة مشفّر عبر الـ VPN نفسه حتى مع `http://`.

## بديل: WireGuard
إذا كان راوتر المستشفى يدعم WireGuard، يمكن لقسم تقنية المعلومات إنشاء ملف VPN لكل جهاز. هذا يفتح منفذ UDP الخاص بالـ VPN فقط وليس المنفذ 8080. افتح عنوان الخادم المعتاد في الشبكة الداخلية في المتصفح أثناء الاتصال.

## اختياري: HTTPS داخل شبكة المستشفى
يضيف تشفيراً على شبكة الـ WiFi نفسها، مثلاً إذا كانت مشتركة أو قديمة.
١. على حاسوب الخادم وفي مجلد الخادم شغّل: `powershell -ExecutionPolicy Bypass -File make-selfsigned-cert.ps1 -Out C:\PatientFlowServer\server.pfx` واختر كلمة مرور. يُحفظ الملف `server.pfx` (خاص: يبقى على الخادم) والملف `server.cer` (عام: لبقية الحواسيب).
٢. أعد تثبيت الخادم مع الشهادة: `Install.cmd -CertFile C:\PatientFlowServer\server.pfx`، وسيطلب كلمة المرور (مخفية).
٣. اجعل كل حاسوب يثق بالخادم مرة واحدة كي لا يظهر تحذير في المتصفح: انسخ `server.cer` إلى الحاسوب، وانقر عليه مرتين ← **تثبيت الشهادة** ← **الجهاز المحلي** ← **وضع كافة الشهادات في المخزن التالي** ← **المراجع المصدقة الجذر الموثوق بها** ← إنهاء. (يمكن لقسم تقنية المعلومات فعل ذلك لكل الحواسيب مرة واحدة عبر Group Policy.)
٤. افتح على كل حاسوب `https://192.168.x.x:8080` (بنفس العنوان المذكور في الشهادة).
٥. للتأكد أنه الخادم الحقيقي اضغط على القفل ← الشهادة: يجب أن تطابق **بصمة SHA-256** البصمة التي طبعها `make-selfsigned-cert.ps1` وتلك الظاهرة في نافذة الخادم وسجلّه.
٦. عند تجديد الشهادة ثبّت ملف `server.cer` الجديد على كل حاسوب بنفس الطريقة.

## لا تفعل
- لا تحوّل المنفذ 8080 أو أي منفذ آخر في الراوتر إلى الخادم.
- لا تضع الخادم في منطقة DMZ في الراوتر.
- لا تشارك كلمة مرور حساب Tailscale؛ أضف الأشخاص بدعوات واحذفهم عند مغادرتهم.
- لا تنسخ `server.pfx` إلى حواسيب أخرى؛ فقط `server.cer` يُوزَّع عليها.

</div>
