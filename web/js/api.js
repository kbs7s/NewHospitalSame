// The hospital server's API, the same calls the app makes
// (app/lib/services/api_service.dart).
import { store } from './store.js';
import { errorText, isArabic } from './i18n.js';

export const APP_VERSION = '1.28.0';
const TIMEOUT = 15000;

export class ApiError extends Error {
  constructor(status, message, code, params) {
    super(message);
    this.status = status;
    this.code = code;
    this.params = params;
  }
}

/** A money change by anyone but Admin waits for Admin's approval (HTTP 202). */
export class ApprovalPending extends Error {
  constructor(change) {
    super('approval_pending');
    this.change = change;
  }
}

let onSignedOut = () => {};
export function setSignedOutHandler(fn) { onSignedOut = fn; }

// "View as this role": a read-only session opened in its own tab (?preview=token),
// never kept in this browser's settings. The token is moved out of the address
// (so it is not left in the browser history) into this tab's session storage,
// where a reload of the tab still finds it.
const previewToken = (() => {
  const params = new URLSearchParams(location.search);
  let t = params.get('preview');
  try {
    if (t) sessionStorage.setItem('pf.preview_token', t);
    else t = sessionStorage.getItem('pf.preview_token');
  } catch { /* storage blocked: this visit only */ }
  if (params.has('preview')) {
    params.delete('preview');
    const q = params.toString();
    history.replaceState(null, '', location.pathname + (q ? `?${q}` : '') + location.hash);
  }
  return t;
})();
const keep = (v) => {
  if (!previewToken) store.set('auth_token', v);
  else if (v == null) try { sessionStorage.removeItem('pf.preview_token'); } catch { /* ignore */ }
};

export const api = {
  /** The page's own address: the server hands out this program. */
  base: store.get('server_url') || location.origin,
  token: previewToken || store.get('auth_token'),
  preview: !!previewToken,

  setServer(url) {
    let u = url.trim();
    if (!/^https?:\/\//.test(u)) u = 'http://' + u;
    u = u.replace(/\/+$/, '');
    this.base = u;
    store.set('server_url', u === location.origin ? null : u);
  },

  async request(method, path, { body, query, background, raw } = {}) {
    const url = new URL(this.base + path);
    if (query) for (const [k, v] of Object.entries(query)) if (v != null && v !== '') url.searchParams.set(k, v);
    const headers = { 'X-App-Version': APP_VERSION, 'X-App-Platform': 'web' };
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    if (this.token) headers.Authorization = `Bearer ${this.token}`;
    if (background) headers['X-Background-Refresh'] = '1';
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), TIMEOUT);
    let res;
    try {
      res = await fetch(url, { method, headers, body: body === undefined ? undefined : JSON.stringify(body), signal: ctrl.signal });
    } catch (e) {
      throw new ApiError(0, isArabic() ? 'تعذر الاتصال بالخادم' : 'Cannot reach the server', 'offline');
    } finally {
      clearTimeout(timer);
    }
    if (raw) return res;
    const text = await res.text();
    let data = null;
    try { data = text ? JSON.parse(text) : null; } catch { data = text; }
    if (res.status === 202 && data && data.approvalPending === true) throw new ApprovalPending(data.change);
    if (!res.ok) {
      const code = data && data.code;
      const msg = errorText(code, data && data.params, (data && data.error) || `HTTP ${res.status}`);
      if (res.status === 401 && path !== '/api/login') {
        this.token = null;
        keep(null);
        onSignedOut();
      }
      throw new ApiError(res.status, msg, code, data && data.params);
    }
    return { data, headers: res.headers };
  },

  async get(path, query, opts) { return (await this.request('GET', path, { query, ...opts })).data; },
  async post(path, body = {}, opts) { return (await this.request('POST', path, { body, ...opts })).data; },
  async put(path, body = {}, opts) { return (await this.request('PUT', path, { body, ...opts })).data; },
  async del(path, opts) { return (await this.request('DELETE', path, opts)).data; },

  /** One page of a paged list: {items, total, hasMore}. */
  async page(path, query, offset, limit, opts) {
    const r = await this.request('GET', path, { query: { ...query, offset, limit }, ...opts });
    const items = r.data || [];
    const total = parseInt(r.headers.get('x-total-count') || '', 10);
    return { items, total: isNaN(total) ? offset + items.length : total, hasMore: !isNaN(total) && r.headers.get('x-has-more') === '1' };
  },

  /** Every page of a paged list. */
  async all(path, query, opts) {
    let offset = 0;
    let out = [];
    for (;;) {
      const p = await this.page(path, query, offset, 500, opts);
      out = out.concat(p.items);
      if (!p.hasMore || p.items.length === 0) return out;
      offset += p.items.length;
    }
  },

  async login(username, password) {
    const data = await this.post('/api/login', { username, password });
    this.token = data.token;
    keep(data.token);
    return data.user;
  },

  async logout() {
    try { await this.post('/api/logout'); } catch { /* ignore */ }
    this.token = null;
    keep(null);
  },
};
