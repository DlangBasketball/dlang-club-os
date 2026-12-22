/**
 * Entity routing for plans (migration 20250420108900). Pure helpers; the
 * routed set of invoices comes from public.invoice_online_account
 * (onlineInvoiceIds in src/lib/payments/invoice-settings.ts).
 */
type PlanLike = {
  kind: "installments" | "recurring";
  rawStatus: "active" | "paused" | "completed" | "cancelled";
  invoiceId: string | null;
  instalments: { invoiceId: string | null; outstanding: number; status: string }[];
};

/** Invoices of a family's open plans (plan invoice + open instalment invoices). */
export function openPlanInvoiceIds(plans: readonly PlanLike[]): string[] {
  const ids = new Set<string>();
  for (const p of plans) {
    if (p.rawStatus !== "active" && p.rawStatus !== "paused") continue;
    if (p.invoiceId) ids.add(p.invoiceId);
    for (const i of p.instalments) {
      if (i.invoiceId && i.outstanding > 0 && i.status !== "cancelled" && i.status !== "skipped") ids.add(i.invoiceId);
    }
  }
  return Array.from(ids);
}

/** All invoices shown for a plan (instalment plan: its invoice; recurring: each period's invoice). */
export function planInvoiceIds(plans: readonly PlanLike[]): string[] {
  const ids = new Set<string>();
  for (const p of plans) {
    if (p.invoiceId) ids.add(p.invoiceId);
    for (const i of p.instalments) if (i.invoiceId) ids.add(i.invoiceId);
  }
  return Array.from(ids);
}

/** Card / TWINT for one plan: an instalment plan only when its invoice is routed online. */
export function planPaysOnline(plan: Pick<PlanLike, "kind" | "invoiceId">, online: ReadonlySet<string>): boolean {
  return plan.kind === "installments" ? !!plan.invoiceId && online.has(plan.invoiceId) : false;
}
