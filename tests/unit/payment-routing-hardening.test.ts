import { beforeEach, describe, expect, it, vi } from "vitest";

// Payment routing hardening (security review of the entity routing, migration
// 20250420108900): autopay never charges a bank-only invoice (S1), a refused
// checkout row is fatal (S2), CSV negatives stay numbers (N3), report error
// codes (N2). Synthetic data only.

const state = vi.hoisted(() => ({
  online: {} as Record<string, string | null>,
  rpc: [] as { fn: string; args: Record<string, unknown> }[],
  upsertError: null as { message: string } | null,
  created: [] as Record<string, unknown>[],
  expired: [] as string[],
  intents: 0,
  explicitFails: false,
  notices: [] as string[],
  setupSessions: 0,
  family: { instalmentPlans: [] as unknown[], recurring: [] as unknown[] },
}));

vi.mock("next/headers", () => ({ headers: async () => new Headers() }));
vi.mock("next/cache", () => ({ revalidatePath: () => undefined }));
vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    rpc: async (fn: string, args: Record<string, unknown>) => {
      state.rpc.push({ fn, args });
      if (fn === "invoice_online_account") return { data: state.online[String(args.p_invoice)] ?? null, error: null };
      return { data: 0, error: null };
    },
    from: () => {
      const chain: Record<string, unknown> = {};
      Object.assign(chain, {
        select: () => chain, eq: () => chain, update: () => chain, in: () => chain,
        upsert: async () => ({ error: state.upsertError }),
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
    checkout: {
      sessions: {
        create: async (params: Record<string, unknown>) => {
          if (state.explicitFails && params.payment_method_types) throw new Error("payment method not activated");
          state.created.push(params);
          return { id: `cs_test_${state.created.length}`, url: `https://checkout.stripe.test/${state.created.length}`, expires_at: Math.floor(Date.now() / 1000) + 3600 };
        },
        expire: async (id: string) => { state.expired.push(id); return { id, status: "expired" }; },
        retrieve: async (id: string) => ({ id, status: "open", url: "https://checkout.stripe.test/x" }),
      },
    },
    paymentIntents: { create: async () => { state.intents += 1; return { id: "pi_test_1", status: "succeeded", client_secret: "s" }; } },
    customers: { create: async () => ({ id: "cus_test_1" }) },
  }),
};
  return { ...m, getStripeForOrg: async () => m.getStripe() };
});
vi.mock("@/lib/plans/db", () => ({
  plansAdminDb: () => ({
    rpc: async (fn: string, args: Record<string, unknown>) => {
      state.rpc.push({ fn, args });
      if (fn === "autopay_begin_charge") {
        return { data: { charge_id: "ch-1", attempt: 1, idempotency_key: "autopay:i:1", amount: 100, currency: "CHF", family_id: "fam-1",
          installment_id: args.p_installment, invoice_id: "inv_sarl", invoice_number: "SYN-1", seq: 1, plan_kind: "installments",
          installment_count: 2, customer_id: "cus_1", payment_method_id: "pm_1" }, error: null };
      }
      if (fn === "autopay_charge_result") return { data: { transitioned: true }, error: null };
      return { data: null, error: null };
    },
    from: () => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: null }) }) }) }) }),
  }),
  plansDb: async () => ({
    rpc: async (fn: string) => { state.rpc.push({ fn, args: {} }); return { data: { mandate_id: "m-1", customer_id: null }, error: null }; },
    from: (table: string) => {
      const rows = table === "family_members" ? [{ family_id: FAMILY }] : [{ id: FAMILY }];
      const chain: Record<string, unknown> = {};
      Object.assign(chain, { select: () => chain, eq: () => chain, in: () => chain, then: (res: (v: unknown) => unknown) => res({ data: rows, error: null }) });
      return chain;
    },
  }),
}));
vi.mock("@/lib/plans/notify", () => ({ notifyFamily: async (_o: string, _f: string, kind: string) => { state.notices.push(kind); return 1; } }));
vi.mock("@/lib/upgrades/server", () => ({ hasFeature: async () => true, assertFeature: async () => undefined }));
vi.mock("@/lib/plans/settings", () => ({
  orgTimeZone: async () => "Europe/Zurich",
  loadPlanSettings: async () => ({ autopayEnabled: true, mandateVersion: "1" }),
}));
vi.mock("@/lib/plans/data", () => ({
  clubToday: async () => "2027-01-10",
  getFamilyPlans: async () => state.family,
}));
vi.mock("@/lib/auth/get-user", () => ({
  getSessionUser: async () => ({ id: "00000000-0000-0000-0000-0000000000f4", orgId: ORG, roles: ["parent"], email: "parent@example.test" }),
}));
vi.mock("@/lib/i18n/server", () => {
  const t = Object.assign((k: string) => k, { dynamic: (k: string) => k });
  return { getTranslations: async () => t };
});

const ORG = "00000000-0000-0000-0000-00000000000a";
const FAMILY = "00000000-0000-0000-0000-000000000061";
const swiss = {
  creditorName: "Synthetic Club", creditorStreet: "Rue Test", creditorBuilding: "1", creditorZip: "1000", creditorCity: "Lausanne",
  creditorCountry: "CH", iban: "", qrIban: "", twintNumber: "", referenceType: "QRR" as const, referencePrefix: "",
};
const profile = {
  orgId: ORG, name: "Synthetic Club", country: "CH", region: "CH", currency: "CHF",
  settings: { stripe: { account_id: "acct_sarl", charges_enabled: true } },
  stripeAccountId: "acct_sarl", stripeReady: true, taxLabel: "VAT", swiss,
};
vi.mock("@/lib/payments/settings", async (orig) => ({
  ...(await orig<typeof import("@/lib/payments/settings")>()),
  getOrgPaymentProfile: async () => profile,
}));

const { chargeOne } = await import("@/lib/plans/cron");
const { chargeOffSession, createAutopaySetupSession } = await import("@/lib/plans/autopay");
const { CheckoutRefused, createInvoiceCheckout } = await import("@/lib/stripe-connect");
const { startAutopaySetup } = await import("@/lib/actions/plans");
const { toCsv } = await import("@/lib/sportsops/csv");
const { entityCsv, entityReportErrorCode, toEntityRows } = await import("@/lib/finance/entity-report");
const { openPlanInvoiceIds, planPaysOnline } = await import("@/lib/plans/routing");
const { routeProfile } = await import("@/lib/payments/entity-routing");

type P = Parameters<typeof chargeOne>[0];
const sum = () => ({ orgs: 0, invoices: 0, reminders: 0, charges: 0, failed: 0, overdue: 0, expiring: 0, errors: 0 });
const methods = [
  { key: "card", label: "Card", via: "stripe", stripeType: "card", delayedSettlement: false },
  { key: "twint", label: "TWINT", via: "stripe", stripeType: "twint", delayedSettlement: false },
] as unknown as Parameters<typeof createInvoiceCheckout>[0]["methods"];
const plan = (over: Record<string, unknown>) => ({
  kind: "installments", rawStatus: "active", invoiceId: "inv_assoc", familyId: FAMILY,
  instalments: [{ invoiceId: "inv_assoc", outstanding: 100, status: "upcoming" }], ...over,
});

beforeEach(() => {
  state.online = { inv_sarl: "acct_sarl", inv_assoc: null };
  state.rpc.length = 0;
  state.upsertError = null;
  state.created.length = 0;
  state.expired.length = 0;
  state.intents = 0;
  state.explicitFails = false;
  state.notices.length = 0;
  state.family = { instalmentPlans: [], recurring: [] };
  vi.stubEnv("AUTOPAY_ENABLED", "true");
});

describe("S1 autopay follows the entity route", () => {
  it("chargeOne skips a bank-only (association) instalment: nothing claimed, no Stripe call", async () => {
    const out = await chargeOne(profile as unknown as P, { installment_id: "i-assoc", due_date: "2027-01-10", invoice_id: "inv_assoc" }, "2027-01-10", sum());
    expect(out).toBe("bank_only");
    expect(state.rpc.some((c) => c.fn === "autopay_begin_charge")).toBe(false);
    expect(state.intents).toBe(0);
    expect(state.notices).toEqual([]);
  });

  it("chargeOne skips when the route names another account than the profile", async () => {
    state.online.inv_sarl = "acct_other";
    const out = await chargeOne(profile as unknown as P, { installment_id: "i-sarl", due_date: "2027-01-10", invoice_id: "inv_sarl" }, "2027-01-10", sum());
    expect(out).toBe("bank_only");
    expect(state.intents).toBe(0);
  });

  it("chargeOne still charges a Sàrl instalment on the club account", async () => {
    const out = await chargeOne(profile as unknown as P, { installment_id: "i-sarl", due_date: "2027-01-10", invoice_id: "inv_sarl" }, "2027-01-10", sum());
    expect(out).toBe("succeeded");
    expect(state.rpc.some((c) => c.fn === "autopay_begin_charge")).toBe(true);
    expect(state.intents).toBe(1);
  });

  it("chargeOffSession re-checks the route and never charges a bank-only invoice", async () => {
    const r = await chargeOffSession({
      profile: profile as unknown as P, chargeId: "c", idempotencyKey: "k", amount: 100, currency: "CHF",
      customerId: "cus_1", paymentMethodId: "pm_1", invoiceId: "inv_assoc", installmentId: "i", description: "d",
    });
    expect(r).toMatchObject({ outcome: "failed", code: "entity_offline_only" });
    expect(state.intents).toBe(0);
  });

  it("a card is never saved on a bank-only or platform profile", async () => {
    const offline = routeProfile(profile as unknown as P, null);
    await expect(createAutopaySetupSession({ profile: offline, mandateId: "m", familyId: FAMILY, customerId: null, email: null, returnPath: "/parent/payment-plans" }))
      .rejects.toThrow(/ENTITY_OFFLINE_ONLY/);
    expect(state.created).toHaveLength(0);
  });

  it("startAutopaySetup refuses a family whose plans are all bank-only (association)", async () => {
    vi.stubEnv("STRIPE_SECRET_KEY", "sk_test_synthetic");
    state.family = { instalmentPlans: [plan({})], recurring: [] };
    const r = await startAutopaySetup(FAMILY, true);
    expect(r).toEqual({ ok: false, error: "plans.errors.AUTOPAY_BANK_ONLY" });
    expect(state.rpc.some((c) => c.fn === "autopay_start_setup")).toBe(false);
    expect(state.created).toHaveLength(0);
  });

  it("startAutopaySetup opens the setup on the club account for a family with a Sàrl plan", async () => {
    state.family = { instalmentPlans: [plan({}), plan({ invoiceId: "inv_sarl", instalments: [{ invoiceId: "inv_sarl", outstanding: 50, status: "upcoming" }] })], recurring: [] };
    const r = await startAutopaySetup(FAMILY, true);
    expect(r).toMatchObject({ ok: true });
    expect(state.created).toHaveLength(1);
    expect(state.created[0]).toMatchObject({ mode: "setup" });
  });

  it("plan helpers: only open plan invoices count, and pay buttons only for routed instalment plans", () => {
    const ids = openPlanInvoiceIds([
      plan({}),
      plan({ rawStatus: "cancelled", invoiceId: "inv_x", instalments: [] }),
      plan({ kind: "recurring", invoiceId: null, instalments: [{ invoiceId: "inv_r1", outstanding: 0, status: "paid" }, { invoiceId: "inv_r2", outstanding: 10, status: "due" }] }),
    ] as never);
    expect(ids.sort()).toEqual(["inv_assoc", "inv_r2"]);
    const online = new Set(["inv_sarl"]);
    expect(planPaysOnline({ kind: "installments", invoiceId: "inv_assoc" }, online)).toBe(false);
    expect(planPaysOnline({ kind: "installments", invoiceId: "inv_sarl" }, online)).toBe(true);
  });
});

describe("S2 a refused checkout row is fatal", () => {
  const charge = (invoiceId: string) => ({ profile: profile as unknown as P, invoiceId, invoiceNumber: "SYN-1", currency: "CHF", amount: 100, methods });

  it("ENTITY_OFFLINE_ONLY from the session trigger: the session is expired and the checkout refused", async () => {
    state.upsertError = { message: "ENTITY_OFFLINE_ONLY: this invoice is paid by bank transfer / QR-bill only" };
    const err = await createInvoiceCheckout(charge("inv_sarl")).catch((e) => e);
    expect(err).toBeInstanceOf(CheckoutRefused);
    expect((err as InstanceType<typeof CheckoutRefused>).code).toBe("ENTITY_OFFLINE_ONLY");
    expect(state.created).toHaveLength(1); // never a second (automatic-methods) session
    expect(state.expired).toEqual(["cs_test_1"]);
  });

  it("any other store failure is fatal too: no URL is handed out", async () => {
    state.upsertError = { message: "connection reset" };
    await expect(createInvoiceCheckout(charge("inv_sarl"))).rejects.toThrow(/Could not record/);
    expect(state.expired).toEqual(["cs_test_1"]);
  });

  it("the automatic-methods session is checked the same way", async () => {
    state.explicitFails = true;
    state.upsertError = { message: "ENTITY_OFFLINE_ONLY" };
    const err = await createInvoiceCheckout(charge("inv_sarl")).catch((e) => e);
    expect((err as InstanceType<typeof CheckoutRefused>).code).toBe("ENTITY_OFFLINE_ONLY");
    expect(state.created).toHaveLength(1);
    expect(state.expired).toEqual(["cs_test_1"]);
  });

  it("stored row: exactly one session and its URL (PAY-10 unchanged)", async () => {
    const url = await createInvoiceCheckout(charge("inv_sarl"));
    expect(url).toBe("https://checkout.stripe.test/1");
    expect(state.created).toHaveLength(1);
    expect(state.expired).toEqual([]);
  });
});

describe("N3 CSV: negative amounts stay numbers", () => {
  it("plain decimals are not prefixed, formulas still are", () => {
    const csv = toCsv(["a"], [["-12.50"], ["-300"], ["12.5"], ["-1+1"], ["=SUM(A1)"], ["+41 79"], ["@x"], ["-cmd"], ["-.5"]]);
    expect(csv.split("\r\n").slice(1)).toEqual(["-12.50", "-300", "12.5", "'-1+1", "'=SUM(A1)", "'+41 79", "'@x", "'-cmd", "'-.5"]);
  });

  it("entity CSV keeps a negative credit-note total as a number", () => {
    const rows = toEntityRows([{ billing_entity_id: "e1", entity_name: "Association", accepts_online_payments: false, currency: "CHF",
      invoice_count: 1, invoiced: "100", adjusted: "-25.5", collected: 0, refunded: 0, open: "74.50" }]);
    const { headers, rows: out } = entityCsv(rows, { from: "2027-01-01", to: "2027-01-31" }, {
      entity: "E", online: "O", currency: "C", invoices: "N", invoiced: "I", adjusted: "A", collected: "Co", refunded: "R", open: "Op",
      from: "F", to: "T", yes: "Y", no: "N", unassigned: "U" });
    const line = toCsv(headers, out).split("\r\n")[1];
    expect(line).toContain(",-25.50,");
    expect(line).not.toContain("'-");
  });
});

describe("N2 finance report error codes", () => {
  it("maps database errors to translatable codes", () => {
    expect(entityReportErrorCode("NOT_AUTHORIZED")).toBe("NOT_AUTHORIZED");
    expect(entityReportErrorCode("ERROR: INVALID_RANGE")).toBe("INVALID_RANGE");
    expect(entityReportErrorCode("relation does not exist")).toBe("generic");
    expect(entityReportErrorCode(undefined)).toBe("generic");
  });
});
