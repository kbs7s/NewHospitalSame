// Code 128 (set B) barcodes as SVG, for the lab's sample labels. Set B
// covers printable ASCII (space to ~), which is what sample IDs use; any
// other character is left out. Readable by any ordinary barcode scanner.

// Bar/space widths of each symbol 0–106 (106 = stop, which has a 7th element).
const PATTERNS = [
  '212222', '222122', '222221', '121223', '121322', '131222', '122213', '122312', '132212', '221213',
  '221312', '231212', '112232', '122132', '122231', '113222', '123122', '123221', '223211', '221132',
  '221231', '213212', '223112', '312131', '311222', '321122', '321221', '312212', '322112', '322211',
  '212123', '212321', '232121', '111323', '131123', '131321', '112313', '132113', '132311', '211313',
  '231113', '231311', '112133', '112331', '132131', '113123', '113321', '133121', '313121', '211331',
  '231131', '213113', '213311', '213131', '311123', '311321', '331121', '312113', '312311', '332111',
  '314111', '221411', '431111', '111224', '111422', '121124', '121421', '141122', '141221', '112214',
  '112412', '122114', '122411', '142112', '142211', '241211', '221114', '413111', '241112', '134111',
  '111242', '121142', '121241', '114212', '124112', '124211', '411212', '421112', '421211', '212141',
  '214121', '412121', '111143', '111341', '131141', '114113', '114311', '411113', '411311', '113141',
  '114131', '311141', '411131', '211412', '211214', '211232', '2331112',
];
const START_B = 104;
const STOP = 106;

/** The symbol values of `text` in set B, with start, checksum and stop. */
export function code128Values(text) {
  const data = [...String(text)].map((c) => c.charCodeAt(0) - 32).filter((v) => v >= 0 && v <= 94);
  let sum = START_B;
  data.forEach((v, i) => { sum += v * (i + 1); });
  return [START_B, ...data, sum % 103, STOP];
}

/** Module widths (bar, space, bar, …) for `text`, quiet zones not included. */
export function code128Widths(text) {
  return code128Values(text).flatMap((v) => [...PATTERNS[v]].map(Number));
}

/** An SVG string: `height` and `module` (one narrow bar) in the given CSS unit. */
export function code128Svg(text, { height = 10, module = 0.25, unit = 'mm', quiet = 10 } = {}) {
  const widths = code128Widths(text);
  const total = widths.reduce((a, b) => a + b, 0) + quiet * 2;
  let x = quiet;
  let bars = '';
  widths.forEach((w, i) => {
    if (i % 2 === 0) bars += `M${x},0h${w}v${height / module}h-${w}z`;
    x += w;
  });
  const vbH = height / module;
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${total} ${vbH}" width="${total * module}${unit}" height="${height}${unit}" shape-rendering="crispEdges" preserveAspectRatio="none"><rect width="${total}" height="${vbH}" fill="#fff"/><path d="${bars}" fill="#000"/></svg>`;
}
