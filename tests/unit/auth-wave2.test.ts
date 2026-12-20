import { beforeEach, describe, expect, it, vi } from "vitest";

// Synthetic ids and addresses only.
const state = {
  verifyError: null as null | { message: string },
  exchangeError: null as null | { message: string },
  sessionUser: null as null | { id: string; orgId: string; roles: string[] },
  inviteError: null as null | { message: string },
  insertError: null as null | { code: string; message: string },
  deleted: [] as Record<string, unknown>[],
};

vi.mock("next/cache", () => ({ revalidatePath: () => undefined }));
vi.mock("@/lib/people/revalidate", () => ({ revalidatePersonEverywhere: () => undefined }));
vi.mock("@/lib/i18n/server", () => ({
  getTranslations: async () => {
    const t = (k: string) => `T:${k}`;
    (t as unknown as { dynamic: (k: string) => string }).dynamic = (k: string) => `T:${k}`;
    return t;
  },
}));
vi.mock("@/lib/log", () => ({ logError: () => "log-id" }));
vi.mock("@/lib/auth/get-user", () => ({
  getSessionUser: async () => state.sessionUser,
  postLoginDestination: () => "/parent/home",
}));

function filterChain(onDelete?: (filters: Record<string, unknown>) => void) {
  const filters: Record<string, unknown> = {};
  const c: Record<string, unknown> = {};
  c.eq = (k: string, v: unknown) => {
    filters[k] = v;
    return c;
  };
  c.then = (resolve: (v: unknown) => void) => {
    onDelete?.(filters);
    resolve({ data: null, error: null });
  };
  return c;
}

vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    auth: {
      verifyOtp: async () => ({ error: state.verifyError }),
      exchangeCodeForSession: async () => ({ error: state.exchangeError }),
    },
    rpc: async () => ({ data: false, error: null }),
    from: () => ({
      insert: () => ({
        select: () => ({
          single: async () => (state.insertError ? { data: null, error: state.insertError } : { data: { id: "11111111-1111-4111-8111-111111111111" }, error: null }),
        }),
      }),
    }),
  }),
}));
vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    auth: {
      admin: {
        inviteUserByEmail: async () => ({ error: state.inviteError }),
        listUsers: async () => ({ data: { users: [] }, error: null }),
      },
    },
    from: (table: string) => ({
      select: () => ({ ilike: () => ({ limit: async () => ({ data: [] }) }) }),
      delete: () => filterChain((f) => state.deleted.push({ table, ...f })),
    }),
  }),
}));

const { GET } = await import("@/app/auth/callback/route");
const { inviteUser } = await import("@/lib/auth/invitations");

describe("AUTH-15: expired or invalid e-mail links", () => {
  beforeEach(() => {
    state.verifyError = null;
    state.exchangeError = null;
    state.sessionUser = null;
  });

  it("a failed verifyOtp sends the visitor to /login?error=link (keeping a safe redirect)", async () => {
    state.verifyError = { message: "Token has expired or is invalid" };
    const res = await GET(new Request("https://club.example.test/auth/callback?token_hash=bad&type=magiclink&next=/parent/invoices"));
    expect(res.headers.get("location")).toBe("https://club.example.test/login?error=link&redirect=%2Fparent%2Finvoices");
  });

  it("a failed code exchange does the same; an unsafe next is dropped", async () => {
    state.exchangeError = { message: "invalid flow state" };
    const res = await GET(new Request("https://club.example.test/auth/callback?code=x&next=//evil.example"));
    expect(res.headers.get("location")).toBe("https://club.example.test/login?error=link");
  });

  it("GoTrue's own ?error= on the redirect is handled", async () => {
    const res = await GET(new Request("https://club.example.test/auth/callback?error=access_denied&error_code=otp_expired"));
    expect(res.headers.get("location")).toBe("https://club.example.test/login?error=link");
  });

  it("someone already signed in just continues", async () => {
    state.verifyError = { message: "used" };
    state.sessionUser = { id: "u1", orgId: "o1", roles: ["parent"] };
    const res = await GET(new Request("https://club.example.test/auth/callback?token_hash=used&type=magiclink"));
    expect(res.headers.get("location")).toBe("https://club.example.test/parent/home");
  });

  it("a valid link signs in as before", async () => {
    state.sessionUser = { id: "u1", orgId: "o1", roles: ["parent"] };
    const res = await GET(new Request("https://club.example.test/auth/callback?token_hash=ok&type=magiclink"));
    expect(res.headers.get("location")).toBe("https://club.example.test/parent/home");
  });
});

describe("AUTH-19: invitation send failures", () => {
  beforeEach(() => {
    state.sessionUser = { id: "a1", orgId: "o1", roles: ["admin"] };
    state.inviteError = null;
    state.insertError = null;
    state.deleted = [];
  });

  it("when the e-mail cannot be sent and there is no account, the new pending row is removed and the error is translated", async () => {
    state.inviteError = { message: "Error sending invite email" };
    const res = await inviteUser({ email: "coach@example.test", role: "coach" });
    expect(res).toEqual({ ok: false, code: "SEND_FAILED", error: "T:adminInvitations.errors.SEND_FAILED" });
    expect(state.deleted).toEqual([{ table: "invitations", id: "11111111-1111-4111-8111-111111111111", org_id: "o1", status: "pending" }]);
  });

  it("an already open invitation gives a translated ALREADY_PENDING, never the raw Postgres text", async () => {
    state.insertError = { code: "23505", message: "duplicate key value violates unique constraint \"uniq_invitations_pending\"" };
    const res = await inviteUser({ email: "coach@example.test", role: "coach" });
    expect(res).toEqual({ ok: false, code: "ALREADY_PENDING", error: "T:adminInvitations.errors.ALREADY_PENDING" });
    expect(state.deleted).toEqual([]);
  });

  it("a sent invitation keeps its row", async () => {
    const res = await inviteUser({ email: "coach@example.test", role: "coach" });
    expect(res).toEqual({ ok: true });
    expect(state.deleted).toEqual([]);
  });

  it("non-admins get a translated refusal", async () => {
    state.sessionUser = { id: "p1", orgId: "o1", roles: ["parent"] };
    const res = await inviteUser({ email: "x@example.test", role: "parent" });
    expect(res).toMatchObject({ ok: false, code: "NOT_ADMIN", error: "T:adminInvitations.errors.NOT_ADMIN" });
  });
});
