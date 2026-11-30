// CSV files for Excel (app/lib/services/csv_export_service.dart): UTF-8 with a
// byte-order mark so Arabic opens correctly; the browser saves it in Downloads.
const esc = (v) => {
  const t = v == null ? '' : String(v);
  return /[",\n]/.test(t) ? `"${t.replace(/"/g, '""')}"` : t;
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
