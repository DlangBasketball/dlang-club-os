"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { getSessionUser } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";
import type { ActionResult } from "@/lib/people/server";
import { logError } from "@/lib/log";
import { getTeamOptions, type TeamOption } from "@/lib/data/team-requests";
import { notifyTeamDecision, notifyTeamRequestStaff } from "@/lib/teams/notify";

/**
 * Club teams: a family picks a team and the child is enrolled and on the
 * team at once (payment is a separate status; nothing is charged). Staff get
 * a "New player" notice and Confirm / Move / Remove it in one tap. Admins can
 * place children directly. Who may do what is decided by the SQL functions
 * (guardian, admin, coach of the team); the org comes from the session.
 */

type Rpc = { rpc: (fn: string, args?: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }> };

const ERRORS: Record<string, string> = {
  SIGNUPS_PAUSED: "teamRequests.errors.paused",
  TEAM_NOT_FOUND: "teamRequests.errors.teamNotFound",
  ATHLETE_NOT_FOUND: "teamRequests.errors.notFound",
  REQUEST_NOT_FOUND: "teamRequests.errors.notFound",
  NOT_AUTHORIZED: "teamRequests.errors.notAuthorized",
  ALREADY_ON_TEAM: "teamRequests.errors.alreadyOnTeam",
  ALREADY_DECIDED: "teamRequests.errors.alreadyDecided",
  SELECTION_ROSTER_MANAGED: "teamRequests.errors.selectionTeam",
  INVALID_SELECTION: "teamRequests.errors.failed",
};

function errorKey(message: string | null | undefined): string {
  const code = Object.keys(ERRORS).find((c) => (message ?? "").includes(c));
  return code ? ERRORS[code] : "teamRequests.errors.failed";
}

function refresh(): void {
  // Roster, calendar, and the parent / player / coach views all read the same rows.
  revalidatePath("/", "layout");
}

const uuid = z.string().uuid();

/** Options for the team picker (guardian of the child, or admin). */
export async function loadTeamOptions(athleteId: string): Promise<ActionResult<TeamOption[]>> {
  const t = await getTranslations();
  const me = await getSessionUser();
  if (!me?.orgId || !uuid.safeParse(athleteId).success) return { ok: false, error: t("teamRequests.errors.notAuthorized") };
  return { ok: true, data: await getTeamOptions(athleteId) };
}

export async function requestTeam(input: { athleteId: string; teamId: string }): Promise<ActionResult> {
  const t = await getTranslations();
  const me = await getSessionUser();
  const p = z.object({ athleteId: uuid, teamId: uuid }).safeParse(input);
  if (!me?.orgId || !p.success) return { ok: false, error: t("teamRequests.errors.notAuthorized") };
  const db = (await createClient()) as unknown as Rpc;
  const { error } = await db.rpc("team_join_request", { p_athlete: p.data.athleteId, p_team: p.data.teamId });
  if (error) {
    const key = errorKey(error.message);
    if (key === "teamRequests.errors.failed") logError("team_join_request", error);
    return { ok: false, error: t.dynamic(key) };
  }
  await notifyTeamRequestStaff({ orgId: me.orgId, teamId: p.data.teamId, athleteId: p.data.athleteId });
  refresh();
  return { ok: true, message: t("teamRequests.parent.sent") };
}

const decideSchema = z.object({
  requestId: uuid,
  action: z.enum(["confirm", "move", "remove"]),
  teamId: uuid.optional(),
  note: z.string().max(500).optional(),
});

export async function decideTeamRequest(input: z.input<typeof decideSchema>): Promise<ActionResult<{ state: string }>> {
  const t = await getTranslations();
  const me = await getSessionUser();
  const p = decideSchema.safeParse(input);
  if (!me?.orgId || !(me.roles.includes("admin") || me.roles.includes("coach"))) return { ok: false, error: t("teamRequests.errors.notAuthorized") };
  if (!p.success || (p.data.action === "move" && !p.data.teamId)) return { ok: false, error: t("teamRequests.errors.failed") };
  const db = (await createClient()) as unknown as Rpc;
  const { data, error } = await db.rpc("team_join_decide", {
    p_request: p.data.requestId, p_action: p.data.action, p_team: p.data.teamId ?? null, p_note: p.data.note?.trim() || null,
  });
  if (error) {
    const key = errorKey(error.message);
    if (key === "teamRequests.errors.failed") logError("team_join_decide", error);
    return { ok: false, error: t.dynamic(key) };
  }
  const r = data as { state: "approved" | "moved" | "declined" | "forwarded"; athlete_id: string; family_id: string | null; team_id: string };
  if (r.state === "forwarded") {
    await notifyTeamRequestStaff({ orgId: me.orgId, teamId: r.team_id, athleteId: r.athlete_id });
  } else {
    await notifyTeamDecision({ orgId: me.orgId, familyId: r.family_id, athleteId: r.athlete_id, state: r.state, teamId: r.team_id, note: p.data.note ?? null });
  }
  refresh();
  return { ok: true, data: { state: r.state }, message: t.dynamic(`teamRequests.staff.done.${r.state}`) };
}

/** Admin: place one or several children on a team directly (no request, no invoice). */
export async function placeChildrenOnTeam(input: { teamId: string; athleteIds: string[] }): Promise<ActionResult<{ placed: number; already: number }>> {
  const t = await getTranslations();
  const me = await getSessionUser();
  const p = z.object({ teamId: uuid, athleteIds: z.array(uuid).min(1).max(200) }).safeParse(input);
  if (!me?.orgId || !me.roles.includes("admin")) return { ok: false, error: t("teamRequests.errors.notAuthorized") };
  if (!p.success) return { ok: false, error: t("teamRequests.errors.failed") };
  const db = (await createClient()) as unknown as Rpc;
  const { data, error } = await db.rpc("team_place_direct", { p_team: p.data.teamId, p_athletes: p.data.athleteIds });
  if (error) {
    const key = errorKey(error.message);
    if (key === "teamRequests.errors.failed") logError("team_place_direct", error);
    return { ok: false, error: t.dynamic(key) };
  }
  const r = data as { placed: string[]; already: string[]; skipped: string[] };
  for (const athleteId of r.placed ?? []) {
    await notifyTeamDecision({ orgId: me.orgId, familyId: null, athleteId, state: "placed", teamId: p.data.teamId });
  }
  refresh();
  return {
    ok: true,
    data: { placed: r.placed?.length ?? 0, already: r.already?.length ?? 0 },
    message: t("teamRequests.place.done", { placed: r.placed?.length ?? 0, already: r.already?.length ?? 0 }),
  };
}

/** Admin switch: pause / resume new parent sign-ups (stored in app_settings.settings, read by the database). */
export async function setParentSignupsPaused(paused: boolean): Promise<ActionResult> {
  const t = await getTranslations();
  const me = await getSessionUser();
  if (!me?.orgId || !me.roles.includes("admin")) return { ok: false, error: t("teamRequests.errors.notAuthorized") };
  const admin = createAdminClient();
  const { data } = await admin.from("app_settings").select("settings").eq("org_id", me.orgId).maybeSingle();
  const current = ((data as { settings: Record<string, unknown> | null } | null)?.settings ?? {}) as Record<string, unknown>;
  const { error } = await admin.from("app_settings")
    .update({ settings: { ...current, parent_signups_paused: paused === true } as never, updated_at: new Date().toISOString() })
    .eq("org_id", me.orgId);
  if (error) { logError("setParentSignupsPaused", error); return { ok: false, error: t("teamRequests.errors.failed") }; }
  await admin.from("audit_logs").insert({ org_id: me.orgId, actor_id: me.id, action: "settings.parent_signups_paused", target_table: "app_settings", target_id: me.orgId, new_data: { paused: paused === true } });
  refresh();
  return { ok: true, message: t(paused ? "teamRequests.pause.pausedNow" : "teamRequests.pause.resumedNow") };
}

/** Admin: put children who were waiting under the old "pay first" rule on their team. No new invoice, no charge. */
export async function releaseStuckEnrolments(registrationIds: string[]): Promise<ActionResult<{ released: number }>> {
  const t = await getTranslations();
  const me = await getSessionUser();
  const p = z.array(uuid).min(1).max(500).safeParse(registrationIds);
  if (!me?.orgId || !me.roles.includes("admin")) return { ok: false, error: t("teamRequests.errors.notAuthorized") };
  if (!p.success) return { ok: false, error: t("teamRequests.errors.failed") };
  const db = (await createClient()) as unknown as Rpc;
  const { data, error } = await db.rpc("enrolment_release", { p_registrations: p.data });
  if (error) {
    const key = errorKey(error.message);
    if (key === "teamRequests.errors.failed") logError("enrolment_release", error);
    return { ok: false, error: t.dynamic(key) };
  }
  const released = ((data as { released?: string[] } | null)?.released ?? []).length;
  refresh();
  return { ok: true, data: { released }, message: t("enrolmentPayments.stuck.done", { count: released }) };
}
