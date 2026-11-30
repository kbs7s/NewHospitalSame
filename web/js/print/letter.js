// A letter on A4 (letter_layout.dart, pdf_service.dart buildLetterDocument):
// the letterhead (or its image), number and date, to, subject, the body or
// the sick leave table, the closing, copies, the signature with the stamp
// and the QR check code, the writer, the slogan or footer image.
import { h } from '../ui.js';
import { stringsFor } from '../i18n.js';
import { state, logoUrl } from '../state.js';
import { printFlow, page, PAPER } from './engine.js';
import { CLOSING, isTable, sickLeaveTable, printedDate, letterSettings, lineHeight, fontFamily } from '../letters.js';
import { qrSvg } from '../qr.js';

const img = (mime, b64) => (b64 ? `data:${mime || 'image/png'};base64,${b64}` : null);

/** LetterLayout.of */
export function letterLayout(l, raw, { preprinted = false, fontSize, lineSpacing, qr } = {}) {
  const st = letterSettings(raw);
  const ar = (l.language || 'ar') === 'ar';
  const tr = stringsFor(ar);
  const hospital = (ar ? state.branding.nameAr : state.branding.nameEn) || state.branding.nameEn || '';
  const d = printedDate(l);
  const fields = l.fields || {};
  const cc = String(fields.cc || '').split('\n').map((x) => x.trim()).filter(Boolean);
  const signature = l.signatoryName ? [l.signatoryTitle, l.signatoryName].filter(Boolean) : st.signatureLines.filter((x) => x.trim());
  const reference = l.replyTo?.number && !l.theirReference ? l.replyTo.number : l.theirReference;
  const draftWord = tr.draftWatermark;
  const cancelledWord = tr.cancelledWatermark;
  const watermark = l.status === 'cancelled' ? cancelledWord : l.status === 'draft' ? draftWord : null;
  const two = (n) => String(n).padStart(2, '0');
  const writer = (l.writerName || l.createdBy || '').trim();
  return {
    rtl: ar, preprinted, topMarginMm: preprinted ? st.plainTop : 8,
    fontSize: fontSize ?? st.fontSize, lineHeight: lineHeight(lineSpacing ?? st.lineSpacing), fontName: st.fontName,
    attachments: String(fields.att || '').trim() ? `${ar ? 'المرفقات :' : 'Enclosures:'} ${fields.att.trim()}` : null,
    stamp: img(st.stampImageMime, st.stampImageBase64),
    qrData: (qr ?? st.qrDefault) ? [st.org.trim() || hospital, `No:${l.number || ''}`, `Date:${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}`, `To:${l.correspondent || ''}`].join('|') : null,
    headerImage: img(st.headerImageMime, st.headerImageBase64),
    headRight: [st.topLine.trim() || null, st.org.trim() || hospital, st.dept.trim() || null].filter(Boolean),
    logo: img(st.logoImageMime, st.logoImageBase64) || logoUrl(),
    contact: st.contact.split('\n').map((x) => x.trim()).filter(Boolean),
    numberLabel: ar ? 'العدد :' : 'No.:', number: l.number || draftWord || '',
    dateLabel: ar ? 'التاريخ :' : 'Date:', date: `${d.getDate()}/${d.getMonth() + 1}/${d.getFullYear()}`,
    toLine: `${ar ? 'إلى /' : 'To:'} ${l.correspondent || ''}`,
    subjectLine: `${ar ? 'م /' : 'Subject:'} ${l.subject || ''}`,
    reference: (l.letterType || 'free') === 'free' && reference ? (ar ? `كتابكم المرقم ( ${reference} ) .` : `Your letter ${reference}.`) : null,
    body: l.body || '',
    table: isTable(l.letterType) ? sickLeaveTable(l.patientName, fields, l.body || '') : null,
    closing: st.closing.trim() || CLOSING,
    signature,
    ccTitle: ar ? 'نسخة منه إلى :' : 'Copies to:',
    cc: cc.length ? [...cc.map((c) => `• ${c}`), ar ? '• الأرشيف .' : '• Archive.'] : [],
    writer: st.printWriter && writer ? writer : null,
    footerImage: img(st.footerImageMime, st.footerImageBase64),
    slogan: st.slogan.trim(),
    watermark, cancelled: l.status === 'cancelled',
    cancelNote: l.status === 'cancelled' && l.cancelReason ? `${cancelledWord}: ${l.cancelReason}` : null,
  };
}

function parts(lay) {
  const size = lay.fontSize;
  const font = `'${fontFamily(lay.fontName)}', 'Noto Sans Arabic', serif`;
  const t = (text, style = {}) => h('div', { dir: 'auto', style: { unicodeBidi: 'plaintext', textAlign: lay.rtl ? 'right' : 'left', ...style } }, text);
  const bold = { fontWeight: 700 };
  const table = lay.table;
  const gap = table ? 0.6 : 1;
  const small = { fontSize: `${size * 0.95}pt` };
  const letterhead = lay.preprinted ? null : lay.headerImage ? h('img', { src: lay.headerImage, alt: '', style: { width: '100%', display: 'block' } })
    : h('div', { style: { display: 'flex', alignItems: 'center', paddingBottom: '6pt', borderBottom: '1.5pt solid #000' } },
      h('div', { style: { flex: 1 } }, lay.headRight.map((x, i) => t(x, { ...small, fontWeight: i === lay.headRight.length - 1 && lay.headRight.length > 2 ? 400 : 700 }))),
      h('div', { style: { width: '40mm', height: '28mm', display: 'flex', alignItems: 'center', justifyContent: 'center' } }, lay.logo ? h('img', { src: lay.logo, alt: '', style: { maxWidth: '100%', maxHeight: '100%', objectFit: 'contain' } }) : null),
      h('div', { style: { flex: 1 } }, lay.contact.map((x) => t(x, { ...small, textAlign: lay.rtl ? 'left' : 'right' }))));
  const labelled = (a, b) => h('div', { style: { display: 'flex', gap: '6pt', ...bold } }, h('span', a), h('span', { dir: 'ltr' }, b));
  const cellSize = table ? size * 0.9 : size;
  const content = h('div', { style: { fontFamily: font, fontSize: `${size}pt`, lineHeight: lay.lineHeight, color: '#000' } },
    letterhead,
    h('div', { style: { height: '6pt' } }),
    h('div', { style: { display: 'flex', justifyContent: 'flex-end' } }, h('div', { style: { width: '55mm' } },
      labelled(lay.numberLabel, lay.number), labelled(lay.dateLabel, lay.date), lay.attachments ? t(lay.attachments, { ...bold, fontSize: `${size * 0.88}pt` }) : null)),
    h('div', { style: { height: `${5 * gap}mm` } }),
    t(lay.toLine, bold),
    h('div', { style: { height: `${5 * gap}mm` } }),
    h('div', { dir: 'auto', style: { textAlign: 'center', ...bold, textDecoration: 'underline' } }, lay.subjectLine),
    h('div', { style: { height: `${3 * gap}mm` } }),
    lay.reference ? t(lay.reference) : null,
    table ? [
      t(table.greeting), h('div', { style: { height: '2mm' } }), t(table.intro), h('div', { style: { height: '3mm' } }),
      h('table', { style: { width: '100%', borderCollapse: 'collapse', fontSize: `${cellSize}pt`, lineHeight: lay.lineHeight - 0.05 } },
        [...table.rows, ['إجازة مرضية', table.leaveRow]].map(([k, v]) => h('tr',
          h('td', { style: { width: '46mm', background: '#EEEEEE', border: '0.8pt solid #000', padding: '0 6pt', fontWeight: 700, verticalAlign: 'top' } }, `${k} :`),
          h('td', { style: { border: '0.8pt solid #000', padding: '0 6pt' } }, String(v).split('\n').map((line) => t(line || ' ')))))),
    ] : String(lay.body).split('\n').map((p) => t(p.trimEnd() || ' ', { textAlign: 'justify', marginBottom: '2pt' })),
    h('div', { style: { height: `${6 * gap}mm` } }),
    h('div', { dir: 'auto', style: { textAlign: 'center', ...bold } }, lay.closing),
    lay.cancelNote ? t(lay.cancelNote, { color: 'red', marginTop: '4pt' }) : null,
    lay.cc.length ? [h('div', { style: { height: '8mm' } }), t(lay.ccTitle, { ...bold, fontSize: `${size * 0.8}pt` }), lay.cc.map((c) => t(c, { fontSize: `${size * 0.8}pt` }))] : null);
  const sign = lay.signature.length || lay.qrData ? h('div', { style: { display: 'flex', alignItems: 'flex-end', paddingTop: '4mm', fontFamily: font, fontSize: `${size}pt`, breakInside: 'avoid' } },
    lay.qrData ? h('div', { style: { textAlign: 'center' } }, Object.assign(h('div'), { innerHTML: qrSvg(lay.qrData, '20mm') }), h('div', { style: { fontSize: '7pt' } }, lay.rtl ? 'رمز التحقق' : 'Check code')) : null,
    h('div', { style: { flex: 1 } }),
    h('div', { style: { width: '70mm', textAlign: 'center' } }, lay.stamp ? h('img', { src: lay.stamp, alt: '', style: { height: '26mm', objectFit: 'contain' } }) : null, lay.signature.map((x) => h('div', { dir: 'auto', style: bold }, x)))) : null;
  const writer = lay.writer ? h('div', { style: { textAlign: lay.rtl ? 'left' : 'right', fontSize: `${size * 0.6}pt`, color: '#424242', fontFamily: font } }, lay.writer) : null;
  const foot = lay.preprinted ? null : lay.footerImage ? h('img', { src: lay.footerImage, alt: '', style: { width: '100%', display: 'block', marginTop: '4pt' } })
    : lay.slogan ? h('div', { style: { marginTop: '6pt', paddingTop: '2pt', borderTop: '0.8pt solid #000', textAlign: 'center', fontWeight: 700, fontSize: `${size * 0.8}pt`, fontFamily: font } }, lay.slogan) : null;
  const mark = lay.watermark ? h('div', { style: { position: 'absolute', inset: 0, display: 'flex', alignItems: 'center', justifyContent: 'center', pointerEvents: 'none', overflow: 'hidden' } },
    h('div', { style: { fontSize: '96pt', fontWeight: 700, color: lay.cancelled ? 'red' : 'grey', opacity: 0.15, transform: 'rotate(-34deg)', whiteSpace: 'nowrap', fontFamily: font } }, lay.watermark)) : null;
  return { content, sign, writer, foot, mark };
}

/** LetterPagePreview: the first page, as it prints. */
export function letterPreviewPage(l, settings, opts) {
  const lay = letterLayout(l, settings, opts);
  const p = parts(lay);
  return page({
    size: PAPER.a4, margin: 0, rtl: lay.rtl,
    children: h('div', { style: { padding: `${lay.topMarginMm}mm 16mm 8mm`, height: '100%', display: 'flex', flexDirection: 'column', position: 'relative' } },
      h('div', { style: { flex: 1, minHeight: 0, overflow: 'hidden' } }, p.content), p.sign, p.writer, p.foot, p.mark),
  });
}

export function printLetter(l, settings, opts) {
  const lay = letterLayout(l, settings, opts);
  const p = parts(lay);
  // The footer (slogan or image) sits at the foot of every page; the
  // signature follows the text on the last.
  const footer = p.foot ? h('div', { style: { position: 'fixed', left: 0, right: 0, bottom: 0 } }, p.foot) : null;
  printFlow([p.content, p.sign, p.writer, footer, footer ? h('div', { style: { height: '14mm' } }) : null],
    { size: PAPER.a4, margin: `${lay.topMarginMm}mm 16mm 8mm`, title: l.number || 'draft', pageNumbers: false, rtl: lay.rtl, watermark: p.mark });
}
