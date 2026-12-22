import "server-only";
import type Stripe from "stripe";
import { getStripeForOrg } from "@/lib/stripe";
import { createAdminClient } from "@/lib/supabase/admin";
import { toMinorUnits } from "@/lib/payments/currency";
import { stripeMethodTypes, type AvailableMethod } from "@/lib/payments/methods";
import type { OrgPaymentProfile } from "@/lib/payments/settings";
import { expressCapabilities, twintCapabilityEnabled } from "@/lib/payments/connect-capabilities";
import { orgReturnOrigin } from "@/lib/tenant/return-origin";
import { platformFallbackAllowed } from "@/lib/payments/connect-policy";
import { routeProfile } from "@/lib/payments/entity-routing";
import {
  MAX_CHECKOUT_ATTEMPTS, blocksNewCheckout, checkoutExpiresAt, checkoutIdempotencyKey, payerTag, planCheckout,
  wasIdempotentReplay, type StoredSession,
} from "@/lib/payments/checkout-reuse";

/**
 * Stripe Connect for club fee collection.
 *
 * Model: every club is a connected account (Standard by default, Express via
 * STRIPE_CONNECT_ACCOUNT_TYPE=express). Member payments are DIRECT charges on
 * the club's account (`stripeAccount` header), so the club is merchant of
 * record and is paid out directly; the platform takes an `application_fee_amount`
 * resolved per SaaS plan by public.resolve_application_fee().
 *
 * No platform-account fallback in production (PAY-20): a club without its own
 * connected account cannot be charged. Only local test mode may opt out
 * (STRIPE_CONNECT_REQUIRED=false AND a test secret key; connect-policy.ts).
 *
 * Return links (Checkout success/cancel, onboarding refresh/return) point at
 * the org's own host (orgReturnOrigin), because auth cookies are per host.
 */

export type ConnectAccountType = "standard" | "express";

export function connectAccountType(): ConnectAccountType {
  return process.env.STRIPE_CONNECT_ACCOUNT_TYPE === "express" ? "express" : "standard";
}

function expressCapabilitiesFor(country: string) {
  return expressCapabilities(country, { requestTwint: twintCapabilityEnabled(process.env.STRIPE_CONNECT_REQUEST_TWINT) });
}

/** Returns the org's connected account id, creating the account on first use. */
export async function ensureConnectAccount(profile: OrgPaymentProfile, email?: string | null): Promise<string> {
  const stripe = await getStripeForOrg(profile.orgId);
  if (profile.stripeAccountId) {
    // Express accounts created before TWINT was requested: ask again (no-op
    // for capabilities already requested). Best effort; never blocks onboarding.
    if (stripe && profile.settings.stripe?.account_type === "express") {
      try {
        await stripe.accounts.update(profile.stripeAccountId, { capabilities: expressCapabilitiesFor(profile.country) });
      } catch (err) {
        console.warn("[stripe-connect] capability update failed:", (err as Error).message);
      }
    }
    return profile.stripeAccountId;
  }
  if (!stripe) throw new Error("Stripe isn't configured (STRIPE_SECRET_KEY)");

  const type = connectAccountType();
  const account = await stripe.accounts.create(
    {
      type,
      country: profile.country,
      email: email ?? undefined,
      default_currency: profile.currency.toLowerCase(),
      business_profile: { name: profile.name, mcc: "7941" }, // 7941: sports clubs / fields / promoters
      metadata: { org_id: profile.orgId },
      ...(type === "express"
        ? { capabilities: expressCapabilitiesFor(profile.country) }
        : {}),
    },
    // Ten-minute window: still blocks a double click from creating two accounts,
    // but a retry after a failed attempt (e.g. Connect not yet enabled on the
    // platform) is a new request instead of a replay of the stored error.
    { idempotencyKey: `connect-account-${profile.orgId}-${Math.floor(Date.now() / 600_000)}` },
  );
  await persistAccount(profile.orgId, account);
  return account.id;
}

/** Hosted onboarding link (expires after a few minutes; regenerate on refresh). */
export async function createOnboardingLink(accountId: string, orgId: string): Promise<string> {
  const stripe = await getStripeForOrg(orgId);
  if (!stripe) throw new Error("Stripe isn't configured (STRIPE_SECRET_KEY)");
  const origin = await orgReturnOrigin(orgId);
  const link = await stripe.accountLinks.create({
    account: accountId,
    type: "account_onboarding",
    refresh_url: `${origin}/api/stripe/connect/onboard`,
    return_url: `${origin}/api/stripe/connect/return`,
  });
  return link.url;
}

/** Writes the account's capability flags to organizations.payment_settings.stripe. */
export async function persistAccount(orgId: string, account: Stripe.Account): Promise<void> {
  const supabase = createAdminClient();
  const { error } = await supabase.rpc("set_stripe_connect_account", {
    p_org: orgId,
    p_account_id: account.id,
    p_account_type: account.type === "express" ? "express" : "standard",
    p_charges_enabled: Boolean(account.charges_enabled),
    p_payouts_enabled: Boolean(account.payouts_enabled),
    p_details_submitted: Boolean(account.details_submitted),
  });
  if (error) throw new Error(`set_stripe_connect_account failed: ${error.message}`);
}

/** Re-reads an account from Stripe and stores its status (onboarding return / account.updated). */
export async function syncAccount(account: Stripe.Account): Promise<string | null> {
  const supabase = createAdminClient();
  let orgId = account.metadata?.org_id ?? null;
  if (!orgId) {
    const { data } = await supabase.rpc("org_for_stripe_account", { p_account: account.id });
    orgId = (data as string | null) ?? null;
  }
  if (!orgId) return null;
  await persistAccount(orgId, account);
  return orgId;
}

/** Platform application fee (minor units) for a charge on the club's account. */
export async function applicationFee(orgId: string, amountMinor: number): Promise<number> {
  const supabase = createAdminClient();
  const { data, error } = await supabase.rpc("resolve_application_fee", { p_org: orgId, p_amount_minor: amountMinor });
  if (error) return 0;
  return Number(data ?? 0);
}

export type InvoiceChargeInput = {
  profile: OrgPaymentProfile;
  invoiceId: string;
  invoiceNumber: string;
  currency: string;
  /** Outstanding balance in major units. */
  amount: number;
  methods: AvailableMethod[];
  customerEmail?: string | null;
  locale?: string;
  /** Path on the club's site to come back to (default: the parent app invoice page). */
  returnPath?: string;
  /** Paying one instalment of a plan: recorded in metadata; the payment still lands on the invoice. */
  installmentId?: string;
  /** Line label shown in Checkout (default: "<club> — Invoice <number>"). */
  label?: string;
};

/** Request options for the club's connected account (+ idempotency key). */
export function connectOptions(profile: OrgPaymentProfile, idempotencyKey?: string): Stripe.RequestOptions {
  return {
    ...(profile.stripeAccountId ? { stripeAccount: profile.stripeAccountId } : {}),
    ...(idempotencyKey ? { idempotencyKey } : {}),
  };
}

/**
 * Hosted Checkout on the club's connected account. Requests the region's
 * method matrix explicitly; if a method isn't activated on the account, falls
 * back to Stripe's dynamic (automatic) payment methods.
 */
export async function createInvoiceCheckout(input: InvoiceChargeInput): Promise<string> {
  const stripe = await getStripeForOrg(input.profile.orgId);
  if (!stripe) throw new Error("Online payments aren't configured yet");
  // Entity routing: re-resolved here from the database, whatever the caller passed.
  const profile = await routedFor(input.profile, input.invoiceId);
  assertClubAccount(profile);
  const amountMinor = toMinorUnits(input.amount, input.currency);
  const currency = input.currency.toUpperCase();
  const now = Date.now();
  const req = { invoiceId: input.invoiceId, installmentId: input.installmentId ?? null, accountId: profile.stripeAccountId, amountMinor, currency, now };

  // PAY-10: one payable session per invoice. Reuse the open one for the same
  // amount; expire the others; refuse while a completed one is being booked.
  const admin = createAdminClient();
  const { data: rows } = await admin.from("invoice_checkout_sessions")
    .select("stripe_session_id,installment_id,stripe_account_id,amount_minor,currency,url,status,expires_at")
    .eq("org_id", profile.orgId).eq("invoice_id", input.invoiceId).eq("status", "open");
  const plan = planCheckout((rows ?? []) as StoredSession[], req);
  if (plan.kind === "nothing_due") throw new CheckoutRefused("NOTHING_DUE");
  const markStatus = async (id: string, status: "complete" | "expired") => {
    await admin.from("invoice_checkout_sessions").update({ status }).eq("org_id", profile.orgId).eq("stripe_session_id", id);
  };
  const opts = connectOptions(profile);
  // Every stored open session is checked at Stripe (the source of truth).
  const toCheck = plan.kind === "reuse" ? [plan.session, ...plan.expire] : plan.expire;
  let reusable: string | null = null;
  // Sessions known not to be payable any more (a create that returns one of
  // these was replayed from Stripe's idempotency cache).
  const dead = new Set<string>();
  for (const row of toCheck) {
    let live: Stripe.Checkout.Session | null = null;
    try { live = await stripe.checkout.sessions.retrieve(row.stripe_session_id, opts); } catch { live = null; }
    if (!live || live.status === "expired") { dead.add(row.stripe_session_id); await markStatus(row.stripe_session_id, "expired"); continue; }
    if (live.status === "complete") {
      dead.add(row.stripe_session_id);
      await markStatus(row.stripe_session_id, "complete");
      if (blocksNewCheckout(live, amountMinor, now)) throw new CheckoutRefused("PAYMENT_IN_PROGRESS");
      continue;
    }
    if (plan.kind === "reuse" && row === plan.session && live.url) { reusable = live.url; continue; }
    try {
      await stripe.checkout.sessions.expire(row.stripe_session_id, {}, opts);
      dead.add(row.stripe_session_id);
      await markStatus(row.stripe_session_id, "expired");
    } catch (err) {
      // Completed in the meantime: never open a second payable session.
      const again = await stripe.checkout.sessions.retrieve(row.stripe_session_id, opts).catch(() => null);
      if (again?.status === "complete") {
        await markStatus(row.stripe_session_id, "complete");
        if (blocksNewCheckout(again, amountMinor, now)) throw new CheckoutRefused("PAYMENT_IN_PROGRESS");
      } else {
        console.warn("[stripe] could not expire checkout session:", (err as Error).message);
        throw new Error("Could not replace the open checkout session");
      }
    }
  }
  if (reusable) return reusable;

  const fee = profile.stripeAccountId ? await applicationFee(profile.orgId, amountMinor) : 0;
  const metadata: Record<string, string> = { invoice_id: input.invoiceId, org_id: profile.orgId };
  if (input.installmentId) metadata.installment_id = input.installmentId;
  const label = input.label ?? `${profile.name} — Invoice ${input.invoiceNumber}`;
  const path = input.returnPath && /^\/[A-Za-z0-9/_-]*$/.test(input.returnPath) ? input.returnPath : `/parent/invoices/${input.invoiceId}`;
  const back = `${await orgReturnOrigin(profile.orgId)}${path}`;

  const base: Stripe.Checkout.SessionCreateParams = {
    mode: "payment",
    line_items: [
      {
        quantity: 1,
        price_data: {
          currency: currency.toLowerCase(),
          unit_amount: amountMinor,
          product_data: { name: label },
        },
      },
    ],
    customer_email: input.customerEmail ?? undefined,
    locale: "auto",
    metadata,
    expires_at: checkoutExpiresAt(now),
    payment_intent_data: {
      metadata,
      description: label,
      ...(fee > 0 ? { application_fee_amount: fee } : {}),
    },
    success_url: `${back}?paid=1`,
    cancel_url: back,
  };
  const payer = payerTag(input.customerEmail);
  // The URL is handed out only after the session row is stored. The row is the
  // database's last word on routing (trg_invoice_checkout_sessions_route) and the
  // PAY-10 "one session per invoice" record. If it cannot be stored, the session
  // is expired at Stripe before anyone has its URL, and the checkout is refused.
  const remember = async (session: Stripe.Checkout.Session): Promise<string> => {
    if (!session.url) throw new Error("Could not start checkout");
    const { error } = await admin.from("invoice_checkout_sessions").upsert({
      org_id: profile.orgId, invoice_id: input.invoiceId, installment_id: input.installmentId ?? null,
      stripe_session_id: session.id, stripe_account_id: profile.stripeAccountId, amount_minor: amountMinor, currency,
      url: session.url, status: "open", expires_at: new Date((session.expires_at ?? checkoutExpiresAt(now)) * 1000).toISOString(),
    }, { onConflict: "stripe_session_id", ignoreDuplicates: true });
    if (!error) return session.url;
    dead.add(session.id);
    try {
      await stripe.checkout.sessions.expire(session.id, {}, opts);
    } catch (err) {
      // Nobody has the URL; Stripe expires it at expires_at (at most 90 minutes).
      console.warn("[stripe] could not expire an unrecorded checkout session:", (err as Error).message);
    }
    if (/ENTITY_OFFLINE_ONLY/.test(error.message ?? "")) throw new CheckoutRefused("ENTITY_OFFLINE_ONLY");
    console.warn("[stripe] could not store checkout session:", error.message);
    throw new Error("Could not record the checkout session");
  };

  // SF-3: create with the numbered key; if Stripe replays a session that is no
  // longer open (expired by remember() or by the loop above, possibly in an
  // earlier request), move on to the next attempt number. The numbering is
  // deterministic, so concurrent clicks still share one session (PAY-10).
  const createLive = async (params: Stripe.Checkout.SessionCreateParams, variant: "types" | "auto"): Promise<Stripe.Checkout.Session> => {
    for (let attempt = 0; attempt < MAX_CHECKOUT_ATTEMPTS; attempt++) {
      const created = await stripe.checkout.sessions.create(params, connectOptions(profile, checkoutIdempotencyKey(req, variant, payer, attempt)));
      if (!dead.has(created.id) && !wasIdempotentReplay(created)) return created;
      let live: Stripe.Checkout.Session | null = null;
      try { live = await stripe.checkout.sessions.retrieve(created.id, opts); } catch { live = null; }
      if (live && live.status === "open" && live.url && !dead.has(created.id)) return live;
      dead.add(created.id);
      if (live?.status === "complete") {
        await markStatus(created.id, "complete");
        if (blocksNewCheckout(live, amountMinor, now)) throw new CheckoutRefused("PAYMENT_IN_PROGRESS");
      } else {
        await markStatus(created.id, "expired");
      }
    }
    throw new Error("Could not start checkout");
  };

  const types = stripeMethodTypes(input.methods);
  if (types.length) {
    let explicit: Stripe.Checkout.Session | null = null;
    try {
      explicit = await createLive({ ...base, payment_method_types: types }, "types");
    } catch (err) {
      if (err instanceof CheckoutRefused) throw err;
      console.warn("[stripe] explicit payment_method_types rejected, using automatic methods:", (err as Error).message);
    }
    // Outside the try: a refused or failed store is fatal, never a reason to open a second session.
    if (explicit?.url) return remember(explicit);
  }
  return remember(await createLive(base, "auto"));
}

/**
 * The profile routed for one invoice: card / TWINT only when the invoice's
 * issuing entity takes online payments on this org's connected account
 * (public.invoice_online_account). Fails closed on a lookup error.
 */
async function routedFor(profile: OrgPaymentProfile, invoiceId: string): Promise<OrgPaymentProfile> {
  const { data, error } = await createAdminClient().rpc("invoice_online_account", { p_invoice: invoiceId, p_org: profile.orgId });
  return routeProfile(profile, error ? null : typeof data === "string" ? data : null);
}

/** A checkout the server refuses on purpose (nothing due, payment already being booked). */
export class CheckoutRefused extends Error {
  constructor(public readonly code: "NOTHING_DUE" | "PAYMENT_IN_PROGRESS" | "CONNECT_REQUIRED" | "ENTITY_OFFLINE_ONLY") {
    super(code);
    this.name = "CheckoutRefused";
  }
}

/** PAY-20: club money is charged on the club's own connected account only. */
export function assertClubAccount(profile: OrgPaymentProfile): void {
  // Entity routing: a bank / QR-bill-only invoice is never charged online, not even in test mode.
  if (profile.offlineOnly) throw new CheckoutRefused(profile.offlineReason === "no_account" ? "CONNECT_REQUIRED" : "ENTITY_OFFLINE_ONLY");
  if (profile.stripeAccountId) return;
  if (platformFallbackAllowed(process.env.STRIPE_CONNECT_REQUIRED, process.env.STRIPE_SECRET_KEY)) return;
  throw new CheckoutRefused("CONNECT_REQUIRED");
}

/**
 * PaymentIntent on the connected account with automatic_payment_methods, for
 * an embedded Payment Element. Idempotent per invoice + amount, so repeated
 * clicks reuse the same intent. The browser needs `clientSecret` and must
 * initialise Stripe.js with `{ stripeAccount }`.
 */
export async function createInvoicePaymentIntent(
  input: Omit<InvoiceChargeInput, "methods">,
): Promise<{ clientSecret: string; paymentIntentId: string; stripeAccount: string | null }> {
  const stripe = await getStripeForOrg(input.profile.orgId);
  if (!stripe) throw new Error("Online payments aren't configured yet");
  const profile = await routedFor(input.profile, input.invoiceId);
  assertClubAccount(profile);
  const amountMinor = toMinorUnits(input.amount, input.currency);
  if (amountMinor <= 0) throw new CheckoutRefused("NOTHING_DUE");
  const fee = profile.stripeAccountId ? await applicationFee(profile.orgId, amountMinor) : 0;

  const pi = await stripe.paymentIntents.create(
    {
      amount: amountMinor,
      currency: input.currency.toLowerCase(),
      automatic_payment_methods: { enabled: true },
      description: `${profile.name} — Invoice ${input.invoiceNumber}`,
      receipt_email: input.customerEmail ?? undefined,
      metadata: { invoice_id: input.invoiceId, org_id: profile.orgId },
      ...(fee > 0 ? { application_fee_amount: fee } : {}),
    },
    connectOptions(profile, `pi-${input.invoiceId}-${amountMinor}-${input.currency}`),
  );
  if (!pi.client_secret) throw new Error("Stripe returned no client secret");
  return { clientSecret: pi.client_secret, paymentIntentId: pi.id, stripeAccount: profile.stripeAccountId };
}
