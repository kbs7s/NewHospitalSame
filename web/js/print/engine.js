// Printing in the browser: the page (or pages) is laid out at its real
// paper size and handed to the browser's print window, where the printer
// (or "Save as PDF") is chosen — as the app's print dialog does.
import { h } from '../ui.js';
import { isArabic } from '../i18n.js';

/** Paper sizes in mm (the app's PdfPageFormat choices). */
export const PAPER = {
  a4: [210, 297],
  a4l: [297, 210],
  a5: [148, 210],
  a5l: [210, 148],
  slip: [150, 100], // the 150 × 100 mm slip (receipts, wristband-size labels)
  thermal80: [80, 200],
};

const fontFaces = () => {
  const base = new URL('../../assets/fonts/', import.meta.url).href;
  return `
@font-face { font-family: 'Noto Sans Arabic'; src: url('${base}NotoSansArabic-Regular.ttf'); font-weight: 400; }
@font-face { font-family: 'Noto Sans Arabic'; src: url('${base}NotoSansArabic-Bold.ttf'); font-weight: 700 900; }
@font-face { font-family: 'Amiri'; src: url('${base}Amiri-Regular.ttf'); font-weight: 400; }
@font-face { font-family: 'Amiri'; src: url('${base}Amiri-Bold.ttf'); font-weight: 700 900; }
@font-face { font-family: 'Cairo'; src: url('${base}Cairo-Regular.ttf'); font-weight: 400; }
@font-face { font-family: 'Cairo'; src: url('${base}Cairo-Bold.ttf'); font-weight: 700 900; }`;
};

/**
 * One printed page as an element: `size` [w, h] in mm, `margin` in mm,
 * children laid out top to bottom; `foot` sticks to the bottom.
 */
export function page({ size, margin = 12, children, foot, overlay, font = 'Noto Sans Arabic', rtl = isArabic() }) {
  const [w, hgt] = size;
  return h('div.print-page', {
    dir: rtl ? 'rtl' : 'ltr',
    dataset: { paper: `${w}x${hgt}` },
    style: {
      width: `${w}mm`, height: `${hgt}mm`, padding: `${margin}mm`, boxSizing: 'border-box', position: 'relative',
      display: 'flex', flexDirection: 'column', background: '#fff', color: '#0F172A', fontFamily: `'${font}', 'Noto Sans Arabic', sans-serif`, overflow: 'hidden',
    },
  },
  overlay || null,
  h('div', { style: { flex: 1, minHeight: 0, position: 'relative', overflow: 'hidden' } }, children),
  foot ? h('div', { style: { position: 'relative' } }, foot) : null);
}

/** Shows `pages` (elements made by page()) scaled to fit `width` px, for a live preview. */
export function previewOf(pageEl, widthPx) {
  // The frame is laid out left to right and as wide as the page, so the page
  // starts at its left edge and shrinks from there; in an Arabic (RTL) screen it
  // would otherwise hang off the left side and be cut off. The page keeps its
  // own direction (page() sets dir on it).
  const holder = h('div.print-preview', { dir: 'ltr' });
  const inner = h('div', { style: { transformOrigin: 'top left', width: 'max-content' } }, pageEl);
  holder.append(inner);
  const fit = () => {
    // offsetWidth/offsetHeight are the page's real size, not the scaled one
    // (getBoundingClientRect would give the size after the previous scale).
    const pw = pageEl.offsetWidth || 1;
    const avail = widthPx || holder.clientWidth || 400;
    const scale = Math.min(1, avail / pw);
    inner.style.transform = `scale(${scale})`;
    holder.style.height = `${pageEl.offsetHeight * scale}px`;
  };
  new ResizeObserver(fit).observe(holder);
  requestAnimationFrame(fit);
  return holder;
}

/**
 * A flowing document (the PDFs' MultiPage): the content runs onto as many
 * pages as it needs, with `margin` mm round each page, the page number at
 * the foot when `pageNumbers`, and an optional watermark on every page.
 */
export function printFlow(children, { size, margin = 10, title = 'print', pageNumbers = true, watermark, rtl = isArabic() } = {}) {
  const body = h('div', { dir: rtl ? 'rtl' : 'ltr', style: { fontFamily: "'Noto Sans Arabic', sans-serif", color: '#0F172A' } },
    watermark ? h('div', { style: { position: 'fixed', inset: 0, pointerEvents: 'none' } }, watermark) : null,
    h('div', { style: { position: 'relative' } }, children));
  const numbers = pageNumbers
    ? `@bottom-center { content: ${rtl ? '"صفحة " counter(page) " من " counter(pages)' : '"Page " counter(page) " of " counter(pages)'}; font-family: 'Noto Sans Arabic', sans-serif; font-size: 7pt; color: #64748B; }`
    : '';
  printPages(body, { size, title, pageCss: `margin: ${typeof margin === 'number' ? margin + 'mm' : margin}; ${numbers}` });
}

/** Prints the pages at `size` (mm) in a hidden frame. */
export function printPages(pages, { size, title = 'print', pageCss = 'margin: 0;' } = {}) {
  const [w, hgt] = size;
  const safeTitle = String(title).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
  const frame = document.createElement('iframe');
  Object.assign(frame.style, { position: 'fixed', right: '0', bottom: '0', width: '0', height: '0', border: '0', visibility: 'hidden' });
  document.body.append(frame);
  const doc = frame.contentDocument;
  doc.open();
  doc.write(`<!DOCTYPE html><html lang="${isArabic() ? 'ar' : 'en'}"><head><meta charset="utf-8"><title>${safeTitle}</title><style>
${fontFaces()}
@page { size: ${w}mm ${hgt}mm; ${pageCss} }
html, body { margin: 0; padding: 0; background: #fff; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
.print-page { page-break-after: always; break-after: page; }
.print-page:last-child { page-break-after: auto; break-after: auto; }
* { box-sizing: border-box; }
</style></head><body></body></html>`);
  doc.close();
  // Pages of another paper (the Rx and its 150 × 100 invoice in one print)
  // each get a named @page of their own size.
  const named = new Map();
  for (const p of [].concat(pages)) {
    const node = doc.importNode(p, true);
    const paper = p.dataset && p.dataset.paper;
    if (paper && paper !== `${w}x${hgt}`) {
      if (!named.has(paper)) named.set(paper, `paper${named.size + 1}`);
      node.style.page = named.get(paper);
    }
    doc.body.append(node);
  }
  if (named.size) {
    const css = doc.createElement('style');
    css.textContent = [...named].map(([paper, name]) => { const [pw, ph] = paper.split('x'); return `@page ${name} { size: ${pw}mm ${ph}mm; margin: 0; }`; }).join(' ');
    doc.head.append(css);
  }
  const go = () => {
    frame.contentWindow.focus();
    frame.contentWindow.print();
    setTimeout(() => frame.remove(), 60000);
  };
  // Wait for the fonts and images inside the frame before printing.
  const ready = doc.fonts ? doc.fonts.ready : Promise.resolve();
  const imgs = [...doc.images].map((img) => (img.complete ? null : new Promise((r) => { img.onload = img.onerror = r; }))).filter(Boolean);
  Promise.all([ready, ...imgs]).then(() => setTimeout(go, 50));
}
