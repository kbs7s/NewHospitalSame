// 1.33.0: the staff guide page (guide.html): print button and version.
document.getElementById('print').addEventListener('click', () => window.print());
fetch('/api/health').then((r) => r.json()).then((h) => { document.getElementById('ver').textContent = `الإصدار ${h.version}`; }).catch(() => {});
