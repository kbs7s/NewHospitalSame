// Sends this browser's unexpected errors to the server's Error log
// (Admin → Error log), so they are kept inside the hospital. Only the
// error text, the code location and the page name are sent: never the
// address's details, form contents or patient data.
import { api, APP_VERSION } from './api.js';

const MAX_PER_PAGE = 10;
let sent = 0;
const seen = new Set();

function screenName() {
  // "#patient/P123?x" → "patient": no IDs from the address.
  return (location.hash || '#home').slice(1).split(/[/?&]/)[0].slice(0, 60) || 'home';
}

function report(message, stack) {
  if (!api.token || sent >= MAX_PER_PAGE) return;
  const text = String(message || 'Error').slice(0, 500);
  const key = text + '|' + String(stack || '').slice(0, 200);
  if (seen.has(key)) return;
  seen.add(key);
  sent++;
  fetch(`${api.base}/api/errors/report`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${api.token}`, 'X-App-Version': APP_VERSION, 'X-App-Platform': 'web' },
    body: JSON.stringify({
      message: text,
      stack: String(stack || '').slice(0, 4000),
      screen: screenName(),
      appVersion: APP_VERSION,
      platform: `web · ${navigator.userAgent.slice(0, 70)}`,
    }),
    keepalive: true,
  }).catch(() => { /* the log is best effort */ });
}

export function startErrorReports() {
  window.addEventListener('error', (e) => {
    // A missing image or script also fires "error" without a message.
    if (!e.message) return;
    report(e.message, e.error && e.error.stack ? e.error.stack : `${e.filename || ''}:${e.lineno || 0}:${e.colno || 0}`);
  });
  window.addEventListener('unhandledrejection', (e) => {
    const r = e.reason;
    // Server answers (with a status) are shown to the user already.
    if (r && typeof r === 'object' && 'status' in r) return;
    report(r && r.message ? r.message : String(r), r && r.stack);
  });
}
