// The patients in hospital, kept in step with the server every 10 seconds
// (app/lib/providers/patient_provider.dart: GET /api/patients/sync).
import { api } from './api.js';

const store = { active: [], cursor: null, loaded: false, listeners: new Set(), timer: null };

export const activePatients = () => store.active;
export const surgeryPatients = () => store.active.filter((p) => p.inSurgery && !p.discharged);
export const patientsLoaded = () => store.loaded;

export async function refreshPatients(background = false) {
  const sync = await api.get('/api/patients/sync', store.cursor != null ? { since: store.cursor } : null, { background });
  const byPid = sync.full ? new Map() : new Map(store.active.map((p) => [p.pid, p]));
  for (const pid of sync.removed || []) byPid.delete(pid);
  for (const p of sync.patients || []) {
    if (p.discharged) byPid.delete(p.pid); else byPid.set(p.pid, p);
  }
  const changed = sync.full || (sync.patients || []).length || (sync.removed || []).length;
  store.active = [...byPid.values()];
  store.cursor = sync.cursor;
  store.loaded = true;
  if (changed) store.listeners.forEach((fn) => fn());
  return changed;
}

/** Calls fn now and whenever the list changes; returns the way to stop. */
export function watchPatients(fn) {
  store.listeners.add(fn);
  if (!store.timer) {
    refreshPatients().catch(() => {});
    store.timer = setInterval(() => { if (!document.hidden) refreshPatients(true).catch(() => {}); }, 10000);
  }
  fn();
  return () => {
    store.listeners.delete(fn);
    if (!store.listeners.size) { clearInterval(store.timer); store.timer = null; }
  };
}

/** After this device changed a patient: show it now. */
export const patientsChanged = () => refreshPatients().catch(() => {});

export function resetPatients() {
  store.active = [];
  store.cursor = null;
  store.loaded = false;
}
