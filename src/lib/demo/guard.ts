import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";

/**
 * Server-side demo checks (roadmap N21). organizations.is_demo is read with
 * the service role (it is platform-managed: a club admin cannot change it,
 * see migration 20250420109500) and cached for a minute per server instance.
 * A failed lookup THROWS: callers treat "unknown" as "do not send / do not
 * charge" and retry later, so a database hiccup never lets a demo club send.
 */
const TTL_MS = 60_000;
const cache = new Map<string, { demo: boolean; at: number }>();

export async function isDemoOrg(orgId: string | null | undefined): Promise<boolean> {
  if (!orgId) return false;
  const hit = cache.get(orgId);
  if (hit && Date.now() - hit.at < TTL_MS) return hit.demo;
  const { data, error } = await createAdminClient().from("organizations").select("is_demo").eq("id", orgId).maybeSingle();
  if (error) throw new Error(`demo check failed: ${error.message}`);
  const demo = Boolean((data as { is_demo?: boolean } | null)?.is_demo);
  cache.set(orgId, { demo, at: Date.now() });
  return demo;
}

/** Ids of every demo club (platform reports and crons leave them out). */
export async function demoOrgIds(): Promise<Set<string>> {
  const { data, error } = await createAdminClient().from("organizations").select("id").eq("is_demo", true).limit(1000);
  if (error) throw new Error(`demo list failed: ${error.message}`);
  return new Set(((data ?? []) as { id: string }[]).map((r) => r.id));
}

/** Tests only. */
export function clearDemoCache(): void {
  cache.clear();
}
