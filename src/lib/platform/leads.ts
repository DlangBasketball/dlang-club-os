import "server-only";
import { createClient } from "@/lib/supabase/server";
import { requirePlatformAdmin } from "./auth";
import type { PlatformLeadRow } from "./leads-types";

/**
 * Leads inbox (platform console). Read under the operator's own session:
 * RLS on platform_leads allows platform admins only.
 */
export async function getPlatformLeads(limit = 500): Promise<PlatformLeadRow[]> {
  await requirePlatformAdmin();
  const sb = await createClient();
  const { data, error } = await sb
    .from("platform_leads")
    .select("id, created_at, organization, sport, country, athletes_band, name, email, phone, role_title, message, status, closed_at, anonymised_at")
    .order("created_at", { ascending: false })
    .limit(limit);
  if (error) throw new Error("Could not load leads");
  return (data ?? []) as PlatformLeadRow[];
}

/** platform_settings.public_signup_enabled: the real signup gate. */
export async function getPublicSignupSetting(): Promise<boolean> {
  await requirePlatformAdmin();
  const sb = await createClient();
  const { data } = await sb.from("platform_settings").select("value").eq("key", "public_signup_enabled").maybeSingle();
  return (data as { value: unknown } | null)?.value === true;
}
