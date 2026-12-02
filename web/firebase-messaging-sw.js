// 1.31.0: shows Firebase push alerts while PatientFlow is closed.
// The Firebase SDK is served by the hospital server itself (vendor/).
// The page passes the public Firebase web config in the address
// (?c=...); it holds no secret. Alerts carry only a generic title
// ("New lab result") — never a patient's name or details.
importScripts('/vendor/firebase-13.3.0/firebase-app-compat.js', '/vendor/firebase-13.3.0/firebase-messaging-compat.js');

let config = null;
try { config = JSON.parse(new URL(self.location.href).searchParams.get('c') || 'null'); } catch (e) { config = null; }
if (config && config.apiKey && config.projectId && config.messagingSenderId && config.appId) {
  firebase.initializeApp({ apiKey: config.apiKey, projectId: config.projectId, messagingSenderId: config.messagingSenderId, appId: config.appId });
  // Messages with a "notification" part are shown by the SDK itself.
  firebase.messaging();
}

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil((async () => {
    const all = await clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of all) { if ('focus' in c) return c.focus(); }
    return clients.openWindow('/');
  })());
});
