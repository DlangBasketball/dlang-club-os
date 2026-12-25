import { readFileSync } from "node:fs";
import path from "node:path";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type Stripe from "stripe";

// ---------------------------------------------------------------------------
// Mocks: the service-role client simulates apply_stripe_payment's idempotency
// (one payment per PaymentIntent / charge), as migration 20250420108200 does.
// Synthetic ids only.
// ---------------------------------------------------------------------------
const calls: { fn: string; args: Record<string, unknown> }[] = [];
const claimed = new Set<string>();
const recorded = new Map<string, string>(); // pi -> charge
let paymentRows = 0;

function chain(): Record<string, unknown> {
  const c: Record<string, unknown> = {};
  for (const m of ["update", "eq", "is", "select", "insert"]) c[m] = () => c;
  c.then = (resolve: (v: unknown) => void) => resolve({ data: null, error: null });
  return c;
}

vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    rpc: async (fn: string, args: Record<string, unknown>) => {
      calls.push({ fn, args });
      if (fn === "claim_stripe_event") {
        const id = String(args.p_id);
        if (claimed.has(id)) return { data: false, error: null };
        claimed.add(id);
        return { data: true, error: null };
      }
      if (fn === "apply_stripe_payment") {
        const pi = String(args.p_payment_intent);
        const ch = args.p_charge ? String(args.p_charge) : null;
        const dup = recorded.has(pi) || (ch !== null && [...recorded.values()].includes(ch));
        if (!dup) {
          recorded.set(pi, ch ?? "");
          paymentRows += 1;
        }
        return { data: { invoice_id: args.p_invoice, status: "paid", duplicate: dup }, error: null };
      }
      return { data: null, error: null };
    },
    from: () => chain(),
  }),
}));
vi.mock("@/lib/stripe-connect", () => ({ syncAccount: async () => null }));
const overpayment = vi.fn(async (_invoiceId: string) => 0);
vi.mock("@/lib/payments/overpayment", () => ({ notifyOverpayment: (id: string) => overpayment(id) }));

const { handleStripeEvent } = await import("@/lib/payments/stripe-webhook");

const charge = { id: "ch_w2_1", payment_method_details: { type: "twint" } };
const pi = {
  id: "pi_w2_1",
  status: "succeeded",
  amount: 149000,
  amount_received: 149000,
  currency: "chf",
  latest_charge: charge,
  metadata: { invoice_id: "00000000-0000-4000-8000-0000000000a1" },
} as unknown as Stripe.PaymentIntent;
const session = {
  id: "cs_w2_1",
  mode: "payment",
  payment_status: "paid",
  payment_intent: "pi_w2_1",
  metadata: { invoice_id: "00000000-0000-4000-8000-0000000000a1" },
} as unknown as Stripe.Checkout.Session;
const stripe = { paymentIntents: { retrieve: async () => ({ ...pi, metadata: { ...pi.metadata } }) } } as unknown as Stripe;
const evt = (id: string, type: string, object: unknown): Stripe.Event =>
  ({ id, type, account: "acct_w2_club", livemode: false, data: { object } }) as unknown as Stripe.Event;

describe("OPS-21: one payment per Stripe PaymentIntent", () => {
  beforeEach(() => {
    calls.length = 0;
    claimed.clear();
    recorded.clear();
    paymentRows = 0;
    overpayment.mockClear();
  });

  it("records checkout.session.completed + payment_intent.succeeded for the same PI once", async () => {
    const a = await handleStripeEvent(stripe, evt("evt_w2_cs", "checkout.session.completed", session));
    const b = await handleStripeEvent(stripe, evt("evt_w2_pi", "payment_intent.succeeded", pi));
    expect(a.status).toBe("processed");
    expect(b).toEqual({ status: "processed", retry: false, detail: "payment already recorded" });
    const applies = calls.filter((c) => c.fn === "apply_stripe_payment");
    expect(applies).toHaveLength(2);
    // Both paths send the same PI and charge, so the DB guard can match them.
    for (const c of applies) {
      expect(c.args.p_payment_intent).toBe("pi_w2_1");
      expect(c.args.p_charge).toBe("ch_w2_1");
      expect(c.args.p_amount).toBe(1490);
      expect(c.args.p_currency).toBe("CHF");
      expect(c.args.p_account).toBe("acct_w2_club");
    }
    expect(paymentRows).toBe(1);
    expect(overpayment).toHaveBeenCalledTimes(1);
  });

  it("the reverse order (PI first, then the session) also gives one row", async () => {
    await handleStripeEvent(stripe, evt("evt_w2_pi", "payment_intent.succeeded", pi));
    const b = await handleStripeEvent(stripe, evt("evt_w2_cs", "checkout.session.completed", session));
    expect(b.detail).toBe("payment already recorded");
    expect(paymentRows).toBe(1);
  });

  it("a replay of the same event id is a duplicate and never reaches apply_stripe_payment", async () => {
    await handleStripeEvent(stripe, evt("evt_w2_pi", "payment_intent.succeeded", pi));
    const again = await handleStripeEvent(stripe, evt("evt_w2_pi", "payment_intent.succeeded", pi));
    expect(again.status).toBe("duplicate");
    expect(calls.filter((c) => c.fn === "apply_stripe_payment")).toHaveLength(1);
    expect(paymentRows).toBe(1);
  });

  it("two different PaymentIntents are two payments", async () => {
    await handleStripeEvent(stripe, evt("evt_w2_a", "payment_intent.succeeded", pi));
    const other = { ...pi, id: "pi_w2_2", latest_charge: { ...charge, id: "ch_w2_2" } } as unknown as Stripe.PaymentIntent;
    await handleStripeEvent(stripe, evt("evt_w2_b", "payment_intent.succeeded", other));
    expect(paymentRows).toBe(2);
  });
});

// ---------------------------------------------------------------------------
// Pure rules
// ---------------------------------------------------------------------------
import { invoiceFormErrorKey } from "@/lib/billing/invoice-form-errors";
import { campOpenFromEditions, campPublishIssues, editionBookable, type EditionWindow } from "@/lib/camps/logic";
import { isOpenCamp, type HubWeek } from "@/lib/data/club-hub";
import { hostPinnedOrgId } from "@/lib/tenant/public-scope";
import { MEDIA_CONSENT_KEY_PATTERN, consentRequired, isMediaConsentKey } from "@/lib/consents/media";
import { CATALOGS } from "@/lib/i18n/messages";

describe("OPS-19: invoice form errors are catalog keys", () => {
  it("maps zod paths to field keys with the line number", () => {
    expect(invoiceFormErrorKey([{ path: ["items", 1, "description"] }])).toEqual({ key: "lineDescriptionRequired", line: 2 });
    expect(invoiceFormErrorKey([{ path: ["items", 0, "quantity"] }])).toEqual({ key: "lineQuantityInvalid", line: 1 });
    expect(invoiceFormErrorKey([{ path: ["items", 0, "unit_price_chf"] }])).toEqual({ key: "linePriceInvalid", line: 1 });
    expect(invoiceFormErrorKey([{ path: ["items"] }])).toEqual({ key: "itemsRequired" });
    expect(invoiceFormErrorKey([{ path: ["family_id"] }])).toEqual({ key: "familyRequired" });
    expect(invoiceFormErrorKey([])).toEqual({ key: "invalid" });
  });

  it("every key exists in every base catalog", () => {
    const keys = ["lineDescriptionRequired", "lineQuantityInvalid", "linePriceInvalid", "itemsRequired", "familyRequired", "discountInvalid", "invalid"];
    for (const lang of ["en", "fr", "de", "it", "es"] as const) {
      const cat = CATALOGS[lang] as unknown as { invoices: { actionErrors: Record<string, string> } };
      for (const k of keys) expect(cat.invoices.actionErrors[k], `${lang} ${k}`).toBeTruthy();
    }
  });
});

const week = (over: Partial<EditionWindow> = {}): EditionWindow => ({
  status: "published", startsOn: "2027-07-12", endsOn: "2027-07-16", registrationOpensAt: null, registrationClosesAt: null, ...over,
});

describe("OPS-13: a week is bookable only with a price option and an age group", () => {
  it("needs an active age group", () => {
    expect(editionBookable("e1", [{ editionId: null }], [])).toBe(false);
    expect(editionBookable("e1", [{ editionId: null }], [{ isActive: false }])).toBe(false);
    expect(editionBookable("e1", [{ editionId: null }], [{ isActive: true }])).toBe(true);
  });
  it("needs a price option of the week or a camp-wide one", () => {
    expect(editionBookable("e1", [], [{}])).toBe(false);
    expect(editionBookable("e1", [{ editionId: "e2" }], [{}])).toBe(false);
    expect(editionBookable("e1", [{ editionId: "e1" }], [{}])).toBe(true);
    expect(editionBookable("e1", [{ editionId: "e1", isActive: false }], [{}])).toBe(false);
  });
  it("publish check: an incomplete camp lists what is missing; an empty new camp may be published", () => {
    expect(campPublishIssues({ editions: 0, options: [], ageGroups: [] })).toEqual([]);
    expect(campPublishIssues({ editions: 1, options: [{ editionId: null }], ageGroups: [] })).toEqual(["NO_AGE_GROUP"]);
    expect(campPublishIssues({ editions: 1, options: [], ageGroups: [{}] })).toEqual(["NO_PRICE_OPTION"]);
    expect(campPublishIssues({ editions: 2, options: [{ editionId: "x", isActive: false }], ageGroups: [{ isActive: false }] })).toEqual(["NO_AGE_GROUP", "NO_PRICE_OPTION"]);
    expect(campPublishIssues({ editions: 1, options: [{ editionId: null }], ageGroups: [{}] })).toEqual([]);
  });
});

describe("WEB-09: a camp stays open while any week is open", () => {
  const now = new Date("2027-07-17T08:00:00Z");
  it("a past close date of the first week does not close the later weeks", () => {
    const eds = [
      week({ startsOn: "2027-07-12", endsOn: "2027-07-16", registrationClosesAt: "2027-07-09T22:00:00Z" }),
      week({ startsOn: "2027-08-02", endsOn: "2027-08-06", registrationClosesAt: "2027-07-30T22:00:00Z" }),
    ];
    expect(campOpenFromEditions(eds, now)).toBe(true);
  });
  it("closed when every week is closed or over; null without weeks", () => {
    expect(campOpenFromEditions([week({ registrationClosesAt: "2027-07-09T22:00:00Z" })], now)).toBe(false);
    expect(campOpenFromEditions([week({ status: "draft" })], now)).toBeNull();
    expect(campOpenFromEditions([], now)).toBeNull();
  });
  it("hub card: programme close date in the past, a later bookable week open -> listed; un-bookable -> hidden", () => {
    const t = now.getTime();
    const today = "2027-07-17";
    const row = { slug: "summer", name: "Summer", description: null, price_chf: 450, location: null, starts_on: "2027-07-12", ends_on: "2027-08-06", registration_closes_at: "2027-07-16T20:43:00Z" };
    const later: HubWeek = { status: "published", startsOn: "2027-08-02", endsOn: "2027-08-06", registrationOpensAt: null, registrationClosesAt: "2027-07-30T22:00:00Z", bookable: true };
    expect(isOpenCamp(row, t, today)).toBe(false); // old behaviour without weeks
    expect(isOpenCamp(row, t, today, [later])).toBe(true);
    expect(isOpenCamp(row, t, today, [{ ...later, bookable: false }])).toBe(false);
    expect(isOpenCamp({ ...row, slug: null }, t, today, [later])).toBe(false);
  });
});

describe("WEB-27: public slug lookups are pinned to the host's club", () => {
  it("pins on a club host, not on platform hosts", () => {
    expect(hostPinnedOrgId({ id: "org-a", source: "subdomain" })).toBe("org-a");
    expect(hostPinnedOrgId({ id: "org-a", source: "custom_domain" })).toBe("org-a");
    expect(hostPinnedOrgId({ id: "org-a", source: "default" })).toBeNull();
    expect(hostPinnedOrgId({ id: "org-a", source: "fallback" })).toBeNull();
    expect(hostPinnedOrgId({ id: null, source: "subdomain" })).toBeNull();
  });
});

describe("OPS-27: media / photo consent is never required", () => {
  it("recognises media keys only", () => {
    for (const k of ["media", "Media", "photo", "photos", "photo_consent", "media-release", "images"]) expect(isMediaConsentKey(k), k).toBe(true);
    for (const k of ["terms", "health", "transport", "liability", "social_media_policy", "", null]) expect(isMediaConsentKey(k), String(k)).toBe(false);
  });
  it("forces required=false for media, keeps the flag otherwise", () => {
    expect(consentRequired("media", true)).toBe(false);
    expect(consentRequired("terms", true)).toBe(true);
    expect(consentRequired("terms", false)).toBe(false);
  });
  it("uses the same pattern as the database trigger", () => {
    const sql = readFileSync(path.resolve(__dirname, "../../supabase/migrations/20250420108200_payments_auth_wave2.sql"), "utf8");
    const patterns = [...sql.matchAll(/key ~\* '([^']+)'/g)].map((m) => m[1]);
    expect(patterns.length).toBeGreaterThanOrEqual(2);
    for (const p of patterns) expect(p).toBe(MEDIA_CONSENT_KEY_PATTERN);
  });
});
