import "server-only";
import { isDemoOrg } from "@/lib/demo/guard";
import Stripe from "stripe";
import { createAdminClient } from "@/lib/supabase/admin";
import { PLATFORM_NAME } from "./catalog";
import {
  envPriceId,
  platformBillingEnabled,
  platformBillingReady,
  platformStripeSecretKey,
  platformStripeWebhookSecret,
} from "./billing-config";
import { planItemOf, syncAddonItems } from "@/lib/upgrades/sync";
import {
  asPlatform,
  type BillingInterval,
  type Currency,
  type PlanPriceRow,
  type PlanRow,
  type SubscriptionRow,
  type SubscriptionStatus,
} from "./types";

/**
 * Stripe BILLING for the SaaS itself (clubs paying for the product), on the
 * PLATFORM's own Stripe account. Deliberately separate from src/lib/stripe.ts
 * (the clubs' Connect accounts collecting from families): other keys, other
 * webhook route and secret. Configuration and the PLATFORM_BILLING_ENABLED
 * flag: src/lib/platform/billing-config.ts. With the flag off every entry
 * point here reports "not configured" and nothing changes.
 *
 * Prices come from env price ids (PLATFORM_STRIPE_PRICE_<PLAN>_<CUR>_<INT>),
 * then plan_prices.stripe_price_id, then an inline price built from the
 * plan_prices amount (or subscriptions.custom_amount for founding clubs).
 * Never from numbers in code.
 */

let cached: { key: string; client: Stripe } | null = null;

export function getBillingStripe(): Stripe | null {
  if (!platformBillingEnabled()) return null;
  const key = platformStripeSecretKey();
  if (!key) return null;
  if (!cached || cached.key !== key) {
    cached = { key, client: new Stripe(key, { appInfo: { name: `${PLATFORM_NAME} billing` } }) };
  }
  return cached.client;
}

export function billingConfigured(): boolean {
  return platformBillingReady();
}

export function billingWebhookSecret(): string | null {
  return platformBillingEnabled() ? platformStripeWebhookSecret() : null;
}

const STATUSES: SubscriptionStatus[] = [
  "trialing",
  "active",
  "past_due",
  "unpaid",
  "canceled",
  "incomplete",
  "incomplete_expired",
  "paused",
];

export function mapStripeStatus(s: string): SubscriptionStatus {
  return (STATUSES as string[]).includes(s) ? (s as SubscriptionStatus) : "incomplete";
}

const toIso = (sec: number | null | undefined) => (sec ? new Date(sec * 1000).toISOString() : null);
/** Major units -> integer minor units (CHF, EUR and USD all have 2 decimals). */
const toMinor = (major: number) => Math.round(major * 100);

// ---------------------------------------------------------------------------
// Checkout & portal
// ---------------------------------------------------------------------------

export type CheckoutInput = {
  orgId: string;
  orgName: string;
  email: string | null;
  planCode: string;
  interval: BillingInterval;
  siteUrl: string;
};

export type BillingResult = { ok: true; url: string } | { ok: false; status: number; error: string };

async function ensureCustomer(
  stripe: Stripe,
  sub: SubscriptionRow,
  orgName: string,
  email: string | null,
): Promise<string> {
  if (sub.stripe_customer_id) return sub.stripe_customer_id;
  const customer = await stripe.customers.create(
    {
      name: orgName,
      email: email ?? undefined,
      metadata: { org_id: sub.org_id },
    },
    { idempotencyKey: `club-os-customer-${sub.org_id}` },
  );
  const db = asPlatform(createAdminClient());
  // Only set when still empty: a concurrent request must not overwrite it.
  // The stored id is what the webhook maps back to the org, so it must stick.
  const { error } = await db
    .from("subscriptions")
    .update({ stripe_customer_id: customer.id })
    .eq("org_id", sub.org_id)
    .is("stripe_customer_id", null);
  if (error) throw new Error(`storing the Stripe customer failed: ${error.message}`);
  const { data } = await db.from("subscriptions").select("stripe_customer_id").eq("org_id", sub.org_id).maybeSingle();
  if (!data?.stripe_customer_id) throw new Error("Stripe customer was not stored");
  return data.stripe_customer_id;
}

export async function createCheckoutSession(input: CheckoutInput): Promise<BillingResult> {
  const stripe = getBillingStripe();
  if (!stripe) return { ok: false, status: 503, error: "Billing is not configured" };
  // Demo sandbox clubs are never billed by the platform (N21). Unknown = refuse.
  if (await isDemoOrg(input.orgId).catch(() => true)) return { ok: false, status: 409, error: "Demo clubs are not billed" };

  const db = asPlatform(createAdminClient());
  const [{ data: sub }, { data: plan }] = await Promise.all([
    db.from("subscriptions").select("*").eq("org_id", input.orgId).maybeSingle(),
    db.from("plans").select("*").eq("code", input.planCode).maybeSingle(),
  ]);
  if (!sub) return { ok: false, status: 404, error: "No subscription record for this organization" };
  const p = plan as PlanRow | null;
  if (!p || !p.is_active || !p.is_public) return { ok: false, status: 400, error: "Unknown plan" };
  if (p.is_custom) return { ok: false, status: 400, error: "This plan is sold by our team — please contact sales" };

  const s = sub as SubscriptionRow;
  if (s.billing_source === "internal") return { ok: false, status: 400, error: "This organization is not billed" };
  if (s.billing_source === "manual") return { ok: false, status: 400, error: "This subscription is invoiced by our team — please contact us" };
  if (s.stripe_subscription_id && ["active", "trialing", "past_due", "unpaid"].includes(s.status)) {
    // Already billing through Stripe: plan changes happen in the customer portal.
    return createPortalSession({ orgId: input.orgId, siteUrl: input.siteUrl });
  }

  const currency: Currency = s.currency;
  const { data: priceRow } = await db
    .from("plan_prices")
    .select("*")
    .eq("plan_code", p.code)
    .eq("currency", currency)
    .eq("billing_interval", input.interval)
    .maybeSingle();
  const price = priceRow as PlanPriceRow | null;
  if (!price) return { ok: false, status: 400, error: `No ${input.interval}ly ${currency} price for ${p.name}` };

  const customer = await ensureCustomer(stripe, s, input.orgName, input.email);

  // Keep the remaining trial when upgrading mid-trial (Stripe needs >= 48h).
  const trialEnd =
    s.status === "trialing" && s.trial_ends_at
      ? Math.floor(new Date(s.trial_ends_at).getTime() / 1000)
      : null;
  const keepTrial = trialEnd !== null && trialEnd > Math.floor(Date.now() / 1000) + 48 * 3600;

  // One-time onboarding fee: monthly plans only (annual prepay waives it), never
  // for founding clubs (onboarding_fee_waived) and never twice.
  const onboardingFee =
    input.interval === "month" && !s.onboarding_fee_waived && !s.onboarding_fee_paid_at
      ? Number(price.onboarding_fee ?? 0)
      : 0;

  const metadata = {
    org_id: input.orgId,
    plan_code: p.code,
    interval: input.interval,
    currency,
    onboarding_fee: onboardingFee > 0 ? onboardingFee.toFixed(2) : "0",
  };

  // A negotiated / founding price (subscriptions.custom_amount, per interval)
  // wins over the list price; otherwise env price id, then the DB price id,
  // then an inline price from the DB amount.
  const customAmount = s.custom_amount !== null && s.custom_amount !== undefined ? Number(s.custom_amount) : null;
  const priceId = customAmount === null ? (envPriceId(p.code, currency, input.interval) ?? price.stripe_price_id) : null;
  const unitAmount = toMinor(customAmount ?? Number(price.amount));
  if (!priceId && unitAmount <= 0) return { ok: false, status: 400, error: "This subscription has no price to charge" };

  const lineItem: Stripe.Checkout.SessionCreateParams.LineItem = priceId
    ? { price: priceId, quantity: 1 }
    : {
        quantity: 1,
        price_data: {
          currency: currency.toLowerCase(),
          unit_amount: unitAmount,
          recurring: { interval: input.interval },
          product_data: {
            name: `${PLATFORM_NAME} — ${p.name}`,
            metadata: { plan_code: p.code },
          },
        },
      };

  const session = await stripe.checkout.sessions.create({
    mode: "subscription",
    customer,
    client_reference_id: input.orgId,
    line_items:
      onboardingFee > 0
        ? [
            lineItem,
            {
              quantity: 1,
              price_data: {
                currency: currency.toLowerCase(),
                unit_amount: toMinor(onboardingFee),
                product_data: {
                  name: `${PLATFORM_NAME} — ${p.name} onboarding (one-time)`,
                  metadata: { plan_code: p.code, kind: "onboarding_fee" },
                },
              },
            },
          ]
        : [lineItem],
    allow_promotion_codes: true,
    billing_address_collection: "required",
    tax_id_collection: { enabled: true },
    customer_update: { address: "auto", name: "auto" },
    subscription_data: {
      metadata,
      ...(keepTrial ? { trial_end: trialEnd! } : {}),
    },
    metadata,
    success_url: `${input.siteUrl}/signup/plan?checkout=success&session_id={CHECKOUT_SESSION_ID}`,
    cancel_url: `${input.siteUrl}/signup/plan?checkout=cancelled`,
  });

  if (!session.url) return { ok: false, status: 502, error: "Stripe did not return a checkout URL" };
  return { ok: true, url: session.url };
}

export async function createPortalSession(input: { orgId: string; siteUrl: string }): Promise<BillingResult> {
  const stripe = getBillingStripe();
  if (!stripe) return { ok: false, status: 503, error: "Billing is not configured" };
  const db = asPlatform(createAdminClient());
  const { data: sub } = await db
    .from("subscriptions")
    .select("stripe_customer_id")
    .eq("org_id", input.orgId)
    .maybeSingle();
  if (!sub?.stripe_customer_id) return { ok: false, status: 400, error: "No billing account yet — choose a plan first" };
  const session = await stripe.billingPortal.sessions.create({
    customer: sub.stripe_customer_id,
    return_url: `${input.siteUrl}/signup/plan`,
  });
  return { ok: true, url: session.url };
}

// ---------------------------------------------------------------------------
// Webhook processing
// ---------------------------------------------------------------------------

const customerIdOf = (c: string | Stripe.Customer | Stripe.DeletedCustomer | null | undefined) =>
  !c ? null : typeof c === "string" ? c : c.id;

/**
 * The org a Stripe subscription belongs to, ONLY through ids we stored
 * ourselves (subscription id, else the customer id saved when checkout
 * created the customer). Metadata is never trusted on its own: when present
 * it must agree with the stored mapping, otherwise the event is refused.
 */
export async function resolveOrgForStripe(ref: {
  subscriptionId?: string | null;
  customerId?: string | null;
  metadataOrgId?: string | null;
}): Promise<{ orgId: string | null; mismatch?: boolean }> {
  const db = asPlatform(createAdminClient());
  let orgId: string | null = null;
  if (ref.subscriptionId) {
    const { data } = await db.from("subscriptions").select("org_id").eq("stripe_subscription_id", ref.subscriptionId).maybeSingle();
    orgId = data?.org_id ?? null;
  }
  if (!orgId && ref.customerId) {
    const { data } = await db.from("subscriptions").select("org_id").eq("stripe_customer_id", ref.customerId).maybeSingle();
    orgId = data?.org_id ?? null;
  }
  if (orgId && ref.metadataOrgId && ref.metadataOrgId !== orgId) return { orgId: null, mismatch: true };
  return { orgId };
}

async function resolvePlanCode(sub: Stripe.Subscription, priceId: string | null): Promise<string | null> {
  const db = asPlatform(createAdminClient());
  // Price ids are ours (configured in env or plan_prices): the strongest signal.
  if (priceId) {
    const { data } = await db.from("plan_prices").select("plan_code").eq("stripe_price_id", priceId).maybeSingle();
    if (data?.plan_code) return data.plan_code;
  }
  // Metadata written by our checkout; only accepted when it names a real plan.
  const fromMeta = sub.metadata?.plan_code;
  if (fromMeta) {
    const { data } = await db.from("plans").select("code").eq("code", fromMeta).maybeSingle();
    if (data?.code) return data.code;
  }
  const item = planItemOf(sub);
  const productMeta =
    item && typeof item.price.product === "object" && item.price.product && "metadata" in item.price.product
      ? (item.price.product as Stripe.Product).metadata?.plan_code
      : undefined;
  if (productMeta) {
    const { data } = await db.from("plans").select("code").eq("code", productMeta).maybeSingle();
    if (data?.code) return data.code;
  }
  return null;
}

export type SyncOptions = {
  eventCreated?: number;
  /** Overrides Stripe's status (invoice.payment_failed while Stripe still says active). */
  forceStatus?: SubscriptionStatus;
};

/**
 * Mirrors a Stripe subscription onto public.subscriptions (service role).
 * `eventCreated` (unix seconds) guards against out-of-order deliveries: an
 * older event never overwrites state written by a newer one. The dunning
 * clock (past_due_since) is kept here and, authoritatively, by the database
 * trigger trg_subscriptions_track_past_due.
 */
export async function syncSubscription(
  sub: Stripe.Subscription,
  opts: SyncOptions = {},
): Promise<{ orgId: string | null; skipped?: string; status?: SubscriptionStatus }> {
  const resolved = await resolveOrgForStripe({
    subscriptionId: sub.id,
    customerId: customerIdOf(sub.customer),
    metadataOrgId: sub.metadata?.org_id ?? null,
  });
  if (resolved.mismatch) return { orgId: null, skipped: "metadata org does not match the stored customer" };
  const orgId = resolved.orgId;
  if (!orgId) return { orgId: null, skipped: "no org for subscription" };

  const db = asPlatform(createAdminClient());
  const { data: existing } = await db
    .from("subscriptions")
    .select("org_id, plan_code, status, past_due_since, last_stripe_event_at, stripe_subscription_id")
    .eq("org_id", orgId)
    .maybeSingle();

  const eventAt = opts.eventCreated ? new Date(opts.eventCreated * 1000).toISOString() : null;
  if (eventAt && existing?.last_stripe_event_at && existing.last_stripe_event_at > eventAt) {
    return { orgId, skipped: "stale event" };
  }
  // A different, newer subscription already owns this org: ignore events from an old one.
  if (
    existing?.stripe_subscription_id &&
    existing.stripe_subscription_id !== sub.id &&
    ["canceled", "incomplete_expired"].includes(sub.status)
  ) {
    return { orgId, skipped: "event for superseded subscription" };
  }

  // The plan is the item without an add-on tag (add-ons: src/lib/upgrades).
  const item = planItemOf(sub);
  const priceId = item?.price?.id ?? null;
  const planCode = (await resolvePlanCode(sub, priceId)) ?? existing?.plan_code ?? "club";
  const currency = (item?.price?.currency ?? sub.currency ?? "chf").toUpperCase();
  const interval = item?.price?.recurring?.interval;
  const periodEnd =
    (sub as Stripe.Subscription & { current_period_end?: number }).current_period_end ??
    (item as (Stripe.SubscriptionItem & { current_period_end?: number }) | undefined)?.current_period_end ??
    null;

  const status = opts.forceStatus ?? mapStripeStatus(sub.status);
  const nowIso = eventAt ?? new Date().toISOString();
  const wasOverdue = existing?.status === "past_due" || existing?.status === "unpaid";
  const pastDueSince =
    status === "past_due" || status === "unpaid"
      ? (wasOverdue ? existing?.past_due_since : null) ?? nowIso
      : status === "active" || status === "trialing"
        ? null
        : (existing?.past_due_since ?? null);

  const row: Record<string, unknown> = {
    org_id: orgId,
    plan_code: planCode,
    status,
    stripe_customer_id: customerIdOf(sub.customer),
    stripe_subscription_id: sub.id,
    stripe_price_id: priceId,
    trial_ends_at: toIso(sub.trial_end),
    current_period_end: toIso(periodEnd),
    cancel_at_period_end: Boolean(sub.cancel_at_period_end),
    canceled_at: toIso(sub.canceled_at),
    past_due_since: pastDueSince,
    last_stripe_event_at: eventAt ?? new Date().toISOString(),
  };
  if (["CHF", "EUR", "USD"].includes(currency)) row.currency = currency;
  if (interval === "month" || interval === "year") row.billing_interval = interval;

  const { error } = await db.from("subscriptions").upsert(row, { onConflict: "org_id" });
  if (error) throw new Error(`subscriptions upsert failed: ${error.message}`);
  // Add-on items -> org_feature_grants (idempotent).
  await syncAddonItems(orgId, sub);
  return { orgId, status };
}

const subscriptionIdOfInvoice = (inv: Stripe.Invoice): string | null => {
  const legacy = (inv as Stripe.Invoice & { subscription?: string | Stripe.Subscription | null }).subscription;
  const parent = (inv as Stripe.Invoice & {
    parent?: { subscription_details?: { subscription?: string | Stripe.Subscription | null } | null } | null;
  }).parent?.subscription_details?.subscription;
  const ref = legacy ?? parent ?? null;
  return !ref ? null : typeof ref === "string" ? ref : ref.id;
};

/** The Stripe calls the webhook needs (a fake implements this in tests). */
export type BillingStripe = { subscriptions: { retrieve: (id: string) => Promise<Stripe.Subscription> } };

/** Applies one verified Stripe event. Throws on failure so Stripe retries. */
export async function applyBillingEvent(
  stripe: BillingStripe,
  event: Stripe.Event,
): Promise<{ orgId: string | null; note?: string }> {
  switch (event.type) {
    case "checkout.session.completed":
    case "checkout.session.async_payment_succeeded": {
      const session = event.data.object as Stripe.Checkout.Session;
      if (session.mode !== "subscription" || !session.subscription) return { orgId: null, note: "not a subscription checkout" };
      const subId = typeof session.subscription === "string" ? session.subscription : session.subscription.id;
      // The customer was created and stored by our checkout: map through it.
      const mapped = await resolveOrgForStripe({
        customerId: customerIdOf(session.customer),
        metadataOrgId: session.metadata?.org_id ?? session.client_reference_id ?? null,
      });
      if (mapped.mismatch) return { orgId: null, note: "metadata org does not match the stored customer" };
      if (!mapped.orgId) return { orgId: null, note: "no org for checkout customer" };
      // Fetch the live object: authoritative, so no stale-event guard needed.
      const sub = await stripe.subscriptions.retrieve(subId);
      const res = await syncSubscription(sub);
      // Record a paid onboarding fee so a later re-subscription never charges it again.
      if (res.orgId && Number(session.metadata?.onboarding_fee ?? 0) > 0 && session.payment_status === "paid") {
        const db = asPlatform(createAdminClient());
        const { error } = await db
          .from("subscriptions")
          .update({ onboarding_fee_paid_at: new Date().toISOString() })
          .eq("org_id", res.orgId)
          .is("onboarding_fee_paid_at", null);
        if (error) throw new Error(`onboarding fee update failed: ${error.message}`);
      }
      return { orgId: res.orgId, note: res.skipped };
    }
    case "customer.subscription.created":
    case "customer.subscription.updated":
    case "customer.subscription.deleted":
    case "customer.subscription.paused":
    case "customer.subscription.resumed":
    case "customer.subscription.trial_will_end": {
      const sub = event.data.object as Stripe.Subscription;
      const res = await syncSubscription(sub, {
        eventCreated: event.created,
        // A deleted subscription is over, whatever status the payload carries.
        forceStatus: event.type === "customer.subscription.deleted" ? "canceled" : undefined,
      });
      return { orgId: res.orgId, note: res.skipped };
    }
    case "invoice.paid":
    case "invoice.payment_succeeded":
    case "invoice.payment_failed":
    case "invoice.payment_action_required": {
      const inv = event.data.object as Stripe.Invoice;
      const subId = subscriptionIdOfInvoice(inv);
      if (!subId) return { orgId: null, note: "invoice without subscription" };
      const sub = await stripe.subscriptions.retrieve(subId);
      if (event.type === "invoice.payment_failed") {
        // SF6: a failure never overrides the live state. Stripe itself moves
        // the subscription to past_due; while it says active/trialing (a
        // retry succeeded, or a late / replayed event) nothing changes, and an
        // event older than the last applied one is ignored.
        if (sub.status === "active" || sub.status === "trialing") {
          return { orgId: null, note: "payment_failed ignored: subscription is active" };
        }
        const res = await syncSubscription(sub, { eventCreated: event.created });
        return { orgId: res.orgId, note: res.skipped };
      }
      // The live object is authoritative for paid / action-required invoices.
      const res = await syncSubscription(sub);
      return { orgId: res.orgId, note: res.skipped };
    }
    default:
      return { orgId: null, note: "ignored event type" };
  }
}
