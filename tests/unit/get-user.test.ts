import { beforeEach, describe, expect, it, vi } from "vitest";

// Minimal in-memory stand-in for the Supabase query builder: supports the
// select / eq / in / is / maybeSingle chain getSessionUser uses, and applies
// the filters to fixture rows (RLS is not modelled: the point is that the app
// itself scopes roles to the profile's org).
type Row = Record<string, unknown>;
let tables: Record<string, Row[]> = {};

function query(table: string) {
  const filters: Array<(r: Row) => boolean> = [];
  let head = false;
  const run = () => (tables[table] ?? []).filter((r) => filters.every((f) => f(r)));
  const builder = {
    select(_cols?: string, opts?: { head?: boolean; count?: string }) {
      head = Boolean(opts?.head);
      return builder;
    },
    eq(col: string, val: unknown) {
      filters.push((r) => r[col] === val);
      return builder;
    },
    in(col: string, vals: unknown[]) {
      filters.push((r) => vals.includes(r[col]));
      return builder;
    },
    maybeSingle() {
      return Promise.resolve({ data: run()[0] ?? null, error: null });
    },
    then(resolve: (v: unknown) => unknown, reject?: (e: unknown) => unknown) {
      const rows = run();
      return Promise.resolve(
        head ? { data: null, count: rows.length, error: null } : { data: rows, count: rows.length, error: null },
      ).then(resolve, reject);
    },
  };
  return builder;
}

vi.mock("next/navigation", () => ({ redirect: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    auth: {
      getUser: async () => ({ data: { user: { id: "u1", email: "u1@example.test", factors: mfa.factors } } }),
      getSession: async () => ({ data: { session: { access_token: tokenWithAal(mfa.aal) } } }),
    },
    from: (t: string) => query(t),
    rpc: async (fn: string) => ({ data: fn === "is_player" ? playerFlag : null, error: null }),
  }),
}));

let playerFlag = false;
const mfa = { aal: "aal1", factors: [] as Array<{ status: string }> };
const tokenWithAal = (aal: string) =>
  `e30.${Buffer.from(JSON.stringify({ aal })).toString("base64url")}.sig`;
const ORG_A = "org-a";
const ORG_B = "org-b";

describe("getSessionUser role scoping", () => {
  beforeEach(() => {
    playerFlag = false;
    mfa.aal = "aal1";
    mfa.factors = [];
    tables = {
      profiles: [{ id: "u1", org_id: ORG_A, full_name: "U One", email: "u1@example.test", onboarding_completed_at: null }],
      staff_roles: [],
      family_members: [],
      families: [
        { id: "fam-a", org_id: ORG_A },
        { id: "fam-b", org_id: ORG_B },
      ],
    };
  });

  it("ignores a staff role held in another org", async () => {
    tables.staff_roles = [{ profile_id: "u1", org_id: ORG_B, role: "admin" }];
    const { getSessionUser } = await import("@/lib/auth/get-user");
    const me = await getSessionUser();
    expect(me?.orgId).toBe(ORG_A);
    expect(me?.roles).toEqual([]);
  });

  it("keeps roles held in the profile's own org", async () => {
    tables.staff_roles = [
      { profile_id: "u1", org_id: ORG_A, role: "finance" },
      { profile_id: "u1", org_id: ORG_B, role: "admin" },
    ];
    const { getSessionUser } = await import("@/lib/auth/get-user");
    const me = await getSessionUser();
    expect(me?.roles).toEqual(["finance"]);
  });

  it("N10: a club requiring MFA withholds admin / finance until AAL2, never coach", async () => {
    tables.organizations = [{ id: ORG_A, require_mfa_for_staff: true }];
    tables.staff_roles = [
      { profile_id: "u1", org_id: ORG_A, role: "admin" },
      { profile_id: "u1", org_id: ORG_A, role: "coach" },
    ];
    const { getSessionUser } = await import("@/lib/auth/get-user");
    let me = await getSessionUser();
    expect(me?.mfaGate).toBe("enrol");
    expect(me?.roles).toEqual(["coach"]);

    mfa.factors = [{ status: "verified" }];
    me = await getSessionUser();
    expect(me?.mfaGate).toBe("challenge");
    expect(me?.roles).toEqual(["coach"]);

    mfa.aal = "aal2";
    me = await getSessionUser();
    expect(me?.mfaGate).toBe("ok");
    expect(me?.roles?.sort()).toEqual(["admin", "coach"]);

    tables.organizations = [{ id: ORG_A, require_mfa_for_staff: false }];
    mfa.aal = "aal1";
    me = await getSessionUser();
    expect(me?.mfaGate).toBe("ok");
    expect(me?.roles?.sort()).toEqual(["admin", "coach"]);
  });

  it("derives parent only from families in the profile's org", async () => {
    tables.family_members = [{ profile_id: "u1", family_id: "fam-b" }];
    const { getSessionUser } = await import("@/lib/auth/get-user");
    expect((await getSessionUser())?.roles).toEqual([]);

    tables.family_members.push({ profile_id: "u1", family_id: "fam-a" });
    expect((await getSessionUser())?.roles).toEqual(["parent"]);
  });

  it("adds player when the database links the login to an athlete", async () => {
    playerFlag = true;
    const { getSessionUser } = await import("@/lib/auth/get-user");
    expect((await getSessionUser())?.roles).toEqual(["player"]);
    const { homeForRoles } = await import("@/lib/auth/roles");
    expect(homeForRoles(["player"])).toBe("/player");
    expect(homeForRoles(["parent", "player"])).toBe("/parent/home");
  });

  it("gives a user without a club no roles", async () => {
    tables.profiles[0].org_id = null;
    tables.staff_roles = [{ profile_id: "u1", org_id: ORG_B, role: "admin" }];
    const { getSessionUser } = await import("@/lib/auth/get-user");
    const me = await getSessionUser();
    expect(me?.orgId).toBeNull();
    expect(me?.roles).toEqual([]);
  });
});
