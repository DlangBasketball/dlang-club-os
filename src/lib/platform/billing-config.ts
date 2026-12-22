/**
 * Configuration of the PLATFORM's own Stripe Billing (clubs paying for the
 * software). Pure env readers, no I/O, safe to unit-test.
 *
 * Deliberately separate from the clubs' Stripe Connect accounts used for
 * member payments (src/lib/stripe.ts, /api/stripe/webhook): other keys, other
 * webhook route (/api/billing/webhook), other signing secret.
 *
 *   PLATFORM_BILLING_ENABLED        "true" turns SaaS billing on for this
 *                                   deployment. Default off: no checkout, no
 *                                   portal, webhook answers 503, no banners,
 *                                   no read-only gating. Nothing changes.
 *   PLATFORM_STRIPE_SECRET_KEY      sk_test_… / sk_live_… of the platform company
 *   PLATFORM_STRIPE_WEBHOOK_SECRET  whsec_… of the /api/billing/webhook endpoint
 *   PLATFORM_STRIPE_PRICE_<PLAN>_<CURRENCY>_<INTERVAL>
 *                                   Stripe price ids, e.g.
 *                                   PLATFORM_STRIPE_PRICE_CLUB_CHF_MONTH=price_…
 *                                   (else plan_prices.stripe_price_id, else an
 *                                   inline price from the plan_prices amount)
 *
 * Legacy names STRIPE_BILLING_SECRET_KEY / STRIPE_BILLING_WEBHOOK_SECRET are
 * still read as a fallback for the two secrets.
 */

type Env = Record<string, string | undefined>;

const val = (env: Env, name: string): string | null => {
  const v = env[name];
  return v && v.trim() !== "" ? v.trim() : null;
};

export function platformBillingEnabled(env: Env = process.env): boolean {
  return (env.PLATFORM_BILLING_ENABLED ?? "").trim().toLowerCase() === "true";
}

export function platformStripeSecretKey(env: Env = process.env): string | null {
  return val(env, "PLATFORM_STRIPE_SECRET_KEY") ?? val(env, "STRIPE_BILLING_SECRET_KEY");
}

export function platformStripeWebhookSecret(env: Env = process.env): string | null {
  return val(env, "PLATFORM_STRIPE_WEBHOOK_SECRET") ?? val(env, "STRIPE_BILLING_WEBHOOK_SECRET");
}

/** Test-mode key (sk_test_ / rk_test_): links point at the Stripe test dashboard. */
export function platformStripeTestMode(env: Env = process.env): boolean {
  return /^(sk|rk)_test_/.test(platformStripeSecretKey(env) ?? "");
}

export function priceEnvName(planCode: string, currency: string, interval: string): string {
  return `PLATFORM_STRIPE_PRICE_${planCode}_${currency}_${interval}`.toUpperCase().replace(/[^A-Z0-9_]/g, "_");
}

/** Stripe price id configured in env for a plan / currency / interval, if any. */
export function envPriceId(planCode: string, currency: string, interval: string, env: Env = process.env): string | null {
  const v = val(env, priceEnvName(planCode, currency, interval));
  return v && /^price_[A-Za-z0-9]+$/.test(v) ? v : null;
}

/** Billing usable on this deployment: flag on and the platform key present. */
export function platformBillingReady(env: Env = process.env): boolean {
  return platformBillingEnabled(env) && Boolean(platformStripeSecretKey(env));
}
