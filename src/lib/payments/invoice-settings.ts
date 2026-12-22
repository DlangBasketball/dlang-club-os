import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { resolveInvoicePaymentSettings, type PaymentSettings } from "@/lib/swiss-payments";
import { getOrgPaymentProfile, type OrgPaymentProfile } from "./settings";
import { routeProfile } from "./entity-routing";

/**
 * The invoice's issuing-entity snapshot (taken at issue). Call only AFTER the
 * caller's own RLS-scoped read authorised the invoice (getInvoiceDetail);
 * the service-role read is scoped by id + org.
 */
export async function getInvoiceEntitySnapshot(invoiceId: string, orgId: string): Promise<unknown> {
  const { data } = await createAdminClient()
    .from("invoices").select("billing_entity_snapshot").eq("id", invoiceId).eq("org_id", orgId).maybeSingle();
  return (data as { billing_entity_snapshot?: unknown } | null)?.billing_entity_snapshot ?? null;
}

/** Payer-facing creditor settings of one invoice (entity applied, placeholders removed). */
export async function invoicePaymentSettings(invoiceId: string, orgId: string, club: PaymentSettings): Promise<PaymentSettings> {
  return resolveInvoicePaymentSettings(club, await getInvoiceEntitySnapshot(invoiceId, orgId));
}

/**
 * Connected account that may charge this invoice (card / TWINT), or null when
 * the invoice is paid by bank transfer / QR-bill only. Service role; scoped
 * by invoice id AND org (public.invoice_online_account).
 */
export async function invoiceOnlineAccount(invoiceId: string, orgId: string): Promise<string | null> {
  const { data, error } = await createAdminClient().rpc("invoice_online_account", { p_invoice: invoiceId, p_org: orgId });
  if (error) return null; // fail closed: no online payment
  return typeof data === "string" && data ? data : null;
}

/** The org's payment profile routed for one invoice (see routeProfile). */
export async function getInvoicePaymentProfile(orgId: string, invoiceId: string): Promise<OrgPaymentProfile> {
  const [profile, account] = await Promise.all([getOrgPaymentProfile(orgId), invoiceOnlineAccount(invoiceId, orgId)]);
  return routeProfile(profile, account);
}

/**
 * Of these invoices (all of `orgId`), the ones routed to the org's connected
 * account. Call only after the caller's own RLS-scoped read authorised them.
 * At most `limit` distinct invoices are looked up; the rest count as bank-only
 * (fail closed).
 */
export async function onlineInvoiceIds(orgId: string, invoiceIds: readonly (string | null | undefined)[], accountId: string | null, limit = 60): Promise<Set<string>> {
  const out = new Set<string>();
  if (!accountId) return out;
  const ids = Array.from(new Set(invoiceIds.filter((x): x is string => !!x))).slice(0, limit);
  const routes = await Promise.all(ids.map(async (id) => [id, await invoiceOnlineAccount(id, orgId)] as const));
  for (const [id, acct] of routes) if (acct && acct === accountId) out.add(id);
  return out;
}
