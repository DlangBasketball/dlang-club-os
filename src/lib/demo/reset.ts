import "server-only";
import { isReservedDemoOrgId } from "./policy";

/**
 * Nightly demo reset (roadmap N21), called by /api/platform/cron/demo-reset.
 * For every org with is_demo = true AND an id in the reserved demo range it
 * calls public.demo_reset_org(org): ONE database transaction per org that
 * wipes that org's rows (public.platform_demo_wipe refuses anything else),
 * re-seeds it dated around today and re-links the demo logins. A failure
 * rolls back that org only and the next org still runs.
 * demo_reset_org is installed by scripts/demo/seed-demo-clubs.sql (staging /
 * demo projects); where it is missing, nothing happens.
 */
type Db = {
  from: (t: "organizations") => {
    select: (c: "id") => { eq: (col: "is_demo", v: true) => PromiseLike<{ data: { id: string }[] | null; error: { message: string } | null }> };
  };
  rpc: (fn: "demo_reset_org", args: { p_org: string }) => PromiseLike<{ data: unknown; error: { message: string; code?: string } | null }>;
};

export type DemoResetResult = { orgId: string; ok: boolean; error?: string };
export type DemoResetSummary = { ok: boolean; installed: boolean; orgs: DemoResetResult[]; skipped: string[] };

export async function runDemoReset(db: Db): Promise<DemoResetSummary> {
  const { data, error } = await db.from("organizations").select("id").eq("is_demo", true);
  if (error) return { ok: false, installed: true, orgs: [], skipped: [] };
  const ids = (data ?? []).map((r) => r.id);
  const skipped = ids.filter((id) => !isReservedDemoOrgId(id));
  const orgs: DemoResetResult[] = [];
  let installed = true;
  for (const orgId of ids.filter(isReservedDemoOrgId)) {
    const res = await db.rpc("demo_reset_org", { p_org: orgId });
    if (res.error) {
      // 42883 / PGRST202: the seed script was never run on this project.
      if (res.error.code === "42883" || res.error.code === "PGRST202") { installed = false; break; }
      orgs.push({ orgId, ok: false, error: res.error.code ?? "error" });
    } else {
      orgs.push({ orgId, ok: true });
    }
  }
  return { ok: orgs.every((o) => o.ok), installed, orgs, skipped };
}
