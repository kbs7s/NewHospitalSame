// 1.33.0: /secure.html — shows the hospital certificate's fingerprint and
// the secure address of this server. Plain script (no modules), CSP-safe.
(async function () {
  const status = document.getElementById('status');
  const fp = document.getElementById('fp');
  const go = document.getElementById('go');
  try {
    const r = await fetch('/api/tls', { cache: 'no-store' });
    const t = await r.json();
    if (!t.https) {
      status.innerHTML = '';
      status.append('HTTPS غير مفعّل على هذا الخادم. / HTTPS is off on this server.');
      return;
    }
    fp.textContent = t.caFingerprint;
    const url = `https://${location.hostname}:${t.port}/`;
    go.href = url;
    go.textContent = `فتح / Open ${url}`;
    status.textContent = '';
    const b = document.createElement('span');
    if (location.protocol === 'https:') {
      b.className = 'ok';
      b.textContent = 'هذا الاتصال آمن ✔ / This connection is secure ✔';
    } else {
      b.className = 'warn';
      b.textContent = 'هذا الاتصال غير آمن (http). اتبع الخطوات أدناه. / This connection is not secure (http). Follow the steps below.';
    }
    status.append(b);
  } catch (e) {
    // 1.37.0: e.g. the copy on Firebase Hosting, which has no server
    // behind it: the certificate comes from the hospital server itself.
    status.textContent = 'تعذر الاتصال بالخادم. افتح هذه الصفحة من عنوان خادم المستشفى، مثل http://192.168.1.10:8080/secure.html'
      + ' / Cannot reach the server. Open this page from the hospital server\'s address, e.g. http://192.168.1.10:8080/secure.html';
  }
})();
