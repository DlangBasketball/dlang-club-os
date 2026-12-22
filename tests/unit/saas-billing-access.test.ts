import { describe, expect, it } from "vitest";
import { applyAppFlag, bannerFor, resolveOrgAccess, type AccessInput } from "@/lib/platform/access";
import {
  envPriceId,
  platformBillingEnabled,
  platformBillingReady,
  platformStripeSecretKey,
  platformStripeTestMode,
  platformStripeWebhookSecret,
  priceEnvName,
} from "@/lib/platform/billing-config";

/**
 * SaaS billing access levels (roadmap N22): every state transition of the
 * pure mirror of public.org_billing_access(), the banner choice and the
 * deployment flag. Synthetic ids only.
 */

const ORG = "aaaaaaaa-0000-4000-8000-0000000000a1";
const NOW = new Date("2027-03-01T12:00:00Z");
const DAY = 86_400_000;
const ago = (days: number) => new Date(NOW.getTime() - days * DAY).toISOString();
const ahead = (days: number) => new Date(NOW.getTime() + days * DAY).toISOString();

function input(sub: Partial<NonNullable<AccessInput["sub"]>> | null, over: Partial<AccessInput> = {}): AccessInput {
  return {
    orgId: ORG,
    suspendedAt: null,
    enforced: true,
    sub: sub === null ? null : { plan_code: "club", status: "active", trial_ends_at: null, current_period_end: null, ...sub },
    ...over,
  };
}
const level = (i: AccessInput) => {
  const r = resolveOrgAccess(i, NOW);
  return `${r.access}/${r.reason}`;
};

describe("resolveOrgAccess: state transitions", () => {
  it("trial running: full, with the days left rounded up", () => {
    const r = resolveOrgAccess(input({ status: "trialing", trial_ends_at: new Date(NOW.getTime() + 9 * DAY + 3_600_000).toISOString() }), NOW);
    expect(r.access).toBe("full");
    expect(r.reason).toBe("trial");
    expect(r.trialDaysLeft).toBe(10);
    expect(r.canWrite).toBe(true);
    expect(bannerFor(r)).toBe("trial");
  });

  it("trial ended without a plan: read-only, data kept", () => {
    const r = resolveOrgAccess(input({ status: "trialing", trial_ends_at: ago(1) }), NOW);
    expect(`${r.access}/${r.reason}`).toBe("read_only/trial_ended");
    expect(r.canWrite).toBe(false);
    expect(bannerFor(r)).toBe("read_only");
  });

  it("checkout completed (active): full, no banner", () => {
    const r = resolveOrgAccess(input({ status: "active" }), NOW);
    expect(`${r.access}/${r.reason}`).toBe("full/active");
    expect(bannerFor(r)).toBeNull();
  });

  it("past_due: grace for 14 days, then read-only, then suspended at 60 days", () => {
    expect(level(input({ status: "past_due", past_due_since: ago(0) }))).toBe("grace/past_due");
    expect(level(input({ status: "past_due", past_due_since: ago(13.9) }))).toBe("grace/past_due");
    expect(level(input({ status: "past_due", past_due_since: ago(14) }))).toBe("read_only/past_due");
    expect(level(input({ status: "unpaid", past_due_since: ago(59.9) }))).toBe("read_only/past_due");
    expect(level(input({ status: "unpaid", past_due_since: ago(60) }))).toBe("suspended/past_due");
  });

  it("grace keeps writing; the dates are reported for the banner", () => {
    const r = resolveOrgAccess(input({ status: "past_due", past_due_since: ago(3) }), NOW);
    expect(r.canWrite).toBe(true);
    expect(bannerFor(r)).toBe("past_due");
    expect(r.graceEndsAt).toBe(ahead(11));
    expect(r.suspendsAt).toBe(ahead(57));
  });

  it("without a stored dunning date the period end starts the clock", () => {
    expect(level(input({ status: "past_due", past_due_since: null, current_period_end: ago(20) }))).toBe("read_only/past_due");
    expect(level(input({ status: "past_due", past_due_since: null, current_period_end: ahead(5) }))).toBe("grace/past_due");
  });

  it("custom grace / suspension windows from platform settings", () => {
    expect(level(input({ status: "past_due", past_due_since: ago(8) }, { graceDays: 7, suspendDays: 30 }))).toBe("read_only/past_due");
    expect(level(input({ status: "past_due", past_due_since: ago(31) }, { graceDays: 7, suspendDays: 30 }))).toBe("suspended/past_due");
  });

  it("canceled, paused, incomplete_expired: read-only (never deleted)", () => {
    expect(level(input({ status: "canceled" }))).toBe("read_only/canceled");
    expect(level(input({ status: "paused" }))).toBe("read_only/paused");
    expect(level(input({ status: "incomplete_expired" }))).toBe("read_only/incomplete_expired");
  });

  it("paid again (active) returns to full", () => {
    expect(level(input({ status: "active", past_due_since: null }))).toBe("full/active");
  });

  it("internal (customer zero) is never gated, whatever the status", () => {
    for (const status of ["canceled", "past_due", "trialing", "unpaid"] as const) {
      const r = resolveOrgAccess(input({ status, billing_source: "internal", trial_ends_at: ago(100), past_due_since: ago(100) }), NOW);
      expect(`${r.access}/${r.reason}`).toBe("full/internal");
      expect(bannerFor(r)).toBeNull();
    }
  });

  it("no subscription row (operator-created org): full", () => {
    expect(level(input(null))).toBe("full/no_subscription");
  });

  it("operator suspension wins, but shows no billing banner", () => {
    const r = resolveOrgAccess(input({ status: "active" }, { suspendedAt: ago(1) }), NOW);
    expect(`${r.access}/${r.reason}`).toBe("suspended/platform_suspended");
    expect(bannerFor(r)).toBeNull();
  });

  it("enforcement off (database switch): everyone keeps full access", () => {
    for (const sub of [{ status: "canceled" as const }, { status: "past_due" as const, past_due_since: ago(90) }, { status: "trialing" as const, trial_ends_at: ago(5) }]) {
      const r = resolveOrgAccess(input(sub, { enforced: false }), NOW);
      expect(r.access).toBe("full");
      expect(r.canWrite).toBe(true);
      expect(bannerFor(r)).toBeNull();
    }
  });
});

describe("applyAppFlag (PLATFORM_BILLING_ENABLED)", () => {
  it("flag off: no gating and no banner, even when the database enforces", () => {
    const r = applyAppFlag(resolveOrgAccess(input({ status: "past_due", past_due_since: ago(70) }), NOW), false);
    expect(r).toMatchObject({ access: "full", canWrite: true, enforced: false });
    expect(bannerFor(r)).toBeNull();
  });
  it("flag on: the database state is kept", () => {
    const r = applyAppFlag(resolveOrgAccess(input({ status: "past_due", past_due_since: ago(70) }), NOW), true);
    expect(r.access).toBe("suspended");
  });
  it("an operator suspension survives the flag being off", () => {
    const r = applyAppFlag(resolveOrgAccess(input({ status: "active" }, { suspendedAt: ago(1) }), NOW), false);
    expect(r.access).toBe("suspended");
  });
});

describe("billing-config env readers", () => {
  it("flag defaults to off; only the literal true turns it on", () => {
    expect(platformBillingEnabled({})).toBe(false);
    expect(platformBillingEnabled({ PLATFORM_BILLING_ENABLED: "1" })).toBe(false);
    expect(platformBillingEnabled({ PLATFORM_BILLING_ENABLED: " TRUE " })).toBe(true);
  });
  it("platform keys, with the legacy names as fallback; never the club Connect keys", () => {
    expect(platformStripeSecretKey({ STRIPE_SECRET_KEY: "sk_test_club" })).toBeNull();
    expect(platformStripeSecretKey({ STRIPE_BILLING_SECRET_KEY: "sk_test_legacy" })).toBe("sk_test_legacy");
    expect(platformStripeSecretKey({ PLATFORM_STRIPE_SECRET_KEY: "sk_test_new", STRIPE_BILLING_SECRET_KEY: "sk_test_legacy" })).toBe("sk_test_new");
    expect(platformStripeWebhookSecret({ STRIPE_WEBHOOK_SECRET: "whsec_club" })).toBeNull();
    expect(platformStripeWebhookSecret({ PLATFORM_STRIPE_WEBHOOK_SECRET: "whsec_p" })).toBe("whsec_p");
    expect(platformStripeTestMode({ PLATFORM_STRIPE_SECRET_KEY: "sk_test_x" })).toBe(true);
    expect(platformStripeTestMode({ PLATFORM_STRIPE_SECRET_KEY: "sk_live_x" })).toBe(false);
  });
  it("ready needs both the flag and the key", () => {
    expect(platformBillingReady({ PLATFORM_STRIPE_SECRET_KEY: "sk_test_x" })).toBe(false);
    expect(platformBillingReady({ PLATFORM_BILLING_ENABLED: "true" })).toBe(false);
    expect(platformBillingReady({ PLATFORM_BILLING_ENABLED: "true", PLATFORM_STRIPE_SECRET_KEY: "sk_test_x" })).toBe(true);
  });
  it("price ids come from env by plan / currency / interval, validated", () => {
    expect(priceEnvName("club", "CHF", "month")).toBe("PLATFORM_STRIPE_PRICE_CLUB_CHF_MONTH");
    const env = { PLATFORM_STRIPE_PRICE_CLUB_CHF_MONTH: "price_123abc", PLATFORM_STRIPE_PRICE_CLUB_CHF_YEAR: "not a price" };
    expect(envPriceId("club", "CHF", "month", env)).toBe("price_123abc");
    expect(envPriceId("club", "CHF", "year", env)).toBeNull();
    expect(envPriceId("academy", "CHF", "month", env)).toBeNull();
  });
});
