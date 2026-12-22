import { beforeEach, describe, expect, it, vi } from "vitest";

// PAY-10 integration: createInvoiceCheckout with a stateful session store and a
// fake Stripe. Synthetic ids only.
type Row = Record<string, unknown>;
const state = vi.hoisted(() => ({
  rows: [] as Row[],
  stripe: new Map<string, { id: string; url: string; status: string; payment_status: string; amount_total: number; created: number; expires_at: number }>(),
  creates: [] as { params: Record<string, unknown>; opts: Record<string, unknown> }[],
  expired: [] as string[],
  n: 0,
}));

vi.mock("next/headers", () => ({ headers: async () => new Headers({ host: "club.example.test" }) }));
vi.mock("@/lib/tenant/return-origin", () => ({ orgReturnOrigin: async () => "https://club.example.test" }));
vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    // Entity routing (20250420108500): the invoice is routed to the club's own account.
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
        create: async (params: Record<string, unknown>, opts: Record<string, unknown>) => {
          state.creates.push({ params, opts });
          const id = `cs_test_${++state.n}`;
          const s = { id, url: `https://checkout.stripe.test/${id}`, status: "open", payment_status: "unpaid",
            amount_total: Number((params.line_items as { price_data: { unit_amount: number } }[])[0].price_data.unit_amount),
            created: Math.floor(Date.now() / 1000), expires_at: Number(params.expires_at) };
          state.stripe.set(id, s);
          return s;
        },
        retrieve: async (id: string) => { const s = state.stripe.get(id); if (!s) throw new Error("no such session"); return s; },
        expire: async (id: string) => {
          const s = state.stripe.get(id)!;
          if (s.status !== "open") throw new Error("session not open");
          s.status = "expired"; state.expired.push(id); return s;
        },
      },
    },
  }),
};
  return { ...m, getStripeForOrg: async () => m.getStripe() };
});

const { createInvoiceCheckout, CheckoutRefused } = await import("@/lib/stripe-connect");

const ORG = "00000000-0000-0000-0000-00000000000a";
const profile = {
  orgId: ORG, name: "Synthetic Club", country: "CH", region: "CH", currency: "CHF",
  settings: { stripe: { account_id: "acct_club", charges_enabled: true } }, stripeAccountId: "acct_club", stripeReady: true, taxLabel: "VAT", swiss: {},
} as unknown as Parameters<typeof createInvoiceCheckout>[0]["profile"];
const methods = [{ key: "twint", label: "TWINT", via: "stripe", stripeType: "twint", delayedSettlement: false }] as Parameters<typeof createInvoiceCheckout>[0]["methods"];
const base = { profile, invoiceId: "inv-1", invoiceNumber: "DL-2026-0231", currency: "CHF", methods, customerEmail: "payer@example.test" };

describe("createInvoiceCheckout: one payable session per invoice (PAY-10)", () => {
  beforeEach(() => {
    state.rows.length = 0; state.stripe.clear(); state.creates.length = 0; state.expired.length = 0; state.n = 0;
  });

  it("two clicks / two tabs give the same session", async () => {
    const a = await createInvoiceCheckout({ ...base, amount: 1490 });
    const b = await createInvoiceCheckout({ ...base, amount: 1490 });
    expect(b).toBe(a);
    expect(state.creates).toHaveLength(1);
    expect(state.rows).toHaveLength(1);
    const { params, opts } = state.creates[0];
    expect(opts.idempotencyKey).toMatch(/^cs-inv-1-full-149000-CHF-\d+-types-[0-9a-f]{8}$/);
    expect(opts.stripeAccount).toBe("acct_club");
    expect(typeof params.expires_at).toBe("number");
  });

  it("a different amount expires the old session before creating a new one", async () => {
    await createInvoiceCheckout({ ...base, amount: 1490 });
    const b = await createInvoiceCheckout({ ...base, amount: 490 });
    expect(state.expired).toEqual(["cs_test_1"]);
    expect(b).toBe("https://checkout.stripe.test/cs_test_2");
    expect(state.rows.find((r) => r.stripe_session_id === "cs_test_1")?.status).toBe("expired");
    expect(state.stripe.get("cs_test_1")?.status).toBe("expired");
  });

  it("a completed (not yet booked) session blocks a second payment", async () => {
    await createInvoiceCheckout({ ...base, amount: 1490 });
    Object.assign(state.stripe.get("cs_test_1")!, { status: "complete", payment_status: "paid" });
    await expect(createInvoiceCheckout({ ...base, amount: 1490 })).rejects.toBeInstanceOf(CheckoutRefused);
    expect(state.creates).toHaveLength(1);
    expect(state.rows[0].status).toBe("complete");
  });

  it("an expired session is replaced", async () => {
    await createInvoiceCheckout({ ...base, amount: 1490 });
    state.stripe.get("cs_test_1")!.status = "expired";
    const b = await createInvoiceCheckout({ ...base, amount: 1490 });
    expect(b).toBe("https://checkout.stripe.test/cs_test_2");
  });

  it("refuses when nothing is due and when the club has no connected account", async () => {
    await expect(createInvoiceCheckout({ ...base, amount: 0 })).rejects.toMatchObject({ code: "NOTHING_DUE" });
    vi.stubEnv("STRIPE_CONNECT_REQUIRED", "");
    vi.stubEnv("STRIPE_SECRET_KEY", "sk_live_synthetic");
    const noAccount = { ...profile, stripeAccountId: null } as typeof profile;
    await expect(createInvoiceCheckout({ ...base, profile: noAccount, amount: 10 })).rejects.toMatchObject({ code: "CONNECT_REQUIRED" });
    vi.stubEnv("STRIPE_CONNECT_REQUIRED", "false");
    await expect(createInvoiceCheckout({ ...base, profile: noAccount, amount: 10 })).rejects.toMatchObject({ code: "CONNECT_REQUIRED" });
    vi.unstubAllEnvs();
    expect(state.creates).toHaveLength(0);
  });
});
