import type { TenantSource } from "./types";

/**
 * SCALE-04: the club named by the request host must be the club of the
 * signed-in session. Otherwise club A's data would render under club B's
 * domain, branding and terminology.
 *
 * Pure and Edge-safe. Only hosts that NAME a club (subdomain or custom
 * domain, resolved to an org id) can mismatch; platform hosts (apex, app.,
 * previews: source "default"/"fallback") and unknown hosts (no org id) work
 * in the user's own club. A session without a club has no club data to leak.
 */
export type HostAccessInput = {
  sessionOrgId: string | null | undefined;
  tenant: { id: string | null; source: TenantSource };
};

export type HostAccessDecision = { kind: "ok" } | { kind: "wrong_club"; hostOrgId: string };

export function decideHostAccess(i: HostAccessInput): HostAccessDecision {
  const { tenant } = i;
  if (!i.sessionOrgId) return { kind: "ok" };
  if (tenant.source !== "subdomain" && tenant.source !== "custom_domain") return { kind: "ok" };
  if (!tenant.id || tenant.id === i.sessionOrgId) return { kind: "ok" };
  return { kind: "wrong_club", hostOrgId: tenant.id };
}

/** Page shown on a mismatch (under /auth: reserved, outside every guarded layout). */
export const WRONG_CLUB_PATH = "/auth/wrong-club";
