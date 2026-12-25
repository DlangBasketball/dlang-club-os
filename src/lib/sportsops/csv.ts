export type CsvCell = string | number | boolean | null | undefined;

/** A plain decimal ("-12.50", "300"): never a formula, so it is not prefixed. */
const PLAIN_DECIMAL = /^-?\d+(\.\d+)?$/;

/**
 * RFC-4180 CSV. Neutralises spreadsheet formula injection (=, +, -, @, tab, CR)
 * with a leading quote, except plain decimals such as "-12.50" (negative
 * amounts stay numbers in a spreadsheet).
 */
export function toCsv(headers: string[], rows: CsvCell[][]): string {
  const esc = (v: CsvCell) => {
    let s = v == null ? "" : String(v);
    if (typeof v === "string" && /^[=+\-@\t\r]/.test(s) && !PLAIN_DECIMAL.test(s)) s = `'${s}`;
    return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  return [headers.map(esc).join(","), ...rows.map((r) => r.map(esc).join(","))].join("\r\n");
}
