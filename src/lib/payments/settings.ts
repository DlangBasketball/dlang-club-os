import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { getPaymentSettings } from "@/lib/data/payment-settings";
import { isPlaceholderText, isPlaceholderTwint, isQrIban, isUsableIban, type PaymentSettings as SwissPaymentSettings } from "@/lib/swiss-payments";
import { platformFallbackAllowed } from "./connect-policy";
import { normalizeCurrency } from "./currency";
import {
  availableMethods,
  defaultEnabledMethods,
  regionForCountry,
  type AvailableMethod,
  type PaymentRegion,
} from "./methods";
import { defaultTaxProfile } from "./tax";

/** Shape of organizations.payment_settings (snake_case, as stored). */
export type StoredPaymentSettings = {
  enabled_methods?: string[];
  creditor?: { name?: string; street?: string; building?: string; zip?: string; city?: string; country?: string };
  iban?: string;
  qr_iban?: string;
  bic?: string;
  twint_number?: string;
  reference_type?: "QRR" | "SCOR" | "NON";
  reference_prefix?: string;
  sepa_enabled?: boolean;
  us_ach_enabled?: boolean;
  epc_qr_enabled?: boolean;
  plan_code?: string;
  tax?: { label?: string; rate?: number; inclusive?: boolean; registration_number?: string };
  stripe?: {
    account_id?: string;
    account_type?: "standard" | "express";
    charges_enabled?: boolean;
    payouts_enabled?: boolean;
    details_submitted?: boolean;
    updated_at?: string;
  };
};

export type OrgPaymentProfile = {
  orgId: string;
  name: string;
  country: string;
  region: PaymentRegion;
  currency: string;
  settings: StoredPaymentSettings;
  stripeAccountId: string | null;
  stripeReady: boolean;
  taxLabel: string;
  /** Legacy Swiss QR-bill settings (creditor, IBAN/QR-IBAN, reference type). */
  swiss: SwissPaymentSettings;
  /**
   * Set by routeProfile() for one invoice: true when the invoice's issuing
   * entity is paid by bank transfer / QR-bill only (no card, no TWINT).
   */
  offlineOnly?: boolean;
  /** Why offlineOnly: the club has no connected account, or the invoice's entity is bank / QR-bill only. */
  offlineReason?: "no_account" | "entity";
};

/**
 * Loads the org's payment profile via the service-role RPC (falls back to the
 * legacy app_settings reader if the regional-payments migration isn't applied).
 */
export async function getOrgPaymentProfile(orgId: string): Promise<OrgPaymentProfile> {
  const supabase = createAdminClient();
  const [{ data }, swiss] = await Promise.all([
    supabase.rpc("get_org_payment_profile", { p_org: orgId }),
    getPaymentSettings(orgId),
  ]);
  const p = (data ?? null) as null | {
    name?: string; country?: string; currency?: string; settings?: StoredPaymentSettings; stripe_connected?: boolean;
  };

  const country = (p?.country ?? swiss.creditorCountry ?? "CH").toUpperCase();
  const stored: StoredPaymentSettings = p?.settings ?? {};
  // Payer-facing account data without samples / placeholders (PAY-16).
  const settings: StoredPaymentSettings = {
    ...stored,
    iban: isUsableIban(stored.iban) ? stored.iban : undefined,
    qr_iban: isUsableIban(stored.qr_iban) && isQrIban(stored.qr_iban) ? stored.qr_iban : undefined,
    twint_number: stored.twint_number && !isPlaceholderTwint(stored.twint_number) ? stored.twint_number : undefined,
    creditor: stored.creditor && isPlaceholderText(stored.creditor.name) ? { ...stored.creditor, name: undefined } : stored.creditor,
  };
  const accountId = settings.stripe?.account_id ?? null;
  // PAY-20: club money is only ever charged on the club's own connected
  // account. The platform-account fallback exists solely for local test mode
  // (STRIPE_CONNECT_REQUIRED=false explicitly AND a test secret key).
  const legacyPlatform = !accountId && platformFallbackAllowed(process.env.STRIPE_CONNECT_REQUIRED, process.env.STRIPE_SECRET_KEY);

  return {
    orgId,
    name: p?.name ?? swiss.creditorName,
    country,
    region: regionForCountry(country),
    currency: normalizeCurrency(p?.currency ?? "CHF"),
    settings,
    stripeAccountId: accountId,
    stripeReady: Boolean(accountId && settings.stripe?.charges_enabled) || legacyPlatform,
    taxLabel: settings.tax?.label || defaultTaxProfile(country).label,
    swiss,
  };
}

/**
 * Methods a payer can use for an invoice in `currency` right now. `swiss`:
 * the invoice's own creditor settings (issuing billing entity applied,
 * placeholders removed); default the club-level settings.
 */
export function methodsForInvoice(profile: OrgPaymentProfile, currency: string, swiss: SwissPaymentSettings = profile.swiss): AvailableMethod[] {
  const s = profile.settings;
  return availableMethods({
    country: profile.country,
    currency,
    enabled: s.enabled_methods?.length ? s.enabled_methods : defaultEnabledMethods(profile.country),
    stripeReady: profile.stripeReady,
    sepaEnabled: s.sepa_enabled,
    achEnabled: s.us_ach_enabled,
    twintOnline: !profile.offlineOnly && Boolean(profile.stripeAccountId && s.stripe?.charges_enabled),
    iban: swiss.iban || s.iban,
    qrIban: swiss.qrIban || s.qr_iban,
    // Entity routing: a bank-only invoice never shows a TWINT number.
    twintNumber: profile.offlineReason === "entity" ? undefined : s.twint_number || swiss.twintNumber,
  });
}
