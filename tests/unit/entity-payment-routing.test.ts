import { beforeEach, describe, expect, it, vi } from "vitest";

// Entity payment routing (founder decision 2026-12-22): one Stripe account (the
// academy Sàrl); association invoices are bank / QR-bill only. Synthetic data.

const state = vi.hoisted(() => ({
  online: null as string | null,
  rpcCalls: [] as { fn: string; args: Record<string, unknown> }[],
  created: 0,
  intents: 0,
}));

vi.mock("next/headers", () => ({ headers: async () => new Headers() }));
vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    rpc: async (fn: string, args: Record<string, unknown>) => {
      state.rpcCalls.push({ fn, args });
      if (fn === "invoice_online_account") return { data: state.online, error: null };
      return { data: 0, error: null };
    },
    from: () => {
      const chain: Record<string, unknown> = {};
      Object.assign(chain, {
        select: () => chain, eq: () => chain, update: () => chain,
        upsert: async () => ({ error: null }),
        maybeSingle: async () => ({ data: { slug: "club", custom_domain: null }, error: null }),
        then: (res: (v: unknown) => unknown) => res({ data: [], error: null }),
      });
      return chain;
    },
  }),
}));
vi.mock("@/lib/stripe", () => {
  const m = {
  getStripe: () => ({
    checkout: { sessions: { create: async () => { state.created += 1; return { id: `cs_test_${state.created}`, url: "https://checkout.stripe.test/s", expires_at: Math.floor(Date.now() / 1000) + 3600 }; } } },
    paymentIntents: { create: async () => { state.intents += 1; return { id: "pi_test_1", client_secret: "pi_test_1_secret" }; } },
  }),
};
  return { ...m, getStripeForOrg: async () => m.getStripe() };
});

const { routeProfile } = await import("@/lib/payments/entity-routing");
const { methodsForInvoice } = await import("@/lib/payments/settings");
const { CheckoutRefused, assertClubAccount, createInvoiceCheckout, createInvoicePaymentIntent } = await import("@/lib/stripe-connect");
const { reminderPayment, reminderPaymentRow } = await import("@/lib/accounting/reminder-payment");
const { entityCsv, entityTotals, toEntityRows } = await import("@/lib/finance/entity-report");

const ORG = "00000000-0000-0000-0000-00000000000a";
const swiss = {
  creditorName: "Synthetic Club", creditorStreet: "Rue Test", creditorBuilding: "1", creditorZip: "1000", creditorCity: "Lausanne",
  creditorCountry: "CH", iban: "", qrIban: "", twintNumber: "+41 79 123 45 67", referenceType: "QRR" as const, referencePrefix: "",
};
const profile = {
  orgId: ORG, name: "Synthetic Club", country: "CH", region: "CH", currency: "CHF",
  settings: { stripe: { account_id: "acct_sarl", charges_enabled: true }, twint_number: "+41 79 123 45 67" },
  stripeAccountId: "acct_sarl", stripeReady: true, taxLabel: "VAT", swiss,
} as unknown as Parameters<typeof routeProfile>[0];
const methods = [
  { key: "card", label: "Card", via: "stripe", stripeType: "card", delayedSettlement: false },
  { key: "twint", label: "TWINT", via: "stripe", stripeType: "twint", delayedSettlement: false },
] as unknown as Parameters<typeof createInvoiceCheckout>[0]["methods"];
const charge = (invoiceId: string) => ({ profile, invoiceId, invoiceNumber: "CLUB-2026-0001", currency: "CHF", amount: 490, methods });

beforeEach(() => {
  state.online = null;
  state.rpcCalls.length = 0;
  state.created = 0;
  state.intents = 0;
});

describe("routeProfile", () => {
  it("keeps card / TWINT when the invoice is routed to the club account", () => {
    const p = routeProfile(profile, "acct_sarl");
    expect(p.offlineOnly).toBe(false);
    expect(p.stripeAccountId).toBe("acct_sarl");
    expect(methodsForInvoice(p, "CHF", { ...swiss, iban: "CH9300762011623852957" }).some((m) => m.via === "stripe")).toBe(true);
  });

  it("association invoice (no online account): bank / QR-bill only, no TWINT number", () => {
    const p = routeProfile(profile, null);
    expect(p.offlineOnly).toBe(true);
    expect(p.stripeReady).toBe(false);
    const m = methodsForInvoice(p, "CHF", { ...swiss, iban: "CH9300762011623852957" });
    expect(m.filter((x) => x.via === "stripe")).toEqual([]);
    expect(m.some((x) => x.key === "twint")).toBe(false);
    expect(m.some((x) => x.key === "bank_transfer" || x.key === "qr_bill")).toBe(true);
  });

  it("an account other than the club's connected account is never used", () => {
    expect(routeProfile(profile, "acct_other").offlineOnly).toBe(true);
    expect(routeProfile({ ...profile, stripeAccountId: null }, "acct_sarl").offlineOnly).toBe(true);
  });

  it("assertClubAccount refuses an offline-only invoice even with the test-mode platform fallback", () => {
    vi.stubEnv("STRIPE_CONNECT_REQUIRED", "false");
    vi.stubEnv("STRIPE_SECRET_KEY", "sk_test_synthetic");
    expect(() => assertClubAccount(routeProfile({ ...profile, stripeAccountId: null }, null))).toThrow(CheckoutRefused);
    expect(() => assertClubAccount(routeProfile(profile, null))).toThrow(/ENTITY_OFFLINE_ONLY/);
    vi.unstubAllEnvs();
  });
});

describe("server-side refusal (checkout and PaymentIntent)", () => {
  it("refuses a Checkout session for an association invoice and never calls Stripe", async () => {
    state.online = null;
    const err = await createInvoiceCheckout(charge("inv_assoc")).catch((e) => e);
    expect(err).toBeInstanceOf(CheckoutRefused);
    expect((err as InstanceType<typeof CheckoutRefused>).code).toBe("ENTITY_OFFLINE_ONLY");
    expect(state.created).toBe(0);
    // The route is looked up for this invoice and org, whatever profile the caller passed.
    expect(state.rpcCalls).toContainEqual({ fn: "invoice_online_account", args: { p_invoice: "inv_assoc", p_org: ORG } });
  });

  it("refuses a PaymentIntent for an association invoice", async () => {
    const err = await createInvoicePaymentIntent(charge("inv_assoc")).catch((e) => e);
    expect((err as InstanceType<typeof CheckoutRefused>).code).toBe("ENTITY_OFFLINE_ONLY");
    expect(state.intents).toBe(0);
  });

  it("creates exactly one Checkout session for an academy invoice on the club account", async () => {
    state.online = "acct_sarl";
    const url = await createInvoiceCheckout(charge("inv_sarl"));
    expect(url).toBe("https://checkout.stripe.test/s");
    expect(state.created).toBe(1);
  });
});

describe("reminder payment text follows the entity", () => {
  const t = (k: string, p?: Record<string, string | number>) => `${k}${p ? JSON.stringify(p) : ""}`;
  const assocSnapshot = { name: "Synthetic Association", street: "Rue A", building_number: "1", postal_code: "1000", city: "Lausanne", country: "CH", iban: "CH9300762011623852957" };

  it("online entity -> pay by card / TWINT", () => {
    const p = reminderPayment({ online: true, club: swiss, snapshot: assocSnapshot, reference: null, invoiceNumber: "CLUB-2026-0001" });
    expect(reminderPaymentRow(p, t).value).toBe("accounting.email.payOnline");
  });

  it("association -> bank / QR-bill with its own IBAN and the RF reference of a QRR invoice", () => {
    const p = reminderPayment({ online: false, club: swiss, snapshot: assocSnapshot, reference: "210000000003139471430009017", invoiceNumber: "CLUB-2026-0001" });
    expect(p).toMatchObject({ kind: "bank", creditor: "Synthetic Association", iban: "CH93 0076 2011 6238 5295 7" });
    expect((p as { reference: string }).reference.startsWith("RF")).toBe(true);
    expect(reminderPaymentRow(p, t).value).toContain("accounting.email.payBank");
  });

  it("no usable account -> contact the club (never a sample IBAN)", () => {
    const p = reminderPayment({ online: false, club: swiss, snapshot: { ...assocSnapshot, iban: "CH4431999123000889012" }, reference: null, invoiceNumber: "X" });
    expect(p.kind).toBe("contact");
  });
});

describe("finance per entity (PAY-19)", () => {
  const rows = toEntityRows([
    { billing_entity_id: "e1", entity_name: "Association", accepts_online_payments: false, currency: "chf", invoice_count: 4, invoiced: "4700.00", adjusted: "-100", collected: "1000.10", refunded: 0, open: "3600.00" },
    { billing_entity_id: "e2", entity_name: "Academy", accepts_online_payments: true, currency: "CHF", invoice_count: 2, invoiced: 6000, adjusted: 0, collected: "0.20", refunded: "10", open: 0 },
    { billing_entity_id: null, entity_name: "", accepts_online_payments: null, currency: "EUR", invoice_count: 1, invoiced: 50, adjusted: 0, collected: 0, refunded: 0, open: 50 },
  ]);

  it("entity totals sum exactly to the club total per currency", () => {
    const tot = entityTotals(rows);
    expect(tot).toEqual([
      { currency: "CHF", invoiceCount: 6, invoiced: 10700, adjusted: -100, collected: 1000.3, refunded: 10, open: 3600 },
      { currency: "EUR", invoiceCount: 1, invoiced: 50, adjusted: 0, collected: 0, refunded: 0, open: 50 },
    ]);
  });

  it("CSV has one row per entity and currency, plain decimals, unassigned label", () => {
    const l = { entity: "Entity", online: "Online", currency: "Cur", invoices: "N", invoiced: "Inv", adjusted: "Adj", collected: "Col", refunded: "Ref", open: "Open", from: "From", to: "To", yes: "yes", no: "no", unassigned: "Unassigned" };
    const csv = entityCsv(rows, { from: "2026-01-01", to: "2026-12-31" }, l);
    expect(csv.headers).toHaveLength(11);
    expect(csv.rows[0]).toEqual(["2026-01-01", "2026-12-31", "Association", "no", "CHF", 4, "4700.00", "-100.00", "1000.10", "0.00", "3600.00"]);
    expect(csv.rows[2]![2]).toBe("Unassigned");
  });
});
