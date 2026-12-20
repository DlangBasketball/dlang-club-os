import { describe, expect, it } from "vitest";
import { WRONG_CLUB_PATH, decideHostAccess } from "@/lib/tenant/host-guard";
import { isReservedPath } from "@/lib/site/paths";

const A = "00000000-0000-0000-0000-00000000000a";
const B = "00000000-0000-0000-0000-00000000000b";

describe("decideHostAccess (SCALE-04)", () => {
  it("club A session on club B subdomain is refused", () => {
    expect(decideHostAccess({ sessionOrgId: A, tenant: { id: B, source: "subdomain" } })).toEqual({ kind: "wrong_club", hostOrgId: B });
  });
  it("club A session on club B custom domain is refused", () => {
    expect(decideHostAccess({ sessionOrgId: A, tenant: { id: B, source: "custom_domain" } }).kind).toBe("wrong_club");
  });
  it("own club host is allowed", () => {
    expect(decideHostAccess({ sessionOrgId: A, tenant: { id: A, source: "subdomain" } }).kind).toBe("ok");
    expect(decideHostAccess({ sessionOrgId: A, tenant: { id: A, source: "custom_domain" } }).kind).toBe("ok");
  });
  it("platform hosts (apex, app., previews) work in the user's own club", () => {
    expect(decideHostAccess({ sessionOrgId: A, tenant: { id: B, source: "default" } }).kind).toBe("ok");
    expect(decideHostAccess({ sessionOrgId: A, tenant: { id: null, source: "fallback" } }).kind).toBe("ok");
  });
  it("unknown club host (no org) and sessions without a club are not blocked", () => {
    expect(decideHostAccess({ sessionOrgId: A, tenant: { id: null, source: "unknown" } }).kind).toBe("ok");
    expect(decideHostAccess({ sessionOrgId: null, tenant: { id: B, source: "subdomain" } }).kind).toBe("ok");
    expect(decideHostAccess({ sessionOrgId: undefined, tenant: { id: B, source: "custom_domain" } }).kind).toBe("ok");
  });
  it("the wrong-club page lives under a reserved, public app path", () => {
    expect(WRONG_CLUB_PATH.startsWith("/auth/")).toBe(true);
    expect(isReservedPath(WRONG_CLUB_PATH)).toBe(true);
  });
});
