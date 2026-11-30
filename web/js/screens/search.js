// Search every patient by name, ID, phone or doctor (Ctrl+K)
// (app/lib/screens/patient_search_screen.dart).
import { api } from '../api.js';
import { s } from '../i18n.js';
import { h, icon, iconButton, button, emptyState, spinner } from '../ui.js';
import { patientCard, cardGrid } from '../patient_card.js';

export function render(el, ctx) {
  let results = { items: [], total: 0, hasMore: false };
  let loading = false;
  let error = null;
  let request = 0;
  let debounce;
  const input = h('input', { type: 'text', placeholder: s.searchHint, autofocus: true });
  const clearBtn = iconButton('close_rounded', { title: s.clear, onClick: () => { input.value = ''; changed(); input.focus(); } });
  const body = h('div.search-results');
  el.append(
    h('div.sheet-head', iconButton('arrow_back_rounded', { title: s.back || '', onClick: () => ctx.close() }),
      h('label.search-big', { style: { flex: 1 } }, icon('search_rounded'), input), clearBtn),
    h('div.search-page', body));

  const query = () => input.value.trim();

  async function search() {
    const q = query();
    const id = ++request;
    if (!q) { results = { items: [], total: 0, hasMore: false }; loading = false; error = null; return draw(); }
    loading = true;
    draw();
    try {
      const page = await api.page('/api/patients/search', { q, stay: 'all' }, 0, 50);
      if (id !== request) return;
      results = page;
      error = null;
    } catch (e) {
      if (id !== request) return;
      error = e.message;
    }
    loading = false;
    draw();
  }

  async function more() {
    const id = request;
    try {
      const next = await api.page('/api/patients/search', { q: query(), stay: 'all' }, results.items.length, 50);
      if (id === request) { results = { items: results.items.concat(next.items), total: next.total, hasMore: next.hasMore }; draw(); }
    } catch { /* the button stays for another try */ }
  }

  function changed() {
    clearBtn.hidden = !input.value;
    clearTimeout(debounce);
    debounce = setTimeout(search, 300);
  }
  input.addEventListener('input', changed);

  function draw() {
    const q = query();
    if (loading) return body.replaceChildren(spinner());
    if (error) return body.replaceChildren(h('div.empty', { style: { color: 'var(--surgery)' } }, error));
    if (!q) return body.replaceChildren(emptyState('manage_search_rounded', s.searchPrompt));
    if (!results.items.length) return body.replaceChildren(emptyState('search_off_rounded', s.noResultsFor(q)));
    body.replaceChildren(
      cardGrid(results.items.map((p) => patientCard(p, { onClick: () => ctx.openScreen('patient', { pid: p.pid }) }))),
      h('div.load-more-row',
        h('span.muted', { style: { fontSize: '12.5px' } }, s.showingOf(results.items.length, results.total)),
        results.hasMore ? button(s.loadMore, { kind: 'outlined', icon: 'expand_more_rounded', small: true, onClick: more }) : null));
  }

  clearBtn.hidden = true;
  draw();
  setTimeout(() => input.focus(), 0);
  const onKey = (e) => { if (e.key === 'Escape') ctx.close(); };
  document.addEventListener('keydown', onKey);
  return () => document.removeEventListener('keydown', onKey);
}
