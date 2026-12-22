import { beforeEach, describe, expect, it, vi } from "vitest";

// Synthetic ids and addresses only.
const state = {
  verifyError: null as null | { message: string },
  exchangeError: null as null | { message: string },
  sessionUser: null as null | { id: string; orgId: string; roles: string[] },
  insertError: null as null | { code: string; message: string },
  emailOk: true,
  updates: [] as Record<string, unknown>[],
  inserted: [] as Record<string, unknown>[],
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

/** Chainable query stub: every filter returns the chain; awaiting it records the call. */
function chain(onDone?: (filters: Record<string, unknown>) => void) {
  const filters: Record<string, unknown> = {};
  const c: Record<string, unknown> = {};
  for (const m of ["eq", "is", "in", "limit", "select", "order", "ilike"]) {
    c[m] = (k: string, v: unknown) => {
      if (m === "eq") filters[k] = v;
      return c;
    };
  }
  c.maybeSingle = async () => ({ data: null, error: null });
  c.then = (resolve: (v: unknown) => void) => {
    onDone?.(filters);
    resolve({ data: null, error: null });
  };
  return c;
}
vi.mock("@/lib/notifications/dispatch", () => ({
  dispatchNotification: async () => ({ notificationId: null, emailLogId: "log1", emailOk: state.emailOk }),
}));
vi.mock("@/lib/email/org-context", () => ({
  getOrgEmailContext: async () => ({ brand: {}, link: (p: string) => `https://club.example.test${p}` }),
}));

vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    auth: {
      verifyOtp: async () => ({ data: { session: null }, error: state.verifyError }),
      exchangeCodeForSession: async () => ({ data: { session: null }, error: state.exchangeError }),
    },
    rpc: async () => ({ data: false, error: null }),
    from: () => ({
      insert: (row: Record<string, unknown>) => {
        state.inserted.push(row);
        return {
          select: () => ({
            single: async () => (state.insertError ? { data: null, error: state.insertError } : { data: { id: "11111111-1111-4111-8111-111111111111", expires_at: "2026-12-29T12:00:00Z" }, error: null }),
          }),
        };
      },
    }),
  }),
}));
vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    from: (table: string) => ({
      select: () => chain(),
      update: (patch: Record<string, unknown>) => chain((f) => state.updates.push({ table, ...patch, ...f })),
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
    expect(res.headers.get("location")).toBe("https://club.example.test/login?error=link&reason=expired&redirect=%2Fparent%2Finvoices");
  });

  it("a failed code exchange does the same; an unsafe next is dropped", async () => {
    state.exchangeError = { message: "invalid flow state" };
    const res = await GET(new Request("https://club.example.test/auth/callback?code=x&next=//evil.example"));
    expect(res.headers.get("location")).toBe("https://club.example.test/login?error=link&reason=invalid");
  });

  it("GoTrue's own ?error= on the redirect is handled", async () => {
    const res = await GET(new Request("https://club.example.test/auth/callback?error=access_denied&error_code=otp_expired"));
    expect(res.headers.get("location")).toBe("https://club.example.test/login?error=link&reason=expired");
  });

  it("a failed OAuth round trip gets its own message", async () => {
    const res = await GET(new Request("https://club.example.test/auth/callback?flow=oauth&error=access_denied&error_description=cancelled"));
    expect(res.headers.get("location")).toBe("https://club.example.test/login?error=oauth");
  });

  it("a failed reset link goes back to forgot-password; a failed invite sign-in link back to the invite", async () => {
    state.verifyError = { message: "Token has expired or is invalid" };
    const r1 = await GET(new Request("https://club.example.test/auth/callback?token_hash=bad&type=recovery&next=/auth/update-password"));
    expect(r1.headers.get("location")).toBe("https://club.example.test/auth/forgot-password?error=expired");
    const tok = "A".repeat(43);
    const r2 = await GET(new Request(`https://club.example.test/auth/callback?token_hash=bad&type=magiclink&next=/auth/invite/${tok}`));
    expect(r2.headers.get("location")).toBe(`https://club.example.test/auth/invite/${tok}`);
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

describe("AUTH-19 / N11: invitations with a link token", () => {
  beforeEach(() => {
    state.sessionUser = { id: "a1", orgId: "o1", roles: ["admin"] };
    state.insertError = null;
    state.emailOk = true;
    state.updates = [];
    state.inserted = [];
  });

  it("stores only the token hash, 7-day link, role from the form; returns the link", async () => {
    const res = await inviteUser({ email: "Coach@Example.test", role: "coach" });
    expect(res.ok).toBe(true);
    const row = state.inserted[0] as Record<string, unknown>;
    expect(row.email).toBe("coach@example.test");
    expect(row.role).toBe("coach");
    expect(row.org_id).toBe("o1");
    expect(String(row.token_hash)).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(row)).not.toMatch(/"token":/);
    expect(res.ok && res.link).toMatch(/^https:\/\/club\.example\.test\/auth\/invite\/[A-Za-z0-9_-]{43}$/);
    expect(state.updates).toEqual([{ table: "invitations", send_status: "sent", id: "11111111-1111-4111-8111-111111111111", org_id: "o1" }]);
  });

  it("when the e-mail cannot be sent the row is kept as 'failed' and the admin gets the link to copy", async () => {
    state.emailOk = false;
    const res = await inviteUser({ email: "coach@example.test", role: "coach" });
    expect(res).toMatchObject({ ok: false, code: "SEND_FAILED", error: "T:adminInvitations.errors.SEND_FAILED" });
    expect(res.link).toMatch(/\/auth\/invite\//);
    expect(state.updates[0]).toMatchObject({ send_status: "failed", org_id: "o1" });
  });

  it("an already open invitation gives a translated ALREADY_PENDING, never the raw Postgres text", async () => {
    state.insertError = { code: "23505", message: "duplicate key value violates unique constraint \"uniq_invitations_pending\"" };
    const res = await inviteUser({ email: "coach@example.test", role: "coach" });
    expect(res).toEqual({ ok: false, code: "ALREADY_PENDING", error: "T:adminInvitations.errors.ALREADY_PENDING" });
    expect(state.updates).toEqual([]);
  });

  it("refuses an invalid address before touching the database", async () => {
    const res = await inviteUser({ email: "not-an-email", role: "coach" });
    expect(res).toMatchObject({ ok: false, code: "INVALID_EMAIL" });
    expect(state.inserted).toEqual([]);
  });

  it("non-admins get a translated refusal", async () => {
    state.sessionUser = { id: "p1", orgId: "o1", roles: ["parent"] };
    const res = await inviteUser({ email: "x@example.test", role: "parent" });
    expect(res).toMatchObject({ ok: false, code: "NOT_ADMIN", error: "T:adminInvitations.errors.NOT_ADMIN" });
  });
});
