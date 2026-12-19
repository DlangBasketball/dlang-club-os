import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { dispatchNotification } from "@/lib/notifications/dispatch";
import { getOrgEmailContext } from "@/lib/email/org-context";
import { emailTranslator } from "@/lib/email/templates";
import { notifyMembers, pushOnly } from "@/lib/family/notify";
import { logError } from "@/lib/log";

/**
 * Team request notices. The family hears about every decision (in-app +
 * e-mail + push), in each guardian's language. Staff hear about a new
 * request (in-app + push). Only the child's first name and the team name are
 * sent. Service role, server only, always filtered by org_id. Never throws.
 */

export type TeamDecisionState = "approved" | "moved" | "declined" | "placed";

async function guardianIds(orgId: string, familyId: string | null, athleteId: string): Promise<string[]> {
  const admin = createAdminClient();
  let fam = familyId;
  if (!fam) {
    const { data } = await admin.from("athletes").select("family_id").eq("id", athleteId).eq("org_id", orgId).maybeSingle();
    fam = (data as { family_id: string | null } | null)?.family_id ?? null;
  }
  if (!fam) return [];
  const { data: links } = await admin.from("family_members").select("profile_id").eq("family_id", fam);
  return Array.from(new Set(((links ?? []) as { profile_id: string | null }[]).map((l) => l.profile_id).filter((x): x is string => !!x)));
}

export async function notifyTeamDecision(n: {
  orgId: string; familyId: string | null; athleteId: string; state: TeamDecisionState; teamId: string; note?: string | null;
}): Promise<void> {
  try {
    const admin = createAdminClient();
    const [{ data: a }, { data: team }] = await Promise.all([
      admin.from("athletes").select("first_name").eq("id", n.athleteId).eq("org_id", n.orgId).maybeSingle(),
      admin.from("teams").select("name").eq("id", n.teamId).eq("org_id", n.orgId).maybeSingle(),
    ]);
    const child = (a as { first_name: string | null } | null)?.first_name ?? "";
    const teamName = (team as { name: string | null } | null)?.name ?? "";
    const ids = await guardianIds(n.orgId, n.familyId, n.athleteId);
    if (!ids.length) return;
    const { data: profs } = await admin.from("profiles").select("id,email,locale,locale_set_at").eq("org_id", n.orgId).in("id", ids);
    const key = n.state === "declined" ? "declined" : n.state === "moved" ? "moved" : "approved";
    for (const p of (profs ?? []) as { id: string; email: string | null; locale: string | null; locale_set_at: string | null }[]) {
      const org = await getOrgEmailContext(n.orgId, p.locale_set_at ? p.locale : null);
      const t = emailTranslator(org.brand);
      const title = t.dynamic(`teamRequests.notify.${key}Title`, { child, team: teamName });
      const lines = [t.dynamic(`teamRequests.notify.${key}Body`, { child, team: teamName })];
      if (n.note) lines.push(t("teamRequests.notify.note", { note: n.note }));
      // In-app row + e-mail, then the phone push (opted-in devices only).
      await dispatchNotification({ orgId: n.orgId, type: "announcement", recipientProfileId: p.id, toEmail: p.email, vars: { title, message: lines.join("\n\n") } });
      await pushOnly({ orgId: n.orgId, profileIds: [p.id], category: "announcements", title, body: lines[0], path: "/parent/athletes", tag: `team-request-${n.athleteId}` });
    }
  } catch (e) {
    logError("teams.notifyTeamDecision", e);
  }
}

/** New request: the coaches of the team and the club admins (in-app + push). */
export async function notifyTeamRequestStaff(n: { orgId: string; teamId: string; athleteId: string }): Promise<void> {
  try {
    const admin = createAdminClient();
    const [{ data: a }, { data: team }, { data: coaches }, { data: admins }] = await Promise.all([
      admin.from("athletes").select("first_name").eq("id", n.athleteId).eq("org_id", n.orgId).maybeSingle(),
      admin.from("teams").select("name").eq("id", n.teamId).eq("org_id", n.orgId).maybeSingle(),
      admin.from("team_coaches").select("coaches(profile_id)").eq("team_id", n.teamId).eq("org_id", n.orgId),
      admin.from("staff_roles").select("profile_id").eq("org_id", n.orgId).eq("role", "admin"),
    ]);
    const child = (a as { first_name: string | null } | null)?.first_name ?? "";
    const teamName = (team as { name: string | null } | null)?.name ?? "";
    const coachIds = ((coaches ?? []) as unknown as { coaches: { profile_id: string | null } | null }[])
      .map((c) => c.coaches?.profile_id).filter((x): x is string => !!x);
    const adminIds = ((admins ?? []) as { profile_id: string }[]).map((r) => r.profile_id);
    const build = ({ t }: { t: Parameters<Parameters<typeof notifyMembers>[0]["build"]>[0]["t"] }) =>
      ({ title: t("teamRequests.notify.newTitle", { child, team: teamName }) });
    if (coachIds.length) {
      await notifyMembers({ orgId: n.orgId, profileIds: coachIds, category: "announcements", type: "practice", app: "coach",
        build: (ctx) => ({ ...build(ctx), path: "/coach/approvals" }) });
    }
    const onlyAdmins = adminIds.filter((id) => !coachIds.includes(id));
    if (onlyAdmins.length) {
      await notifyMembers({ orgId: n.orgId, profileIds: onlyAdmins, category: "announcements", type: "practice", app: "admin",
        build: (ctx) => ({ ...build(ctx), path: "/admin/approvals" }) });
    }
  } catch (e) {
    logError("teams.notifyTeamRequestStaff", e);
  }
}

/** After a family enrolled a child on a club team by itself: a "New player" notice per team still to confirm. */
export async function notifyNewPlayers(n: { orgId: string; athleteId: string }): Promise<void> {
  try {
    const admin = createAdminClient();
    const { data } = await admin.from("team_join_requests").select("team_id")
      .eq("org_id", n.orgId).eq("athlete_id", n.athleteId).eq("status", "pending");
    const teams = Array.from(new Set(((data ?? []) as { team_id: string }[]).map((r) => r.team_id)));
    for (const teamId of teams) await notifyTeamRequestStaff({ orgId: n.orgId, teamId, athleteId: n.athleteId });
  } catch (e) {
    logError("teams.notifyNewPlayers", e);
  }
}
