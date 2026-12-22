import { beforeEach, describe, expect, it, vi } from "vitest";
import { checkoutIdempotencyKey, wasIdempotentReplay } from "@/lib/payments/checkout-reuse";

// SF-3: after a session is expired (its row could not be stored, or the reuse
// loop expired it), the next create must use a fresh idempotency key, so a
// retry never hands out an expired URL. PAY-10 (one live session per invoice)
// must still hold. The fake Stripe below HONOURS idempotency keys like Stripe:
// a repeated key returns the ORIGINAL response body (status "open") with the
// Idempotent-Replayed header. Synthetic ids only.
type Row = Record<string, unknown>;
type FakeSession = { id: string; url: string; status: string; payment_status: string; amount_total: number; created: number; expires_at: number };
const state = vi.hoisted(() => ({
  rows: [] as Row[],
  stripe: new Map<string, FakeSession>(),
  cache: new Map<string, FakeSession>(),
  keys: [] as string[],
  expired: [] as string[],
  failStore: 0,
  n: 0,
}));

vi.mock("next/headers", () => ({ headers: async () => new Headers({ host: "club.example.test" }) }));
vi.mock("@/lib/tenant/return-origin", () => ({ orgReturnOrigin: async () => "https://club.example.test" }));
vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    rpc: async (fn: string) => ({ data: fn === "invoice_online_account" ? "acct_club" : 0, error: null }),
    from: (table: string) => {
      if (table !== "invoice_checkout_sessions") throw new Error(`unexpected table ${table}`);
      const filters: [string, unknown][] = [];
      let patch: Row | null = null;
      const c: Record<string, unknown> = {};
      const apply = () => state.rows.filter((r) => filters.every(([k, v]) => r[k] === v));
      Object.assign(c, {
        select: () => c,
        eq: (k: string, v: unknown) => { filters.push([k, v]); return c; },
        update: (p: Row) => { patch = p; return c; },
        upsert: async (row: Row) => {
          if (state.failStore > 0) { state.failStore--; return { error: { message: "synthetic transient failure" } }; }
          if (!state.rows.some((r) => r.stripe_session_id === row.stripe_session_id)) state.rows.push({ ...row });
          return { error: null };
        },
        then: (res: (v: unknown) => unknown) => {
          if (patch) { for (const r of apply()) Object.assign(r, patch); return res({ data: null, error: null }); }
          return res({ data: apply().map((r) => ({ ...r })), error: null });
        },
      });
      return c;
    },
  }),
}));
vi.mock("@/lib/stripe", () => {
  const m = {
  getStripe: () => ({
    checkout: {
      sessions: {
        create: async (params: Record<string, unknown>, opts: { idempotencyKey?: string }) => {
          const key = String(opts.idempotencyKey);
          state.keys.push(key);
          const cached = state.cache.get(key);
          if (cached) return { ...cached, lastResponse: { headers: { "idempotent-replayed": "true" } } };
          const id = `cs_test_${++state.n}`;
          const s: FakeSession = { id, url: `https://checkout.stripe.test/${id}`, status: "open", payment_status: "unpaid",
            amount_total: Number((params.line_items as { price_data: { unit_amount: number } }[])[0].price_data.unit_amount),
            created: Math.floor(Date.now() / 1000), expires_at: Number(params.expires_at) };
          state.stripe.set(id, s);
          state.cache.set(key, { ...s });
          return { ...s, lastResponse: { headers: {} } };
        },
        retrieve: async (id: string) => { const s = state.stripe.get(id); if (!s) throw new Error("no such session"); return { ...s }; },
        expire: async (id: string) => {
          const s = state.stripe.get(id)!;
          if (s.status !== "open") throw new Error("session not open");
          s.status = "expired"; state.expired.push(id); return { ...s };
        },
      },
    },
  }),
};
  return { ...m, getStripeForOrg: async () => m.getStripe() };
});

const { createInvoiceCheckout, CheckoutRefused } = await import("@/lib/stripe-connect");

const profile = {
  orgId: "00000000-0000-0000-0000-00000000000a", name: "Synthetic Club", country: "CH", region: "CH", currency: "CHF",
  settings: { stripe: { account_id: "acct_club", charges_enabled: true } }, stripeAccountId: "acct_club", stripeReady: true, taxLabel: "VAT", swiss: {},
} as unknown as Parameters<typeof createInvoiceCheckout>[0]["profile"];
const methods = [{ key: "twint", label: "TWINT", via: "stripe", stripeType: "twint", delayedSettlement: false }] as Parameters<typeof createInvoiceCheckout>[0]["methods"];
const base = { profile, invoiceId: "inv-sf3", invoiceNumber: "SYN-0001", currency: "CHF", methods, customerEmail: "payer@example.test", amount: 1490 };
const liveOpen = () => [...state.stripe.values()].filter((s) => s.status === "open");

describe("checkout idempotency key attempts (pure)", () => {
  const req = { invoiceId: "inv-1", installmentId: null, amountMinor: 149000, currency: "CHF", now: 1_800_000_000_000 };
  it("attempt 0 is the historical key; later attempts get a distinct, stable suffix", () => {
    const k0 = checkoutIdempotencyKey(req, "types", "abcd1234");
    expect(checkoutIdempotencyKey(req, "types", "abcd1234", 0)).toBe(k0);
    expect(k0).not.toMatch(/-a\d+$/);
    const k1 = checkoutIdempotencyKey(req, "types", "abcd1234", 1);
    expect(k1).toBe(`${k0}-a1`);
    expect(checkoutIdempotencyKey(req, "types", "abcd1234", 1)).toBe(k1);
    expect(checkoutIdempotencyKey(req, "types", "abcd1234", 2)).not.toBe(k1);
  });
  it("detects Stripe idempotent replays from the response header", () => {
    expect(wasIdempotentReplay({ lastResponse: { headers: { "idempotent-replayed": "true" } } })).toBe(true);
    expect(wasIdempotentReplay({ lastResponse: { headers: { "Idempotent-Replayed": "True" } } })).toBe(true);
    expect(wasIdempotentReplay({ lastResponse: { headers: {} } })).toBe(false);
    expect(wasIdempotentReplay({})).toBe(false);
  });
});

describe("createInvoiceCheckout: fresh key after an expire (SF-3)", () => {
  beforeEach(() => {
    state.rows.length = 0; state.stripe.clear(); state.cache.clear(); state.keys.length = 0; state.expired.length = 0;
    state.failStore = 0; state.n = 0;
  });

  it("a retry after a failed store never returns the expired session's URL", async () => {
    state.failStore = 1;
    await expect(createInvoiceCheckout(base)).rejects.toThrow(/record the checkout session/);
    expect(state.expired).toEqual(["cs_test_1"]);
    expect(state.rows).toHaveLength(0);

    const url = await createInvoiceCheckout(base);
    expect(url).not.toBe("https://checkout.stripe.test/cs_test_1");
    expect(url).toBe("https://checkout.stripe.test/cs_test_2");
    expect(state.keys[1]).toBe(state.keys[0]); // the old key is replayed first...
    expect(state.keys[2]).toBe(`${state.keys[0]}-a1`); // ...then a fresh key is used
    expect(state.rows.map((r) => [r.stripe_session_id, r.status])).toEqual([["cs_test_2", "open"]]);
    expect(liveOpen().map((s) => s.id)).toEqual(["cs_test_2"]);
  });

  it("PAY-10 still holds after the recovery: the next click reuses the one live session", async () => {
    state.failStore = 1;
    await createInvoiceCheckout(base).catch(() => null);
    const a = await createInvoiceCheckout(base);
    const b = await createInvoiceCheckout(base);
    expect(b).toBe(a);
    expect(state.n).toBe(2);
    expect(liveOpen()).toHaveLength(1);
  });

  it("concurrent clicks converge on one session (numbered keys, not random)", async () => {
    const [a, b] = await Promise.all([createInvoiceCheckout(base), createInvoiceCheckout(base)]);
    expect(b).toBe(a);
    expect(state.n).toBe(1);
    expect(liveOpen()).toHaveLength(1);
  });

  it("a stored session that expired at Stripe is replaced with a fresh key, not replayed", async () => {
    const a = await createInvoiceCheckout(base);
    state.stripe.get("cs_test_1")!.status = "expired";
    const b = await createInvoiceCheckout(base);
    expect(b).not.toBe(a);
    expect(b).toBe("https://checkout.stripe.test/cs_test_2");
    expect(state.keys.at(-1)).toMatch(/-a1$/);
    expect(state.rows.find((r) => r.stripe_session_id === "cs_test_1")?.status).toBe("expired");
    expect(liveOpen().map((s) => s.id)).toEqual(["cs_test_2"]);
  });

  it("a replayed session that completed meanwhile blocks a second payment (not swallowed by the fallback)", async () => {
    state.failStore = 1;
    await createInvoiceCheckout(base).catch(() => null);
    // Paid in the short window before it was expired (synthetic).
    Object.assign(state.stripe.get("cs_test_1")!, { status: "complete", payment_status: "paid" });
    await expect(createInvoiceCheckout(base)).rejects.toBeInstanceOf(CheckoutRefused);
    expect(state.n).toBe(1);
  });
});
