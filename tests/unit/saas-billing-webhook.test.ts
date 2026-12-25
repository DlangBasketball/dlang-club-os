import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import Stripe from "stripe";
import { fakeSupabase, type FakeDb } from "./fixtures/fake-supabase";

/**
 * Platform Stripe Billing webhook (roadmap N22), synthetic data, no network:
 *   * every subscription state transition with a fake Stripe
 *     (trial -> checkout -> active -> payment failed -> past_due -> paid ->
 *     active -> deleted -> canceled);
 *   * the org is found ONLY through stored Stripe ids; metadata alone never
 *     maps a subscription, and metadata that disagrees is refused;
 *   * the route: signature verified on the raw body (valid / tampered / wrong
 *     secret / missing), event-id idempotency, flag off -> 503, and the club
 *     Connect secret never verifies a platform event.
 */

const ORG = "bbbbbbbb-0000-4000-8000-0000000000b1";
const OTHER = "bbbbbbbb-0000-4000-8000-0000000000b2";
const state: { db: FakeDb } = { db: fakeSupabase({}) };
vi.mock("@/lib/supabase/admin", () => ({ createAdminClient: () => state.db.client }));

const { applyBillingEvent, syncSubscription, resolveOrgForStripe } = await import("@/lib/platform/billing");
const { POST } = await import("@/app/api/billing/webhook/route");

const T0 = 1_800_000_000; // unix seconds

function sub(over: Partial<Record<string, unknown>> = {}): Stripe.Subscription {
  return {
    id: "sub_n22",
    object: "subscription",
    status: "active",
    currency: "chf",
    customer: "cus_n22",
    metadata: { org_id: ORG, plan_code: "club" },
    trial_end: null,
    cancel_at_period_end: false,
    canceled_at: null,
    current_period_end: T0 + 30 * 86400,
    items: {
      object: "list",
      data: [{ id: "si_plan", metadata: {}, price: { id: "price_club_chf_month", currency: "chf", unit_amount: 49000, recurring: { interval: "month" }, product: "prod_x" } }],
    },
    ...over,
  } as unknown as Stripe.Subscription;
}

/** Fake Stripe: returns whatever subscription the test put there. */
function fakeStripe(current: () => Stripe.Subscription) {
  const calls: string[] = [];
  return {
    calls,
    client: {
      subscriptions: {
        retrieve: async (id: string) => {
          calls.push(id);
          return current();
        },
      },
    },
  };
}

function event(type: string, object: unknown, created = T0, id = `evt_${type}_${created}`): Stripe.Event {
  return { id, object: "event", type, created, livemode: false, data: { object } } as unknown as Stripe.Event;
}

function seed(subscription: Record<string, unknown> = {}) {
  return {
    plans: [
      { code: "club", name: "Club" },
      { code: "starter", name: "Starter" },
    ],
    plan_prices: [{ plan_code: "club", currency: "CHF", billing_interval: "month", stripe_price_id: "price_club_chf_month" }],
    subscriptions: [
      {
        org_id: ORG,
        plan_code: "starter",
        status: "trialing",
        currency: "CHF",
        trial_ends_at: new Date((T0 + 5 * 86400) * 1000).toISOString(),
        stripe_customer_id: "cus_n22",
        stripe_subscription_id: null,
        past_due_since: null,
        last_stripe_event_at: null,
        onboarding_fee_paid_at: null,
        billing_source: "stripe",
        ...subscription,
      },
      { org_id: OTHER, plan_code: "club", status: "active", currency: "CHF", stripe_customer_id: "cus_other", stripe_subscription_id: "sub_other" },
    ],
    org_feature_grants: [] as Record<string, unknown>[],
    billing_events: [] as Record<string, unknown>[],
  };
}
const row = (org = ORG) => (state.db.tables.subscriptions as Record<string, unknown>[]).find((r) => r.org_id === org)!;

beforeEach(() => {
  state.db = fakeSupabase(seed());
});

describe("state transitions with a fake Stripe", () => {
  it("trial -> checkout completed -> active on the paid plan", async () => {
    const stripe = fakeStripe(() => sub());
    const session = { object: "checkout.session", mode: "subscription", subscription: "sub_n22", customer: "cus_n22", client_reference_id: ORG, metadata: { org_id: ORG, onboarding_fee: "0" }, payment_status: "paid" };
    const res = await applyBillingEvent(stripe.client, event("checkout.session.completed", session));
    expect(res.orgId).toBe(ORG);
    expect(stripe.calls).toEqual(["sub_n22"]);
    expect(row()).toMatchObject({ status: "active", plan_code: "club", stripe_subscription_id: "sub_n22", past_due_since: null, billing_interval: "month" });
  });

  it("invoice.payment_failed -> past_due (as Stripe says) and the dunning clock starts", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    const stripe = fakeStripe(() => sub({ status: "past_due" }));
    const inv = { object: "invoice", status: "open", subscription: "sub_n22", customer: "cus_n22" };
    await applyBillingEvent(stripe.client, event("invoice.payment_failed", inv, T0 + 100));
    expect(stripe.calls).toEqual(["sub_n22"]);
    expect(row().status).toBe("past_due");
    expect(row().past_due_since).toEqual(expect.any(String));
  });

  it("SF6: a payment_failed for a subscription Stripe says is active changes nothing", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    const before = { ...row() };
    const res = await applyBillingEvent(fakeStripe(() => sub({ status: "active" })).client,
      event("invoice.payment_failed", { status: "open", subscription: "sub_n22" }, T0 + 100));
    expect(res.note).toMatch(/active/);
    expect(row()).toEqual(before);
  });

  it("SF6: a payment_failed older than the last applied event is ignored", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club", last_stripe_event_at: new Date((T0 + 1000) * 1000).toISOString() }));
    const res = await applyBillingEvent(fakeStripe(() => sub({ status: "past_due" })).client,
      event("invoice.payment_failed", { status: "open", subscription: "sub_n22" }, T0 + 500));
    expect(res.note).toBe("stale event");
    expect(row().status).toBe("active");
    expect(row().past_due_since ?? null).toBeNull();
  });

  it("a second failure keeps the original dunning date; past_due -> unpaid too", async () => {
    const since = new Date((T0 - 10 * 86400) * 1000).toISOString();
    state.db = fakeSupabase(seed({ status: "past_due", stripe_subscription_id: "sub_n22", plan_code: "club", past_due_since: since }));
    await applyBillingEvent(fakeStripe(() => sub({ status: "past_due" })).client, event("invoice.payment_failed", { status: "open", subscription: "sub_n22" }, T0 + 200));
    expect(row().past_due_since).toBe(since);
    await syncSubscription(sub({ status: "unpaid" }), { eventCreated: T0 + 300 });
    expect(row()).toMatchObject({ status: "unpaid", past_due_since: since });
  });

  it("invoice.paid -> active and the dunning clock is cleared", async () => {
    state.db = fakeSupabase(seed({ status: "past_due", stripe_subscription_id: "sub_n22", plan_code: "club", past_due_since: new Date(T0 * 1000).toISOString() }));
    await applyBillingEvent(fakeStripe(() => sub({ status: "active" })).client, event("invoice.paid", { status: "paid", subscription: "sub_n22" }, T0 + 400));
    expect(row()).toMatchObject({ status: "active", past_due_since: null });
  });

  it("invoices of the 2025+ API shape (parent.subscription_details) are mapped too", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    const inv = { status: "open", parent: { subscription_details: { subscription: "sub_n22" } } };
    await applyBillingEvent(fakeStripe(() => sub({ status: "past_due" })).client, event("invoice.payment_failed", inv, T0 + 500));
    expect(row().status).toBe("past_due");
  });

  it("customer.subscription.updated and .deleted -> canceled (data kept)", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    const stripe = fakeStripe(() => sub());
    await applyBillingEvent(stripe.client, event("customer.subscription.updated", sub({ cancel_at_period_end: true }), T0 + 600));
    expect(row()).toMatchObject({ status: "active", cancel_at_period_end: true });
    await applyBillingEvent(stripe.client, event("customer.subscription.deleted", sub({ status: "active", canceled_at: T0 + 700 }), T0 + 700));
    expect(row().status).toBe("canceled");
    expect(row().canceled_at).toEqual(expect.any(String));
    expect(stripe.calls).toEqual([]); // the payload is used, no API call
  });

  it("customer.subscription.created on the stored customer links the subscription", async () => {
    await applyBillingEvent(fakeStripe(() => sub()).client, event("customer.subscription.created", sub({ status: "trialing", trial_end: T0 + 86400 }), T0 + 50));
    expect(row()).toMatchObject({ status: "trialing", stripe_subscription_id: "sub_n22" });
  });

  it("an older event never overwrites a newer state", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club", last_stripe_event_at: new Date((T0 + 1000) * 1000).toISOString() }));
    const res = await applyBillingEvent(fakeStripe(() => sub()).client, event("customer.subscription.updated", sub({ status: "past_due" }), T0 + 10));
    expect(res.note).toBe("stale event");
    expect(row().status).toBe("active");
  });
});

describe("org mapping: stored ids only, never metadata alone", () => {
  it("metadata naming an org without a stored customer maps nothing", async () => {
    const forged = sub({ id: "sub_forged", customer: "cus_unknown", metadata: { org_id: ORG, plan_code: "club" } });
    const res = await applyBillingEvent(fakeStripe(() => forged).client, event("customer.subscription.updated", forged, T0 + 1));
    expect(res.orgId).toBeNull();
    expect(row().status).toBe("trialing");
  });

  it("metadata that disagrees with the stored customer is refused", async () => {
    const crossed = sub({ customer: "cus_other", id: "sub_other", metadata: { org_id: ORG } });
    const res = await applyBillingEvent(fakeStripe(() => crossed).client, event("customer.subscription.updated", crossed, T0 + 1));
    expect(res.orgId).toBeNull();
    expect(res.note).toMatch(/does not match/);
    expect(row(OTHER).status).toBe("active");
    expect(row(ORG).status).toBe("trialing");
  });

  it("a checkout for a customer we never stored is ignored (client_reference_id is not trusted)", async () => {
    const stripe = fakeStripe(() => sub({ customer: "cus_unknown" }));
    const session = { mode: "subscription", subscription: "sub_x", customer: "cus_unknown", client_reference_id: ORG, metadata: { org_id: ORG } };
    const res = await applyBillingEvent(stripe.client, event("checkout.session.completed", session));
    expect(res).toEqual({ orgId: null, note: "no org for checkout customer" });
    expect(stripe.calls).toEqual([]);
  });

  it("resolves by subscription id first, then by customer id", async () => {
    expect(await resolveOrgForStripe({ subscriptionId: "sub_other" })).toEqual({ orgId: OTHER });
    expect(await resolveOrgForStripe({ customerId: "cus_n22" })).toEqual({ orgId: ORG });
    expect(await resolveOrgForStripe({ customerId: "cus_nobody", metadataOrgId: ORG })).toEqual({ orgId: null });
  });
});

describe("POST /api/billing/webhook", () => {
  const SECRET = "whsec_platform_test";
  const saved = { ...process.env };
  beforeEach(() => {
    process.env.PLATFORM_BILLING_ENABLED = "true";
    process.env.PLATFORM_STRIPE_SECRET_KEY = "sk_test_platform_fake";
    process.env.PLATFORM_STRIPE_WEBHOOK_SECRET = SECRET;
    process.env.STRIPE_WEBHOOK_SECRET = "whsec_club_connect";
  });
  afterEach(() => {
    for (const k of ["PLATFORM_BILLING_ENABLED", "PLATFORM_STRIPE_SECRET_KEY", "PLATFORM_STRIPE_WEBHOOK_SECRET", "STRIPE_WEBHOOK_SECRET"]) {
      if (saved[k] === undefined) delete process.env[k];
      else process.env[k] = saved[k];
    }
  });

  const signer = new Stripe("sk_test_signer_only");
  function request(payload: string, secret = SECRET, header?: string | null) {
    const sig = header === undefined ? signer.webhooks.generateTestHeaderString({ payload, secret }) : header;
    return new Request("http://localhost/api/billing/webhook", {
      method: "POST",
      headers: sig === null ? {} : { "stripe-signature": sig },
      body: payload,
    });
  }
  const updated = (id: string, status = "past_due", created = T0 + 900) =>
    JSON.stringify(event("customer.subscription.updated", sub({ status }), created, id));

  it("applies a correctly signed event once; a replay is acknowledged as a duplicate", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    const body = updated("evt_once");
    const first = await POST(request(body));
    expect(first.status).toBe(200);
    expect(row().status).toBe("past_due");
    expect(state.db.tables.billing_events).toHaveLength(1);
    expect(state.db.tables.billing_events[0]).toMatchObject({ id: "evt_once", org_id: ORG, processed_at: expect.any(String) });

    row().status = "active"; // if the replay were applied again, this would flip back
    const again = await POST(request(body));
    expect(again.status).toBe(200);
    expect(await again.json()).toEqual({ received: true, duplicate: true });
    expect(row().status).toBe("active");
    expect(state.db.tables.billing_events).toHaveLength(1);
  });

  it("rejects a tampered body, a wrong secret, the club Connect secret and a missing header", async () => {
    const body = updated("evt_bad");
    const sig = signer.webhooks.generateTestHeaderString({ payload: body, secret: SECRET });
    expect((await POST(request(body.replace("past_due", "active"), SECRET, sig))).status).toBe(400);
    expect((await POST(request(body, "whsec_wrong"))).status).toBe(400);
    expect((await POST(request(body, "whsec_club_connect"))).status).toBe(400);
    expect((await POST(request(body, SECRET, null))).status).toBe(400);
    expect(state.db.tables.billing_events).toHaveLength(0);
    expect(row().status).toBe("trialing");
  });

  it("flag off: 503 and nothing is recorded, even with valid keys", async () => {
    process.env.PLATFORM_BILLING_ENABLED = "false";
    const res = await POST(request(updated("evt_off")));
    expect(res.status).toBe(503);
    expect(state.db.tables.billing_events).toHaveLength(0);
  });

  it("a failing event is answered 500 (Stripe retries) and re-applied on the retry", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    const body = updated("evt_retry");
    const realUpsert = state.db.client.from;
    let fail = true;
    state.db.client.from = ((table: string) => {
      const b = realUpsert(table) as Record<string, unknown>;
      if (table === "subscriptions" && fail) {
        b.upsert = () => ({ then: (res: (v: unknown) => unknown) => Promise.resolve({ data: null, error: { message: "boom" } }).then(res) });
      }
      return b;
    }) as typeof state.db.client.from;
    expect((await POST(request(body))).status).toBe(500);
    expect(state.db.tables.billing_events[0]).toMatchObject({ id: "evt_retry", error: expect.stringContaining("boom") });
    expect(state.db.tables.billing_events[0].processed_at).toBeUndefined();
    fail = false;
    expect((await POST(request(body))).status).toBe(200);
    expect(row().status).toBe("past_due");
    expect(state.db.tables.billing_events[0]).toMatchObject({ attempts: 2, processed_at: expect.any(String) });
  });

  it("SF6: claims the event atomically; a delivery that finds a live claim does not apply it", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    // Another delivery of the same event is in flight (claimed just now, not processed).
    state.db.tables.billing_events.push({ id: "evt_race", type: "customer.subscription.updated", attempts: 1, claimed_at: new Date().toISOString() });
    const res = await POST(request(updated("evt_race")));
    expect(res.status).toBe(409);
    expect(row().status).toBe("active"); // not applied twice
    expect(state.db.tables.billing_events).toHaveLength(1);
    expect(state.db.tables.billing_events[0].attempts).toBe(1);
  });

  it("SF6: a claim left by a crashed delivery is taken over after the lease", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    state.db.tables.billing_events.push({ id: "evt_crash", type: "customer.subscription.updated", attempts: 1, claimed_at: new Date(Date.now() - 10 * 60 * 1000).toISOString() });
    const res = await POST(request(updated("evt_crash")));
    expect(res.status).toBe(200);
    expect(row().status).toBe("past_due");
    expect(state.db.tables.billing_events[0]).toMatchObject({ attempts: 2, processed_at: expect.any(String) });
  });

  it("SF6: the ledger insert uses ON CONFLICT DO NOTHING (no second row, first claim wins)", async () => {
    state.db = fakeSupabase(seed({ status: "active", stripe_subscription_id: "sub_n22", plan_code: "club" }));
    const body = updated("evt_claim");
    const [a, b] = await Promise.all([POST(request(body)), POST(request(body))]);
    const codes = [a.status, b.status].sort();
    expect(state.db.tables.billing_events).toHaveLength(1);
    expect(state.db.tables.billing_events[0]).toMatchObject({ processed_at: expect.any(String) });
    // One applied it; the other saw a live claim (409) or the finished event (200 duplicate).
    expect(codes[0]).toBe(200);
    expect([200, 409]).toContain(codes[1]);
  });
});
