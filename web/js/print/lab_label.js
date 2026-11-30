// The lab's sample tube label (50 × 25 mm): the patient, the file number,
// the sample's barcode (Code 128) and its ID, the collection date. Printed
// on the label printer chosen in the browser's print window.
import { h } from '../ui.js';
import { page, printPages } from './engine.js';
import { code128Svg } from '../barcode.js';

export const LABEL_SIZE = [50, 25];

export function labLabelPage({ sampleId, patientName, pid, day, tests }) {
  const id = String(sampleId || '').trim();
  const bar = h('div', { style: { display: 'flex', justifyContent: 'center', margin: '0.6mm 0 0.2mm' } });
  bar.innerHTML = code128Svg(id, { height: 8.5, module: 0.19 }); // built from the ID's characters only
  const line = (text, style) => h('div', { style: { whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis', ...style } }, text);
  return page({
    size: LABEL_SIZE, margin: 1.5, rtl: false, font: 'Noto Sans Arabic',
    children: [
      h('div', { style: { display: 'flex', gap: '2mm', alignItems: 'baseline', fontSize: '7.4pt', fontWeight: 700 } },
        h('span', { dir: 'auto', style: { flex: 1, minWidth: 0, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' } }, patientName || ''),
        pid ? h('span', { style: { flex: 'none' } }, pid) : null),
      bar,
      line(id, { textAlign: 'center', fontSize: '7pt', fontWeight: 700, letterSpacing: '0.3pt' }),
      line([day, tests].filter(Boolean).join('  ·  '), { textAlign: 'center', fontSize: '5.6pt', color: '#334155' }),
    ],
  });
}

export function printLabLabel(args, copies = 1) {
  const n = Math.max(1, Math.min(10, copies | 0));
  printPages(Array.from({ length: n }, () => labLabelPage(args)), { size: LABEL_SIZE, title: `label-${args.sampleId || ''}` });
}
