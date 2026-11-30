// This browser's own settings (language, theme, the sign-in token, the
// server address), as the app keeps them in its shared preferences.
const PREFIX = 'pf.';

export const store = {
  get(key) {
    try { return localStorage.getItem(PREFIX + key); } catch { return null; }
  },
  set(key, value) {
    try {
      if (value == null) localStorage.removeItem(PREFIX + key);
      else localStorage.setItem(PREFIX + key, String(value));
    } catch { /* private window: kept for this visit only */ }
  },
};
