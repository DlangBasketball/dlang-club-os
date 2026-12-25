import { beforeEach, describe, expect, it, vi } from "vitest";

/**
 * Security review fixes (synthetic ids and addresses only):
 *   SF2  adminResetMfa: staff of this club only, never staff of another club,
 *        acting admin at AAL2 when the club requires MFA, audited, the person
 *        is told by e-mail;
 *   SF5  password reset: the lookup, link generation and sending run in
 *        after(), so known and unknown addresses get the same immediate answer.
 */

const ORG = "aaaaaaaa-0000-4000-8000-0000000000a1";
const OTHER_ORG = "aaaaaaaa-0000-4000-8000-0000000000a2";
const ADMIN = "aaaaaaaa-0000-4000-8000-00000000ad01";
const STAFF = "aaaaaaaa-0000-4000-8000-00000000c0c1";

type Row = Record<string, unknown>;
const state = {
  tables: {} as Record<string, Row[]>,
  aal: "aal1" as "aal1" | "aal2",
  deleted: [] as string[],
  audits: [] as { action: string; target: string }[],
  emails: [] as { to: string; subject: string }[],
  afterQueue: [] as (() => unknown)[],
  generateCalls: [] as string[],
  knownEmails: new Set<string>(),
};

const token = (aal: string) => `h.${Buffer.from(JSON.stringify({ aal })).toString("base64url")}.s`;

vi.mock("next/cache", () => ({ revalidatePath: () => undefined }));
vi.mock("next/server", () => ({ after: (fn: () => unknown) => void state.afterQueue.push(fn) }));
vi.mock("@/lib/log", () => ({ logError: () => "log-id" }));
vi.mock("@/lib/auth/throttle", () => ({ allowAuthAttempt: async () => true }));
vi.mock("@/lib/tenant/server", () => ({ getTenant: async () => ({ id: ORG, slug: "club", customDomain: null }) }));
vi.mock("@/lib/i18n/server", () => ({
  getTranslations: async () => {
    const t = (k: string) => `T:${k}`;
    (t as unknown as { dynamic: (k: string) => string }).dynamic = (k: string) => `T:${k}`;
    return t;
  },
  getLocaleContext: async () => ({ locale: "fr" }),
}));
vi.mock("@/lib/auth/get-user", () => ({
  getSessionUser: async () => ({ id: ADMIN, orgId: ORG, roles: ["admin"], fullName: "Ada Admin" }),
}));
vi.mock("@/lib/people/server", () => ({
  writeAudit: async (_me: unknown, action: string, _t: string, target: string) => void state.audits.push({ action, target }),
}));
vi.mock("@/lib/email/org-context", () => ({
  getOrgEmailContext: async () => ({
    brand: {}, clubName: "Club", senderName: "Club", baseUrl: "https://club.example.test",
    f: { timeZone: "Europe/Zurich" }, link: (p: string) => `https://club.example.test${p}`,
  }),
}));
vi.mock("@/lib/email/resend", () => ({
  sendEmail: async (a: { to: string; subject: string }) => (state.emails.push({ to: a.to, subject: a.subject }), { ok: true }),
}));
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({ auth: { getSession: async () => ({ data: { session: { access_token: token(state.aal) } } }) } }),
}));

function query(table: string) {
  const preds: ((r: Row) => boolean)[] = [];
  let single = false;
  const q: Record<string, unknown> = {
    select: () => q,
    eq: (k: string, v: unknown) => (preds.push((r) => r[k] === v), q),
    limit: () => q,
    maybeSingle: () => ((single = true), q),
    then: (res: (v: unknown) => unknown) => {
      const rows = (state.tables[table] ?? []).filter((r) => preds.every((p) => p(r)));
      return Promise.resolve({ data: single ? rows[0] ?? null : rows, error: null }).then(res);
    },
  };
  return q;
}
vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    from: (t: string) => query(t),
    auth: {
      admin: {
        mfa: {
          listFactors: async () => ({ data: { factors: [{ id: "factor-1" }] }, error: null }),
          deleteFactor: async ({ id }: { id: string }) => (state.deleted.push(id), { error: null }),
        },
        getUserById: async (id: string) => ({ data: { user: { id, email: "staff@example.test", email_confirmed_at: "2026-01-01T00:00:00Z" } } }),
        generateLink: async ({ email }: { email: string }) => {
          state.generateCalls.push(email);
          return state.knownEmails.has(email)
            ? { data: { properties: { hashed_token: "h".repeat(40), verification_type: "recovery" } }, error: null }
            : { data: null, error: { status: 404, message: "not found" } };
        },
      },
    },
  }),
}));

const { adminResetMfa, requestPasswordReset } = await import("@/lib/actions/auth");

beforeEach(() => {
  state.tables = { organizations: [{ id: ORG, require_mfa_for_staff: false }], staff_roles: [], profiles: [] };
  state.aal = "aal1";
  state.deleted = [];
  state.audits = [];
  state.emails = [];
  state.afterQueue = [];
  state.generateCalls = [];
  state.knownEmails = new Set(["known@example.test"]);
});

describe("SF2 adminResetMfa", () => {
  it("refuses a person without a staff role in the admin's club", async () => {
    state.tables.profiles.push({ id: STAFF, org_id: ORG }); // a member, but not staff
    const r = await adminResetMfa(STAFF);
    expect(r).toMatchObject({ ok: false, code: "NOT_MEMBER" });
    expect(state.deleted).toEqual([]);
  });

  it("refuses staff of another club too (cannot weaken another club's account)", async () => {
    state.tables.staff_roles.push({ org_id: ORG, profile_id: STAFF, role: "coach" }, { org_id: OTHER_ORG, profile_id: STAFF, role: "admin" });
    const r = await adminResetMfa(STAFF);
    expect(r).toMatchObject({ ok: false, code: "OTHER_CLUB" });
    expect(state.deleted).toEqual([]);
  });

  it("needs the acting admin at AAL2 when the club requires MFA", async () => {
    state.tables.organizations[0].require_mfa_for_staff = true;
    state.tables.staff_roles.push({ org_id: ORG, profile_id: STAFF, role: "finance" });
    const r = await adminResetMfa(STAFF);
    expect(r).toMatchObject({ ok: false, code: "AAL2_REQUIRED" });
    expect(state.deleted).toEqual([]);
    state.aal = "aal2";
    expect((await adminResetMfa(STAFF)).ok).toBe(true);
  });

  it("resets, audits and e-mails the person at their confirmed address", async () => {
    state.tables.staff_roles.push({ org_id: ORG, profile_id: STAFF, role: "coach" });
    state.tables.profiles.push({ id: STAFF, locale: "de", locale_set_at: "2026-01-01" });
    const r = await adminResetMfa(STAFF);
    expect(r.ok).toBe(true);
    expect(state.deleted).toEqual(["factor-1"]);
    expect(state.audits).toEqual([{ action: "auth.mfa.admin_reset", target: STAFF }]);
    expect(state.emails).toHaveLength(1);
    expect(state.emails[0].to).toBe("staff@example.test");
    expect(state.emails[0].subject).toContain("Club");
  });

  it("refuses the admin's own account", async () => {
    expect(await adminResetMfa(ADMIN)).toMatchObject({ ok: false, code: "SELF" });
  });
});

describe("SF5 password reset timing", () => {
  const prev = process.env.RESEND_API_KEY;
  beforeEach(() => {
    process.env.RESEND_API_KEY = "re_test_fake";
  });

  it("answers before any lookup, identically for known and unknown addresses", async () => {
    const a = await requestPasswordReset({ email: "known@example.test" });
    const b = await requestPasswordReset({ email: "unknown@example.test" });
    expect(a).toEqual(b);
    expect(a.ok).toBe(true);
    // Nothing address-dependent ran during the request.
    expect(state.generateCalls).toEqual([]);
    expect(state.emails).toEqual([]);
    expect(state.afterQueue).toHaveLength(2);

    for (const fn of state.afterQueue) await fn();
    expect(state.generateCalls).toEqual(["known@example.test", "unknown@example.test"]);
    expect(state.emails.map((e) => e.to)).toEqual(["known@example.test"]);
    if (prev === undefined) delete process.env.RESEND_API_KEY;
    else process.env.RESEND_API_KEY = prev;
  });
});
