import type { Tenant } from "./types";

/**
 * WEB-27: public lookups by slug (registration, camp and selection pages)
 * are pinned to the organisation the request HOST names (club subdomain or
 * custom domain). Platform hosts (source "default" / "fallback") name no
 * single club: the lookup stays unpinned there and an ambiguous slug finds
 * nothing (maybeSingle). The caller still checks orgMatchesTenant.
 */
export function hostPinnedOrgId(t: Pick<Tenant, "id" | "source">): string | null {
  if (!t.id) return null;
  return t.source === "custom_domain" || t.source === "subdomain" ? t.id : null;
}
