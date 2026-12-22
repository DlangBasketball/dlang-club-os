import type { CsvCell } from "@/lib/sportsops/csv";

/**
 * Finance per legal entity (PAY-19). Rows come from
 * public.finance_entity_report(p_from, p_to) (migration 20250420108500),
 * which checks admin / finance of the caller's org. Pure helpers here.
 */
export type EntityReportRow = {
  entityId: string | null;
  entityName: string;
  acceptsOnline: boolean;
  currency: string;
  invoiceCount: number;
  invoiced: number;
  adjusted: number;
  collected: number;
  refunded: number;
  open: number;
};

type RawRow = {
  billing_entity_id: string | null; entity_name: string | null; accepts_online_payments: boolean | null; currency: string | null;
  invoice_count: number | string | null; invoiced: number | string | null; adjusted: number | string | null;
  collected: number | string | null; refunded: number | string | null; open: number | string | null;
};

const n = (v: unknown) => {
  const x = Number(v ?? 0);
  return Number.isFinite(x) ? x : 0;
};

export function toEntityRows(raw: RawRow[] | null | undefined): EntityReportRow[] {
  return (raw ?? []).map((r) => ({
    entityId: r.billing_entity_id,
    entityName: r.entity_name ?? "",
    acceptsOnline: Boolean(r.accepts_online_payments),
    currency: (r.currency ?? "").toUpperCase(),
    invoiceCount: n(r.invoice_count),
    invoiced: n(r.invoiced),
    adjusted: n(r.adjusted),
    collected: n(r.collected),
    refunded: n(r.refunded),
    open: n(r.open),
  }));
}

/** Per-currency totals of all entities (they must equal the club total). Integer minor units internally. */
export function entityTotals(rows: EntityReportRow[]): Omit<EntityReportRow, "entityId" | "entityName" | "acceptsOnline">[] {
  const by = new Map<string, { invoiceCount: number; c: Record<"invoiced" | "adjusted" | "collected" | "refunded" | "open", number> }>();
  for (const r of rows) {
    const cur = by.get(r.currency) ?? { invoiceCount: 0, c: { invoiced: 0, adjusted: 0, collected: 0, refunded: 0, open: 0 } };
    cur.invoiceCount += r.invoiceCount;
    for (const k of ["invoiced", "adjusted", "collected", "refunded", "open"] as const) cur.c[k] += Math.round(r[k] * 100);
    by.set(r.currency, cur);
  }
  return Array.from(by.entries()).sort(([a], [b]) => a.localeCompare(b)).map(([currency, v]) => ({
    currency, invoiceCount: v.invoiceCount,
    invoiced: v.c.invoiced / 100, adjusted: v.c.adjusted / 100, collected: v.c.collected / 100, refunded: v.c.refunded / 100, open: v.c.open / 100,
  }));
}

/** Error codes raised by public.finance_entity_report; anything else is "generic". */
export type EntityReportErrorCode = "NOT_AUTHORIZED" | "INVALID_RANGE" | "generic";

export function entityReportErrorCode(message: string | null | undefined): EntityReportErrorCode {
  const m = message ?? "";
  if (/\bNOT_AUTHORIZED\b/.test(m)) return "NOT_AUTHORIZED";
  if (/\bINVALID_RANGE\b/.test(m)) return "INVALID_RANGE";
  return "generic";
}

export type EntityCsvLabels = {
  entity: string; online: string; currency: string; invoices: string; invoiced: string; adjusted: string;
  collected: string; refunded: string; open: string; from: string; to: string; yes: string; no: string; unassigned: string;
};

/** CSV: one row per entity and currency, amounts as plain decimals (machine-readable). */
export function entityCsv(rows: EntityReportRow[], range: { from: string; to: string }, l: EntityCsvLabels): { headers: string[]; rows: CsvCell[][] } {
  const dec = (x: number) => x.toFixed(2);
  return {
    headers: [l.from, l.to, l.entity, l.online, l.currency, l.invoices, l.invoiced, l.adjusted, l.collected, l.refunded, l.open],
    rows: rows.map((r) => [range.from, range.to, r.entityName || l.unassigned, r.acceptsOnline ? l.yes : l.no, r.currency, r.invoiceCount,
      dec(r.invoiced), dec(r.adjusted), dec(r.collected), dec(r.refunded), dec(r.open)]),
  };
}
