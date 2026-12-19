import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";

/**
 * "Pause new parent sign-ups" (club setting, app_settings.settings
 * .parent_signups_paused). While on, families cannot add a child, ask for a
 * team, register for a club programme, send a club request or apply to a
 * selection programme. Staff can still enrol and place children. Camps are
 * not affected. The database checks the same flag in team_join_request.
 */
export async function parentSignupsPaused(orgId: string | null | undefined): Promise<boolean> {
  if (!orgId) return false;
  const { data } = await createAdminClient().from("app_settings").select("settings").eq("org_id", orgId).maybeSingle();
  const s = ((data as { settings: Record<string, unknown> | null } | null)?.settings ?? {}) as Record<string, unknown>;
  return s.parent_signups_paused === true;
}
