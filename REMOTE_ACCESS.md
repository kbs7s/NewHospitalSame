# Patient Flow — Using it from outside the hospital

**Short version:** use a VPN (Tailscale or WireGuard). **Never** open a port on the hospital router ("port forwarding"). The server holds patient records and must not be reachable from the open internet.

## Recommended: Tailscale (easiest)
1. Create a free Tailscale account for the hospital (an IT/admin email, not a personal one).
2. Install Tailscale on the **server PC** and sign in. In the Tailscale admin page, turn on "key expiry disabled" for this machine only, so it stays connected.
3. Install Tailscale on each phone or laptop that needs remote access, and sign in to the same account. Remove devices from the admin page when staff leave.
4. In the app, use the server's Tailscale address, for example `http://100.x.y.z:8080`. You can see it in the Tailscale app on the server.
5. In the Tailscale admin page, use **Access controls** to allow only port 8080 to the server.

Traffic between devices is encrypted by the VPN itself, even with `http://`.

## Alternative: WireGuard
If the hospital router supports WireGuard (many MikroTik, OpenWrt, pfSense and UniFi devices do), IT can create a VPN profile for each device. This opens only the VPN's own UDP port, never port 8080. Use the server's normal LAN address in the app while connected.

## Optional: HTTPS on the hospital network
This adds encryption on the WiFi itself, for example if the WiFi is shared or old.
1. On the server PC, in the server folder: `powershell -ExecutionPolicy Bypass -File make-selfsigned-cert.ps1 -Out C:\PatientFlowServer\server.pfx` and choose a password.
2. Reinstall the server with the certificate: `Install.cmd -CertFile C:\PatientFlowServer\server.pfx -CertPassword <password>`
3. The server window and log show **Certificate fingerprint (SHA-256): AB:CD:…**
4. On each device, change the server address to `https://192.168.x.x:8080`. The app shows the fingerprint once. Check that it matches, then tap **Trust**. The app will then accept only that exact certificate.
5. If the certificate is renewed, each device asks again. Check the new fingerprint the same way.

## Do not
- Do not forward port 8080 (or any port) on the router to the server.
- Do not put the server in a router "DMZ".
- Do not share the Tailscale account password. Invite people instead, and remove them when they leave.

---

<div dir="rtl">

# متابعة المرضى — الاستخدام من خارج المستشفى

**باختصار:** استخدم شبكة VPN (Tailscale أو WireGuard). **لا تفتح أبداً** أي منفذ في راوتر المستشفى (Port Forwarding). الخادم يحتوي على سجلات المرضى ويجب ألا يكون متاحاً على الإنترنت المفتوح.

## الطريقة الموصى بها: Tailscale (الأسهل)
١. أنشئ حساب Tailscale مجانياً للمستشفى ببريد قسم تقنية المعلومات، وليس ببريد شخصي.
٢. ثبّت Tailscale على **حاسوب الخادم** وسجّل الدخول. من صفحة الإدارة عطّل انتهاء صلاحية المفتاح (key expiry) لهذا الجهاز فقط كي يبقى متصلاً.
٣. ثبّت Tailscale على كل هاتف أو حاسوب يحتاج الوصول من الخارج وسجّل الدخول بنفس الحساب. احذف الأجهزة من صفحة الإدارة عند مغادرة الموظفين.
٤. في التطبيق استخدم عنوان الخادم في Tailscale، مثل `http://100.x.y.z:8080`، ويظهر هذا العنوان في تطبيق Tailscale على الخادم.
٥. من صفحة الإدارة استخدم **التحكم بالوصول (Access controls)** للسماح بالمنفذ 8080 فقط إلى الخادم.

الاتصال بين الأجهزة مشفّر عبر الـ VPN نفسه حتى مع `http://`.

## بديل: WireGuard
إذا كان راوتر المستشفى يدعم WireGuard، يمكن لقسم تقنية المعلومات إنشاء ملف VPN لكل جهاز. هذا يفتح منفذ UDP الخاص بالـ VPN فقط وليس المنفذ 8080. استخدم عنوان الخادم المعتاد في الشبكة الداخلية أثناء الاتصال.

## اختياري: HTTPS داخل شبكة المستشفى
يضيف تشفيراً على شبكة الـ WiFi نفسها، مثلاً إذا كانت مشتركة أو قديمة.
١. على حاسوب الخادم وفي مجلد الخادم شغّل: `powershell -ExecutionPolicy Bypass -File make-selfsigned-cert.ps1 -Out C:\PatientFlowServer\server.pfx` واختر كلمة مرور.
٢. أعد تثبيت الخادم مع الشهادة: `Install.cmd -CertFile C:\PatientFlowServer\server.pfx -CertPassword <كلمة المرور>`
٣. تُظهر نافذة الخادم وسجلّه **Certificate fingerprint (SHA-256): AB:CD:…**
٤. على كل جهاز غيّر عنوان الخادم إلى `https://192.168.x.x:8080`. سيعرض التطبيق البصمة مرة واحدة، تأكد من تطابقها ثم اضغط **وثوق**. بعدها لن يقبل التطبيق إلا هذه الشهادة بعينها.
٥. عند تجديد الشهادة سيسأل كل جهاز مرة أخرى، فتحقق من البصمة الجديدة بنفس الطريقة.

## لا تفعل
- لا تحوّل المنفذ 8080 أو أي منفذ آخر في الراوتر إلى الخادم.
- لا تضع الخادم في منطقة DMZ في الراوتر.
- لا تشارك كلمة مرور حساب Tailscale؛ أضف الأشخاص بدعوات واحذفهم عند مغادرتهم.

</div>
