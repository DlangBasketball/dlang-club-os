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
