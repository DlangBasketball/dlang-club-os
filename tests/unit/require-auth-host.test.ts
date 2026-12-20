import { beforeEach, describe, expect, it, vi } from "vitest";

/** SCALE-04 wiring: requireAuth() (used by every app layout) sends a cross-club session to /auth/wrong-club. */
const { redirect } = vi.hoisted(() => ({
  redirect: vi.fn((url: string): never => {
    throw new Error(`REDIRECT:${url}`);
  }),
}));
vi.mock("next/navigation", () => ({ redirect }));
vi.mock("next/headers", () => ({ headers: async () => new Headers() }));

let tenant = { id: "org-b", source: "subdomain" };
vi.mock("@/lib/tenant/server", () => ({ getTenant: async () => tenant }));

function q(data: unknown) {
  const b: Record<string, unknown> = {};
  for (const m of ["select", "eq", "in", "is"]) b[m] = () => b;
  b.maybeSingle = async () => ({ data, error: null });
  b.then = (r: (v: unknown) => unknown) => Promise.resolve({ data: [], count: 0, error: null }).then(r);
  return b;
}
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    auth: { getUser: async () => ({ data: { user: { id: "u1", email: "u1@example.test" } } }) },
    from: (t: string) => q(t === "profiles" ? { full_name: "Synthetic", org_id: "org-a", email: "u1@example.test", onboarding_completed_at: "2026-01-01" } : null),
    rpc: async () => ({ data: false, error: null }),
  }),
}));

beforeEach(() => {
  redirect.mockClear();
});

describe("requireAuth host guard", () => {
  it("redirects a club A session on club B's host", async () => {
    tenant = { id: "org-b", source: "subdomain" };
    const { requireAuth } = await import("@/lib/auth/get-user");
    await expect(requireAuth()).rejects.toThrow("REDIRECT:/auth/wrong-club");
  });

  it("lets the session through on its own club's host", async () => {
    tenant = { id: "org-a", source: "custom_domain" };
    const { requireAuth } = await import("@/lib/auth/get-user");
    await expect(requireAuth()).resolves.toMatchObject({ orgId: "org-a" });
    expect(redirect).not.toHaveBeenCalled();
  });
});
