import type { OrgPaymentProfile } from "./settings";

/**
 * Entity payment routing (migration 20250420108500, founder decision
 * 2026-12-22). An organisation has one Stripe connected account. Card and
 * TWINT are offered for an invoice only when public.invoice_online_account()
 * returns that account, i.e. the invoice's issuing billing entity accepts
 * online payments (one entity per org at most). Every other invoice is paid by
 * bank transfer / Swiss QR-bill to its own entity's IBAN.
 *
 * Pure: the account comes from the database (single source of truth).
 */
export function routeProfile(profile: OrgPaymentProfile, onlineAccount: string | null | undefined): OrgPaymentProfile {
  if (onlineAccount && profile.stripeAccountId && onlineAccount === profile.stripeAccountId) {
    return { ...profile, offlineOnly: false };
  }
  // No connected account at all: nothing to route, nothing charged online
  // (no platform fallback for invoices); the club's offline methods are unchanged.
  if (!profile.stripeAccountId) return { ...profile, stripeReady: false, offlineOnly: true, offlineReason: "no_account" };
  return {
    ...profile,
    stripeAccountId: null,
    stripeReady: false,
    offlineOnly: true,
    offlineReason: "entity",
    // A TWINT number in the club settings is never offered on a bank-only invoice either.
    settings: { ...profile.settings, twint_number: undefined },
  };
}
