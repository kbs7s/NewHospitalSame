// 1.31.0: alerts on this device through Firebase Cloud Messaging.
// Works in Chrome/Edge/Firefox on a secure page (HTTPS, or localhost);
// on a plain-HTTP LAN address the browser does not allow it, and the page
// says so. The device token is sent to our own server only.
import { api } from './api.js';
import { isArabic } from './i18n.js';
import { store } from './store.js';

const VENDOR = '/vendor/firebase-13.3.0/';
let sdk = null;

function load(src) {
  return new Promise((resolve, reject) => {
    const s = document.createElement('script');
    s.src = src;
    s.onload = resolve;
    s.onerror = () => reject(new Error(`Could not load ${src}`));
    document.head.append(s);
  });
}

async function firebaseSdk() {
  if (!sdk) sdk = (async () => { await load(VENDOR + 'firebase-app-compat.js'); await load(VENDOR + 'firebase-messaging-compat.js'); return window.firebase; })();
  return sdk;
}

/** Why push can't work here, or null if it can. */
export function pushBlocker() {
  if (!window.isSecureContext) return isArabic() ? 'تحتاج التنبيهات اتصالاً آمناً (HTTPS). اطلب من المدير تفعيل HTTPS على الخادم.' : 'Alerts need a secure (HTTPS) connection. Ask the Admin to turn on HTTPS on the server.';
  if (!('serviceWorker' in navigator) || !('Notification' in window) || !('PushManager' in window)) return isArabic() ? 'هذا المتصفح لا يدعم التنبيهات.' : 'This browser does not support alerts.';
  return null;
}

export const pushOnHere = () => !!store.get('push_token') && typeof Notification !== 'undefined' && Notification.permission === 'granted';

/** Asks permission, gets the device token and registers it with our server. */
export async function enablePush() {
  const block = pushBlocker();
  if (block) throw new Error(block);
  const cfg = await api.get('/api/push/config');
  if (!cfg.enabled) throw new Error(isArabic() ? 'التنبيهات غير مفعّلة على الخادم.' : 'Alerts are not set up on the server.');
  const perm = await Notification.requestPermission();
  if (perm !== 'granted') throw new Error(isArabic() ? 'لم يُسمح بالتنبيهات في المتصفح.' : 'The browser did not allow alerts.');
  const pub = { apiKey: cfg.apiKey, projectId: cfg.projectId, messagingSenderId: cfg.messagingSenderId, appId: cfg.appId };
  const reg = await navigator.serviceWorker.register(`/firebase-messaging-sw.js?c=${encodeURIComponent(JSON.stringify(pub))}`, { scope: '/' });
  const firebase = await firebaseSdk();
  const app = firebase.apps.length ? firebase.app() : firebase.initializeApp(pub);
  const token = await app.messaging().getToken({ vapidKey: cfg.vapidKey, serviceWorkerRegistration: reg });
  if (!token) throw new Error(isArabic() ? 'تعذر الحصول على رمز الجهاز.' : 'Could not get a device token.');
  await api.post('/api/push/register', { token, platform: 'web', lang: isArabic() ? 'ar' : 'en' });
  store.set('push_token', token);
  return token;
}

export async function disablePush() {
  const token = store.get('push_token');
  if (token) {
    try { await api.post('/api/push/unregister', { token }); } catch { /* signed out: the server drops it later */ }
    try { const firebase = await firebaseSdk(); if (firebase.apps.length) await firebase.app().messaging().deleteToken(); } catch { /* ignore */ }
  }
  store.set('push_token', null);
}
