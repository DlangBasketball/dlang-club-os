import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { fakeSupabase, type FakeDb } from "./fixtures/fake-supabase";

/**
 * Read-only gating through org_entitlements (roadmap N22), synthetic data:
 *   * getOrgEntitlements(): flag off = no RPC and full access; flag on = the
 *     database row (org_entitlements) decides; deploy-order fallback when the
 *     RPC does not exist yet = nothing gated;
 *   * a read-only club cannot create invoices or registrations through the
 *     server actions (translated error, no insert), and works again when paid.
 * The database write guard (trigger) is proven in tests/db/saas_billing.sql.
 */

const ORG = "dddddddd-0000-4000-8000-0000000000d1";
const FAMILY = "dddddddd-0000-4000-8000-0000000000f1";
type EntRow = { access: string; reason: string; can_write: boolean; enforced: boolean };

const state: { db: FakeDb; ent: EntRow | null; rpcError: { code: string; message: string } | null; rpcCalls: string[] } = {
  db: fakeSupabase({}),
  ent: null,
  rpcError: null,
  rpcCalls: [],
};

function client() {
  const base = state.db.client;
  return {
    from: base.from,
    rpc: async (fn: string, args?: Record<string, unknown>) => {
      state.rpcCalls.push(fn);
      if (fn === "org_entitlements") {
        if (state.rpcError) return { data: null, error: state.rpcError };
        return {
          data: state.ent ? [{ org_id: args?.p_org, plan_code: "club", status: "past_due", billing_source: "stripe", trial_ends_at: null, trial_days_left: null,
            past_due_since: null, grace_ends_at: null, suspends_at: null, live: true, ...state.ent }] : [],
          error: null,
        };
      }
      if (fn === "create_manual_invoice") return { data: { invoice_id: "inv-1" }, error: null };
      return { data: null, error: null };
    },
  };
}

vi.mock("@/lib/supabase/admin", () => ({ createAdminClient: () => client() }));
vi.mock("@/lib/supabase/server", () => ({ createClient: async () => client() }));
vi.mock("@/lib/auth/get-user", () => ({
  getSessionUser: async () => ({ id: "u-admin", orgId: ORG, roles: ["admin"], email: null, fullName: null, onboardingCompleted: true }),
}));
vi.mock("@/lib/people/server", async (orig) => ({
  ...(await orig<Record<string, unknown>>()),
  requireRole: async () => ({ me: { id: "u-admin", orgId: ORG, roles: ["admin"] }, t: Object.assign((k: string) => k, { dynamic: (k: string) => k }) }),
}));
vi.mock("@/lib/i18n/server", () => ({
  getI18n: async () => ({ t: Object.assign((k: string) => k, { dynamic: (k: string) => k }), f: {}, ctx: {} }),
  getTranslations: async () => Object.assign((k: string) => k, { dynamic: (k: string) => k }),
  getLocaleContext: async () => ({ currency: "CHF", locale: "en" }),
}));
vi.mock("next/cache", () => ({ revalidatePath: () => undefined, revalidateTag: () => undefined }));
vi.mock("next/navigation", () => ({
  redirect: (url: string) => {
    throw new Error(`REDIRECT:${url}`);
  },
  notFound: () => {
    throw new Error("NOT_FOUND");
  },
}));

const { getOrgEntitlements, orgCanWrite, assertOrgWritable, OrgReadOnlyError } = await import("@/lib/platform/org-entitlements");
const { createInvoice } = await import("@/lib/actions/invoice");
const { createRegistration } = await import("@/lib/actions/registration");

const invoiceInput = {
  family_id: FAMILY,
  activity: "camp",
  items: [{ description: "Camp week", quantity: 1, unit_price_chf: 100 }],
} as unknown as Parameters<typeof createInvoice>[0];

const saved = process.env.PLATFORM_BILLING_ENABLED;
beforeEach(() => {
  state.db = fakeSupabase({ subscriptions: [], organizations: [{ id: ORG, suspended_at: null }], athletes: [], registrations: [] });
  state.ent = null;
  state.rpcError = null;
  state.rpcCalls = [];
  process.env.PLATFORM_BILLING_ENABLED = "true";
});
afterEach(() => {
  if (saved === undefined) delete process.env.PLATFORM_BILLING_ENABLED;
  else process.env.PLATFORM_BILLING_ENABLED = saved;
});

describe("getOrgEntitlements", () => {
  it("flag off: full access without asking the database", async () => {
    process.env.PLATFORM_BILLING_ENABLED = "false";
    state.ent = { access: "read_only", reason: "past_due", can_write: false, enforced: true };
    const s = await getOrgEntitlements(ORG);
    expect(s).toMatchObject({ access: "full", canWrite: true, enforced: false });
    expect(state.rpcCalls).toEqual([]);
  });

  it("flag on: org_entitlements decides (read-only blocks writes)", async () => {
    state.ent = { access: "read_only", reason: "past_due", can_write: false, enforced: true };
    expect(await orgCanWrite(ORG)).toBe(false);
    await expect(assertOrgWritable(ORG)).rejects.toBeInstanceOf(OrgReadOnlyError);
    expect(state.rpcCalls).toContain("org_entitlements");
  });

  it("grace keeps writing", async () => {
    state.ent = { access: "grace", reason: "past_due", can_write: true, enforced: true };
    expect(await orgCanWrite(ORG)).toBe(true);
  });

  it("RPC missing (migration not applied yet): fallback with enforcement off", async () => {
    state.rpcError = { code: "PGRST202", message: "Could not find the function public.org_entitlements" };
    state.db.tables.subscriptions = [{ org_id: ORG, plan_code: "club", status: "canceled", trial_ends_at: null, current_period_end: null }];
    const s = await getOrgEntitlements(ORG);
    expect(s).toMatchObject({ access: "full", reason: "canceled", enforced: false, canWrite: true });
  });

  it("no org id: the action's own auth check decides", async () => {
    expect(await orgCanWrite(null)).toBe(true);
  });
});

describe("server actions refuse new records while read-only", () => {
  it("createInvoice: refused with the translated message, no RPC; allowed again when paid", async () => {
    state.ent = { access: "read_only", reason: "trial_ended", can_write: false, enforced: true };
    expect(await createInvoice(invoiceInput)).toEqual({ ok: false, error: "saasBilling.readOnlyError" });
    expect(state.rpcCalls).not.toContain("create_manual_invoice");

    state.ent = { access: "full", reason: "active", can_write: true, enforced: true };
    await expect(createInvoice(invoiceInput)).rejects.toThrow("REDIRECT:/admin/invoices/inv-1");
    expect(state.rpcCalls).toContain("create_manual_invoice");
  });

  it("createRegistration: refused while suspended, before any lookup", async () => {
    state.ent = { access: "suspended", reason: "past_due", can_write: false, enforced: true };
    const res = await createRegistration({ athleteId: "dddddddd-0000-4000-8000-0000000000a1", programId: "dddddddd-0000-4000-8000-0000000000b1", status: "confirmed" } as never);
    expect(res).toEqual({ ok: false, error: "saasBilling.readOnlyError" });
    expect(state.db.queries.filter((q) => q.table === "athletes")).toHaveLength(0);
  });

  it("createRegistration: a writable club gets past the billing gate", async () => {
    state.ent = { access: "full", reason: "trial", can_write: true, enforced: true };
    const res = await createRegistration({ athleteId: "dddddddd-0000-4000-8000-0000000000a1", programId: "dddddddd-0000-4000-8000-0000000000b1", status: "confirmed" } as never);
    expect(res).toEqual({ ok: false, error: "editPeople.errors.notFound" }); // the next check (no such athlete)
  });
});
