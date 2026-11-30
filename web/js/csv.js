// CSV files for Excel (app/lib/services/csv_export_service.dart): UTF-8 with a
// byte-order mark so Arabic opens correctly; the browser saves it in Downloads.
// A text cell starting with = + - @ (or a tab / carriage return) would run as
// a formula when the file is opened in Excel (for example a patient name
// typed as =HYPERLINK(...)): such text gets a leading ' so it stays text.
// Numbers (amounts, negative balances) are written as they are.
const esc = (v) => {
  let t = v == null ? '' : String(v);
  // (+ or - followed only by digits, such as +9647701234567 or -5,000, is a number, not a formula.)
  if (typeof v !== 'number' && /^[=+\-@\t\r]/.test(t) && !/^[+-][\d.,\s]+$/.test(t)) t = `'${t}`;
  return /[",\r\n]/.test(t) ? `"${t.replace(/"/g, '""')}"` : t;
};

export function downloadCsv(name, headers, rows) {
  const text = '﻿' + [headers, ...rows].map((r) => r.map(esc).join(',')).join('\n') + '\n';
  const url = URL.createObjectURL(new Blob([text], { type: 'text/csv;charset=utf-8' }));
  const a = document.createElement('a');
  a.href = url;
  a.download = `${name}.csv`;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 2000);
}
