import "server-only";
import { createClient } from "@/lib/supabase/server";
import type { SessionUser } from "@/lib/auth/get-user";

/**
 * Lesson plan page extras: the club's plan templates and the upcoming
 * sessions a plan can be copied to (admin: every team; coach: the teams they
 * coach). RLS scopes both to the caller's club.
 */
type Loose = { from: (table: string) => any; rpc: (fn: string, a?: Record<string, unknown>) => Promise<{ data: unknown }> };

export type PlanTemplate = { id: string; name: string; mine: boolean };
export type CopyTarget = { id: string; label: string; startsAt: string; teamName: string };

export async function listPlanTemplates(me: SessionUser & { orgId: string }): Promise<PlanTemplate[]> {
  const db = (await createClient()) as unknown as Loose;
  const { data } = await db.from("lesson_plan_templates").select("id,name,created_by").eq("org_id", me.orgId).order("name").limit(200);
  return ((data ?? []) as { id: string; name: string; created_by: string | null }[])
    .map((r) => ({ id: r.id, name: r.name, mine: r.created_by === me.id || me.roles.includes("admin") }));
}

export async function listCopyTargets(me: SessionUser & { orgId: string }, excludeEventId: string): Promise<CopyTarget[]> {
  const db = (await createClient()) as unknown as Loose;
  let teamIds: string[] | null = null;
  if (!me.roles.includes("admin")) {
    const { data: coach } = await db.from("coaches").select("id").eq("org_id", me.orgId).eq("profile_id", me.id).limit(1).maybeSingle();
    if (!coach) return [];
    const { data: links } = await db.from("team_coaches").select("team_id").eq("coach_id", coach.id);
    teamIds = ((links ?? []) as { team_id: string }[]).map((l) => l.team_id);
    if (!teamIds.length) return [];
  }
  const now = new Date();
  const horizon = new Date(now.getTime() + 56 * 864e5).toISOString();
  let q = db.from("events").select("id,team_id,title,starts_at,teams(name)").eq("org_id", me.orgId).neq("status", "cancelled")
    .not("team_id", "is", null).gt("starts_at", now.toISOString()).lte("starts_at", horizon).neq("id", excludeEventId)
    .order("starts_at").limit(120);
  if (teamIds) q = q.in("team_id", teamIds);
  const { data } = await q;
  return ((data ?? []) as { id: string; title: string | null; starts_at: string; teams: { name: string | null } | null }[])
    .map((e) => ({ id: e.id, label: e.title ?? "", startsAt: e.starts_at, teamName: e.teams?.name ?? "" }));
}
