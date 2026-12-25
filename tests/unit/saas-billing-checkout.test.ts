import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { fakeSupabase, type FakeDb } from "./fixtures/fake-supabase";

/**
 * Platform Checkout and Customer Portal (roadmap N22) against a fake Stripe:
 * subscription mode on the platform keys, prices from env / DB (never from
 * code), founding price and waived onboarding fee, internal and manual
 * clubs never sent to Checkout, flag off = nothing.
 */

const ORG = "cccccccc-0000-4000-8000-0000000000c1";
const state: { db: FakeDb } = { db: fakeSupabase({}) };
vi.mock("@/lib/supabase/admin", () => ({ createAdminClient: () => state.db.client }));

const calls: { kind: string; params: Record<string, unknown>; opts?: unknown }[] = [];
const keys: string[] = [];
vi.mock("stripe", () => ({
  default: class FakeStripe {
    constructor(key: string) {
      keys.push(key);
    }
    customers = {
      create: async (params: Record<string, unknown>, opts?: unknown) => {
        calls.push({ kind: "customer", params, opts });
        return { id: "cus_new" };
      },
    };
    checkout = {
      sessions: {
        create: async (params: Record<string, unknown>) => {
          calls.push({ kind: "checkout", params });
          return { url: "https://checkout.stripe.test/s/1" };
        },
      },
    };
    billingPortal = {
      sessions: {
        create: async (params: Record<string, unknown>) => {
          calls.push({ kind: "portal", params });
          return { url: "https://billing.stripe.test/p/1" };
        },
      },
    };
  },
}));

const { createCheckoutSession, createPortalSession } = await import("@/lib/platform/billing");

function seed(sub: Record<string, unknown> = {}) {
  return {
    plans: [
      { code: "club", name: "Club", is_active: true, is_public: true, is_custom: false },
      { code: "federation", name: "Federation", is_active: true, is_public: true, is_custom: true },
    ],
    plan_prices: [
      { plan_code: "club", currency: "CHF", billing_interval: "month", amount: 490, onboarding_fee: 1500, stripe_price_id: null },
      { plan_code: "club", currency: "CHF", billing_interval: "year", amount: 5880, onboarding_fee: 1500, stripe_price_id: "price_db_year" },
    ],
    subscriptions: [
      {
        org_id: ORG, plan_code: "club", status: "trialing", currency: "CHF", trial_ends_at: null,
        stripe_customer_id: null, stripe_subscription_id: null, custom_amount: null,
        onboarding_fee_waived: false, onboarding_fee_paid_at: null, billing_source: "stripe", ...sub,
      },
    ],
  };
}
const checkout = (interval: "month" | "year" = "month", planCode = "club") =>
  createCheckoutSession({ orgId: ORG, orgName: "Synthetic Club", email: "admin@club.test", planCode, interval, siteUrl: "http://localhost:3105" });
const session = () => calls.find((c) => c.kind === "checkout")!.params as Record<string, unknown> & {
  line_items: { price?: string; price_data?: { unit_amount: number; currency: string; recurring?: unknown } }[];
};

const saved = { ...process.env };
beforeEach(() => {
  state.db = fakeSupabase(seed());
  calls.length = 0;
  process.env.PLATFORM_BILLING_ENABLED = "true";
  process.env.PLATFORM_STRIPE_SECRET_KEY = "sk_test_platform_fake";
  delete process.env.PLATFORM_STRIPE_PRICE_CLUB_CHF_MONTH;
  delete process.env.STRIPE_BILLING_SECRET_KEY;
});
afterEach(() => {
  for (const k of ["PLATFORM_BILLING_ENABLED", "PLATFORM_STRIPE_SECRET_KEY", "PLATFORM_STRIPE_PRICE_CLUB_CHF_MONTH", "STRIPE_BILLING_SECRET_KEY"]) {
    if (saved[k] === undefined) delete process.env[k];
    else process.env[k] = saved[k];
  }
});

describe("createCheckoutSession", () => {
  it("flag off: not configured, no Stripe call", async () => {
    process.env.PLATFORM_BILLING_ENABLED = "false";
    expect(await checkout()).toEqual({ ok: false, status: 503, error: "Billing is not configured" });
    expect(calls).toEqual([]);
  });

  it("uses the PLATFORM key (never the club Connect key) in subscription mode", async () => {
    process.env.STRIPE_SECRET_KEY = "sk_test_club_connect";
    const res = await checkout();
    expect(res).toEqual({ ok: true, url: "https://checkout.stripe.test/s/1" });
    expect(keys.at(-1)).toBe("sk_test_platform_fake");
    expect(session().mode).toBe("subscription");
    expect(session().payment_method_types).toBeUndefined(); // Stripe offers what supports recurring
  });

  it("stores the customer on the club's row before the session (the webhook maps through it)", async () => {
    await checkout();
    expect(calls.map((c) => c.kind)).toEqual(["customer", "checkout"]);
    expect(state.db.tables.subscriptions[0].stripe_customer_id).toBe("cus_new");
    expect(session().customer).toBe("cus_new");
  });

  it("monthly list price comes from the DB, in minor units, plus the onboarding fee", async () => {
    await checkout("month");
    const items = session().line_items;
    expect(items[0].price_data).toMatchObject({ currency: "chf", unit_amount: 49000, recurring: { interval: "month" } });
    expect(items[1].price_data).toMatchObject({ unit_amount: 150000 });
  });

  it("an env price id wins over inline prices", async () => {
    process.env.PLATFORM_STRIPE_PRICE_CLUB_CHF_MONTH = "price_1EnvMonth";
    await checkout("month");
    expect(session().line_items[0]).toEqual({ price: "price_1EnvMonth", quantity: 1 });
  });

  it("annual prepay: DB price id, onboarding fee waived", async () => {
    await checkout("year");
    expect(session().line_items).toEqual([{ price: "price_db_year", quantity: 1 }]);
  });

  it("founding club: custom amount (CHF 290) and no onboarding fee", async () => {
    state.db = fakeSupabase(seed({ custom_amount: 290, onboarding_fee_waived: true }));
    process.env.PLATFORM_STRIPE_PRICE_CLUB_CHF_MONTH = "price_1EnvMonth";
    await checkout("month");
    const items = session().line_items;
    expect(items).toHaveLength(1);
    expect(items[0].price_data).toMatchObject({ unit_amount: 29000, currency: "chf" });
  });

  it("internal and manually invoiced clubs are never sent to Checkout", async () => {
    state.db = fakeSupabase(seed({ billing_source: "internal" }));
    expect(await checkout()).toMatchObject({ ok: false, status: 400 });
    state.db = fakeSupabase(seed({ billing_source: "manual" }));
    expect(await checkout()).toMatchObject({ ok: false, status: 400 });
    expect(calls).toEqual([]);
  });

  it("a custom (sales) plan cannot be bought online", async () => {
    expect(await checkout("month", "federation")).toMatchObject({ ok: false, status: 400 });
  });

  it("a club already billing (incl. past due) goes to the portal instead", async () => {
    state.db = fakeSupabase(seed({ status: "past_due", stripe_subscription_id: "sub_1", stripe_customer_id: "cus_1" }));
    expect(await checkout()).toEqual({ ok: true, url: "https://billing.stripe.test/p/1" });
    expect(calls.map((c) => c.kind)).toEqual(["portal"]);
    expect(calls[0].params).toMatchObject({ customer: "cus_1", return_url: "http://localhost:3105/signup/plan" });
  });
});

describe("createPortalSession", () => {
  it("needs a stored customer", async () => {
    expect(await createPortalSession({ orgId: ORG, siteUrl: "http://x" })).toMatchObject({ ok: false, status: 400 });
  });
  it("flag off: not configured", async () => {
    process.env.PLATFORM_BILLING_ENABLED = "";
    state.db = fakeSupabase(seed({ stripe_customer_id: "cus_1" }));
    expect(await createPortalSession({ orgId: ORG, siteUrl: "http://x" })).toMatchObject({ ok: false, status: 503 });
  });
});
