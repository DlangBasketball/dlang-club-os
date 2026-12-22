import Stripe from "stripe";
import { isDemoOrg } from "@/lib/demo/guard";
import { stripeKeyFor } from "@/lib/demo/policy";

let cached: Stripe | null = null;
let demoCached: { key: string; client: Stripe } | null = null;

/**
 * Returns a Stripe client, or null if STRIPE_SECRET_KEY isn't configured.
 * Use getStripeForOrg() for anything that creates or changes a Stripe object
 * for a club (checkout, intents, refunds, accounts, saved cards).
 */
export function getStripe(): Stripe | null {
  const key = process.env.STRIPE_SECRET_KEY;
  if (!key) return null;
  if (!cached) cached = new Stripe(key);
  return cached;
}

/**
 * Stripe client for one club. A demo sandbox club (organizations.is_demo,
 * N21) only ever gets a TEST-mode client (STRIPE_DEMO_SECRET_KEY, or the
 * platform key when it is a test key); with live keys only, it gets null, so
 * no live object is ever created for a demo club. Unknown demo status (the
 * lookup failed) = null as well: the caller shows "online payment
 * unavailable" and nothing is charged.
 */
export async function getStripeForOrg(orgId: string | null | undefined): Promise<Stripe | null> {
  const main = process.env.STRIPE_SECRET_KEY?.trim() || null;
  let demo: boolean;
  try {
    demo = await isDemoOrg(orgId);
  } catch {
    return null;
  }
  const key = stripeKeyFor({ isDemo: demo, mainKey: main, demoKey: process.env.STRIPE_DEMO_SECRET_KEY });
  if (!key) return null;
  if (key === main) return getStripe();
  if (!demoCached || demoCached.key !== key) demoCached = { key, client: new Stripe(key) };
  return demoCached.client;
}
