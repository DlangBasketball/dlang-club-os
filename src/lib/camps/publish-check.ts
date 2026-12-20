import "server-only";
import type { CampsClient } from "./db";
import { campPublishIssues, type CampPublishIssue } from "./logic";

/**
 * OPS-13: what is missing before a camp can be published (empty = ready).
 * Reads through the caller's client (RLS: the admin's own club) and is
 * pinned to the org anyway. Non-camp programmes always pass.
 */
export async function campPublishProblems(db: CampsClient, orgId: string, programId: string): Promise<CampPublishIssue[]> {
  const { data: prog } = await db.from("programs").select("kind").eq("id", programId).eq("org_id", orgId).maybeSingle();
  if (!prog || (prog as { kind: string }).kind !== "camp") return [];
  const [{ count: editions }, { data: options }, { data: groups }] = await Promise.all([
    db.from("camp_editions").select("id", { count: "exact", head: true }).eq("org_id", orgId).eq("program_id", programId).neq("status", "archived").is("archived_at", null),
    db.from("camp_price_options").select("edition_id,is_active").eq("org_id", orgId).eq("program_id", programId),
    db.from("camp_age_groups").select("is_active").eq("org_id", orgId).eq("program_id", programId),
  ]);
  return campPublishIssues({
    editions: editions ?? 0,
    options: ((options ?? []) as { edition_id: string | null; is_active: boolean }[]).map((o) => ({ editionId: o.edition_id, isActive: o.is_active })),
    ageGroups: ((groups ?? []) as { is_active: boolean }[]).map((g) => ({ isActive: g.is_active })),
  });
}

/** Active age groups of a camp (an edition can only be published when the camp has one). */
export async function campHasActiveAgeGroup(db: CampsClient, orgId: string, programId: string): Promise<boolean> {
  const { count } = await db.from("camp_age_groups").select("id", { count: "exact", head: true })
    .eq("org_id", orgId).eq("program_id", programId).eq("is_active", true);
  return (count ?? 0) > 0;
}
