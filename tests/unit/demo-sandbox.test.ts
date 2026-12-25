import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Demo sandbox clubs (roadmap N21): the hard guards in the dispatch layer.
// A demo club sends no real e-mail or push, never gets a live Stripe client,
// is never billed by the platform and is left out of platform revenue.
// The SQL side (is_demo platform-only, reset never touches a real club, no
// dunning, no usage snapshot) is in tests/db/demo_sandbox.sql. Synthetic data.

const state = vi.hoisted(() => ({ demo: new Set<string>(), fail: false, lookups: 0 }));

vi.mock("@/lib/demo/guard", () => ({
  isDemoOrg: async (orgId: string | null | undefined) => {
    state.lookups += 1;
    if (state.fail) throw new Error("db down");
    return Boolean(orgId && state.demo.has(orgId));
  },
  demoOrgIds: async () => new Set(state.demo),
}));

const pushState = vi.hoisted(() => ({ sent: 0 }));
vi.mock("@/lib/push/webpush", () => ({
  vapidFromEnv: () => ({ publicKey: "pk", privateKey: "sk", subject: "mailto:ops@example.com" }),
  sendWebPush: async () => { pushState.sent += 1; return { ok: true, status: 201 }; },
}));
vi.mock("@/lib/family/db", () => ({
  familyAdminDb: () => {
    const chain: Record<string, unknown> = {};
    Object.assign(chain, {
      select: () => chain, eq: () => chain, update: () => chain, delete: () => chain,
      in: async () => ({ data: [{ id: "s1", profile_id: "p1", endpoint: "https://push.example.test/1", p256dh: "k", auth_secret: "a", failure_count: 0 }], error: null }),
    });
    return { from: () => chain };
  },
}));

const DEMO = "0de31000-0000-4000-a000-000000000000";
const REAL = "00000000-0000-0000-0000-00000000000a";

const policy = await import("@/lib/demo/policy");
const { sendEmail, emailLogStatus, emailLogError } = await import("@/lib/email/resend");
const { deliverPush } = await import("@/lib/push/send");
const { getStripeForOrg, getStripe } = await import("@/lib/stripe");
const { runDemoReset } = await import("@/lib/demo/reset");
const { summarizeMrr } = await import("@/lib/platform/mrr");
const { createCheckoutSession } = await import("@/lib/platform/billing");
const access = await import("@/lib/platform/demo-access");

beforeEach(() => {
  state.demo = new Set([DEMO]);
  state.fail = false;
  state.lookups = 0;
  pushState.sent = 0;
});
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe("policy (pure)", () => {
  it("recognises live and test Stripe keys", () => {
    expect(policy.isLiveStripeKey("sk_live_abc")).toBe(true);
    expect(policy.isLiveStripeKey("rk_live_abc")).toBe(true);
    expect(policy.isLiveStripeKey("sk_test_abc")).toBe(false);
    expect(policy.isTestStripeKey("sk_test_abc")).toBe(true);
    expect(policy.isTestStripeKey(null)).toBe(false);
  });

  it("a demo club only ever gets a test key", () => {
    expect(policy.stripeKeyFor({ isDemo: false, mainKey: "sk_live_main" })).toBe("sk_live_main");
    expect(policy.stripeKeyFor({ isDemo: true, mainKey: "sk_live_main" })).toBeNull();
    expect(policy.stripeKeyFor({ isDemo: true, mainKey: "sk_live_main", demoKey: "sk_test_demo" })).toBe("sk_test_demo");
    expect(policy.stripeKeyFor({ isDemo: true, mainKey: "sk_live_main", demoKey: "sk_live_other" })).toBeNull();
    expect(policy.stripeKeyFor({ isDemo: true, mainKey: "sk_test_main" })).toBe("sk_test_main");
    expect(policy.stripeKeyFor({ isDemo: true, mainKey: null })).toBeNull();
  });

  it("reserved demo org ids (mirrors public.is_reserved_demo_org_id)", () => {
    expect(policy.isReservedDemoOrgId(DEMO)).toBe(true);
    expect(policy.isReservedDemoOrgId("0de34000-0000-4000-a000-000000000000")).toBe(true);
    expect(policy.isReservedDemoOrgId("0de30000-0000-4000-a000-000000000000")).toBe(false);
    expect(policy.isReservedDemoOrgId("0de31001-0000-4000-a000-000000000001")).toBe(false);
    expect(policy.isReservedDemoOrgId(REAL)).toBe(false);
  });

  it("withoutDemo drops the demo clubs' rows", () => {
    expect(policy.withoutDemo([{ o: DEMO }, { o: REAL }, { o: null }], new Set([DEMO]), (r) => r.o)).toEqual([{ o: REAL }, { o: null }]);
  });
});

describe("e-mail: nothing real for a demo club", () => {
  it("suppresses the e-mail and never calls the provider", async () => {
    vi.stubEnv("RESEND_API_KEY", "re_test_dummy");
    const fetchMock = vi.fn(async () => new Response("{}", { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);
    const r = await sendEmail({ orgId: DEMO, to: "parent@example.com", subject: "Invoice", html: "<p>x</p>" });
    expect(r.suppressed).toBe(true);
    expect(r.ok).toBe(true);
    expect(emailLogStatus(r)).toBe("suppressed");
    expect(emailLogError(r)).toBe("suppressed (demo)");
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("does not send when the demo status is unknown (lookup failed); retried later", async () => {
    vi.stubEnv("RESEND_API_KEY", "re_test_dummy");
    state.fail = true;
    const fetchMock = vi.fn(async () => new Response("{}", { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);
    const r = await sendEmail({ orgId: REAL, to: "parent@example.com", subject: "Invoice", html: "<p>x</p>" });
    expect(r).toEqual({ ok: false, error: "demo-check-failed" });
    expect(emailLogStatus(r)).toBe("failed");
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("a real club still sends", async () => {
    vi.stubEnv("RESEND_API_KEY", "re_test_dummy");
    const fetchMock = vi.fn(async () => new Response(JSON.stringify({ id: "re_1" }), { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);
    const r = await sendEmail({ orgId: REAL, to: "parent@example.com", subject: "Invoice", html: "<p>x</p>" });
    expect(r).toEqual({ ok: true, id: "re_1" });
    expect(emailLogStatus(r)).toBe("sent");
    expect(fetchMock).toHaveBeenCalledOnce();
  });
});

describe("push: nothing real for a demo club", () => {
  it("sends no Web Push for a demo club", async () => {
    expect(await deliverPush(DEMO, [{ profileId: "p1", title: "t", body: "b", path: "/" }])).toBe(0);
    expect(pushState.sent).toBe(0);
  });

  it("sends nothing when the demo status is unknown", async () => {
    state.fail = true;
    expect(await deliverPush(REAL, [{ profileId: "p1", title: "t", body: "b", path: "/" }])).toBe(0);
    expect(pushState.sent).toBe(0);
  });

  it("a real club still pushes", async () => {
    expect(await deliverPush(REAL, [{ profileId: "p1", title: "t", body: "b", path: "/" }])).toBe(1);
    expect(pushState.sent).toBe(1);
  });
});

describe("Stripe: test mode only for a demo club", () => {
  it("live keys only: a demo club gets no Stripe client at all", async () => {
    vi.stubEnv("STRIPE_SECRET_KEY", "sk_live_platform_dummy");
    vi.stubEnv("STRIPE_DEMO_SECRET_KEY", "");
    expect(await getStripeForOrg(DEMO)).toBeNull();
    expect(await getStripeForOrg(REAL)).toBe(getStripe());
  });

  it("with a test key for demos, a demo club gets that test client, never the live one", async () => {
    vi.stubEnv("STRIPE_SECRET_KEY", "sk_live_platform_dummy");
    vi.stubEnv("STRIPE_DEMO_SECRET_KEY", "sk_test_demo_dummy");
    const c = await getStripeForOrg(DEMO);
    expect(c).not.toBeNull();
    expect(c).not.toBe(getStripe());
  });

  it("unknown demo status: no client (nothing can be charged)", async () => {
    vi.stubEnv("STRIPE_SECRET_KEY", "sk_live_platform_dummy");
    state.fail = true;
    expect(await getStripeForOrg(REAL)).toBeNull();
  });
});

describe("platform billing and metrics", () => {
  it("never creates a platform checkout for a demo club", async () => {
    vi.stubEnv("STRIPE_BILLING_SECRET_KEY", "sk_test_billing_dummy");
    vi.stubEnv("PLATFORM_BILLING_ENABLED", "true");
    const r = await createCheckoutSession({ orgId: DEMO, planCode: "club", interval: "month", siteUrl: "https://example.test" } as Parameters<typeof createCheckoutSession>[0]);
    expect(r).toEqual({ ok: false, status: 409, error: "Demo clubs are not billed" });
  });

  it("MRR and tenant KPIs leave the demo clubs out", () => {
    const row = (org_id: string, mrr: number, is_demo: boolean) => ({
      org_id, name: "x", slug: "x", sport: null, country: "CH", currency: "CHF", created_at: "2026-01-01", suspended_at: null,
      plan_code: "club", plan_name: "Club", status: "active" as const, billing_interval: "month" as const, trial_ends_at: null,
      current_period_end: null, stripe_customer_id: null, athletes: 10, staff: 2, max_athletes: null, max_staff: null, mrr, is_demo,
    });
    const s = summarizeMrr([row(REAL, 290, false), row(DEMO, 290, true)]);
    expect(s.tenants).toBe(1);
    expect(s.paying).toBe(1);
    expect(s.byCurrency).toEqual([{ currency: "CHF", mrr: 290, arr: 3480, paying: 1 }]);
  });
});

describe("nightly reset runner", () => {
  type Rpc = { fn: string; args: { p_org: string } };
  const fakeDb = (ids: string[], rpc: (c: Rpc) => { error: { message: string; code?: string } | null }) => {
    const calls: Rpc[] = [];
    return {
      calls,
      db: {
        from: () => ({ select: () => ({ eq: async () => ({ data: ids.map((id) => ({ id })), error: null }) }) }),
        rpc: async (fn: "demo_reset_org", args: { p_org: string }) => { calls.push({ fn, args }); return { data: {}, ...rpc({ fn, args }) }; },
      },
    };
  };

  it("resets only demo orgs in the reserved range, one call (= one transaction) per org", async () => {
    const other = "11111111-1111-4111-8111-111111111111"; // flagged is_demo by mistake: never reset
    const { db, calls } = fakeDb([DEMO, other, "0de32000-0000-4000-a000-000000000000"], () => ({ error: null }));
    const r = await runDemoReset(db);
    expect(calls.map((c) => c.args.p_org)).toEqual([DEMO, "0de32000-0000-4000-a000-000000000000"]);
    expect(r.skipped).toEqual([other]);
    expect(r.ok).toBe(true);
  });

  it("one failing org does not stop the others and is reported", async () => {
    const { db } = fakeDb([DEMO, "0de32000-0000-4000-a000-000000000000"], (c) => (c.args.p_org === DEMO ? { error: { message: "x", code: "P0001" } } : { error: null }));
    const r = await runDemoReset(db);
    expect(r.ok).toBe(false);
    expect(r.orgs).toEqual([{ orgId: DEMO, ok: false, error: "P0001" }, { orgId: "0de32000-0000-4000-a000-000000000000", ok: true }]);
  });

  it("reports when the seed script was never installed", async () => {
    const { db } = fakeDb([DEMO], () => ({ error: { message: "missing", code: "PGRST202" } }));
    const r = await runDemoReset(db);
    expect(r.installed).toBe(false);
  });
});

describe("Send demo access (draft only)", () => {
  it("picks the demo club for the lead's sport", () => {
    expect(access.demoSlugForSport("Basketball")).toBe("demo-basket");
    expect(access.demoSlugForSport("Football")).toBe("demo-fussball");
    expect(access.demoSlugForSport("Handball")).toBe("demo-volley");
    expect(access.demoSlugForSport("Swimming")).toBe("demo-tennis");
    expect(access.demoSlugForSport(null)).toBe("demo-basket");
  });

  it("drafts in the lead's language and never includes a password", () => {
    expect(access.draftLocaleFor("DE")).toBe("de");
    expect(access.draftLocaleFor("CH")).toBe("fr");
    const t = (k: string, p?: Record<string, string | number>) => `${k}${p ? JSON.stringify(p) : ""}`;
    const d = access.buildDemoAccessDraft({ t, platform: "Club OS", name: "Alex Sample", clubName: "Demo Club", url: "https://demo-basket.example.test/login", loginEmail: "demo-admin@example.com" });
    expect(d.subject).toContain("platformLeads.demoAccess.subject");
    expect(d.body).toContain("https://demo-basket.example.test/login");
    expect(d.body).toContain("demo-admin@example.com");
    expect(d.body).toContain("platformLeads.demoAccess.password");
    expect(d.body).not.toMatch(/password\{/i);
  });
});
