import "server-only";
import { createClient } from "@/lib/supabase/server";
import { getSessionUser } from "@/lib/auth/get-user";
import { logError } from "@/lib/log";

/**
 * Team requests (migration 20250420107400_team_join_requests.sql). The SQL
 * functions scope every read: a family sees only its own children's
 * requests; admins see every request; coaches see the ones for teams they
 * coach. The org always comes from the signed-in user.
 */

type Rpc = { rpc: (fn: string, args?: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }> };

async function db(): Promise<Rpc & Awaited<ReturnType<typeof createClient>>> {
  return (await createClient()) as unknown as Rpc & Awaited<ReturnType<typeof createClient>>;
}

export type TeamOption = {
  id: string; name: string; ageGroup: string | null; gender: string | null; level: string | null; sport: string | null; fit: number; suggested: boolean;
};

export type MyTeamRequest = {
  id: string; athleteId: string; teamId: string; teamName: string; status: "pending" | "approved" | "declined" | "cancelled";
  note: string | null; createdAt: string; decidedAt: string | null;
};

export type QueueRequest = {
  id: string; athleteId: string; name: string; birthYear: number | null; gender: string | null; familyName: string | null;
  teamId: string; teamName: string; ageGroup: string | null; teamGender: string | null; fit: number; movedFrom: string | null; createdAt: string;
};

export type SimpleTeam = { id: string; name: string; ageGroup: string | null; gender: string | null };

/** Teams a child may ask for, best fit first (guardian or admin). */
export async function getTeamOptions(athleteId: string): Promise<TeamOption[]> {
  const { data, error } = await (await db()).rpc("team_join_options", { p_athlete: athleteId });
  if (error) { logError("team_join_options", error); return []; }
  return ((data ?? []) as { team_id: string; name: string; age_group: string | null; gender: string | null; level: string | null; sport: string | null; fit: number; suggested: boolean }[])
    .map((r) => ({ id: r.team_id, name: r.name, ageGroup: r.age_group, gender: r.gender, level: r.level, sport: r.sport, fit: r.fit, suggested: r.suggested }));
}

/** The caller's children's requests: open ones and those decided in the last 30 days. */
export async function getMyTeamRequests(): Promise<MyTeamRequest[]> {
  const { data, error } = await (await db()).rpc("my_team_requests");
  if (error) { logError("my_team_requests", error); return []; }
  return ((data ?? []) as { request_id: string; athlete_id: string; team_id: string; team_name: string; status: MyTeamRequest["status"]; decision_note: string | null; created_at: string; decided_at: string | null }[])
    .map((r) => ({ id: r.request_id, athleteId: r.athlete_id, teamId: r.team_id, teamName: r.team_name, status: r.status, note: r.decision_note, createdAt: r.created_at, decidedAt: r.decided_at }));
}

/** "Needs you": open team requests (admin: all, coach: own teams) + the teams to move them to. */
export async function getTeamRequestQueue(): Promise<{ items: QueueRequest[]; teams: SimpleTeam[]; isAdmin: boolean }> {
  const me = await getSessionUser();
  if (!me?.orgId || !(me.roles.includes("admin") || me.roles.includes("coach"))) return { items: [], teams: [], isAdmin: false };
  const client = await db();
  const [{ data, error }, teams] = await Promise.all([client.rpc("team_join_queue"), getRequestableTeams()]);
  if (error) logError("team_join_queue", error);
  const items = ((data ?? []) as { request_id: string; athlete_id: string; first_name: string; last_name: string; birth_year: number | null; gender: string | null; family_name: string | null; team_id: string; team_name: string; age_group: string | null; team_gender: string | null; fit: number; moved_from_team: string | null; created_at: string }[])
    .map((r) => ({
      id: r.request_id, athleteId: r.athlete_id, name: `${r.first_name} ${r.last_name}`.trim(), birthYear: r.birth_year, gender: r.gender,
      familyName: r.family_name, teamId: r.team_id, teamName: r.team_name, ageGroup: r.age_group, teamGender: r.team_gender, fit: r.fit,
      movedFrom: r.moved_from_team, createdAt: r.created_at,
    }));
  return { items, teams, isAdmin: me.roles.includes("admin") };
}

/** Active teams of the club that take requests (selection rosters are managed by their programme). */
export async function getRequestableTeams(): Promise<SimpleTeam[]> {
  const client = await db();
  const [{ data: teams }, { data: divs }] = await Promise.all([
    client.from("teams").select("id,name,age_group,gender").eq("is_active", true).order("name"),
    client.from("program_divisions").select("team_id").not("team_id", "is", null),
  ]);
  // Same rule as ta_is_selection_team: a team behind a programme division is managed by that programme.
  const selection = new Set(((divs ?? []) as { team_id: string }[]).map((d) => d.team_id));
  return ((teams ?? []) as { id: string; name: string; age_group: string | null; gender: string | null }[])
    .filter((x) => !selection.has(x.id))
    .map((x) => ({ id: x.id, name: x.name, ageGroup: x.age_group, gender: x.gender }));
}

export async function getTeamRequestCount(): Promise<number> {
  const { data, error } = await (await db()).rpc("team_join_pending_count");
  if (error) return 0;
  return typeof data === "number" ? data : 0;
}

/** Club setting: new parent sign-ups paused (admins switch it in Settings, Privacy). */
export async function getSignupsPaused(): Promise<boolean> {
  const me = await getSessionUser();
  if (!me?.orgId) return false;
  const { data, error } = await (await db()).rpc("org_parent_signups_paused", { p_org: me.orgId });
  if (error) return false;
  return data === true;
}

/** Children of the club, for the admin "Add players" picker (admin RLS: same org). */
export async function getPlaceableAthletes(teamId: string): Promise<{ id: string; name: string; birthYear: number | null; gender: string | null; onTeam: boolean }[]> {
  const me = await getSessionUser();
  if (!me?.orgId || !me.roles.includes("admin")) return [];
  const client = await db();
  const [{ data: athletes }, { data: members }] = await Promise.all([
    client.from("athletes").select("id,first_name,last_name,dob,gender").eq("org_id", me.orgId).is("archived_at", null).eq("status", "active").order("last_name").limit(2000),
    client.from("team_memberships").select("athlete_id,status,left_on").eq("team_id", teamId),
  ]);
  const on = new Set(((members ?? []) as { athlete_id: string; status: string; left_on: string | null }[])
    .filter((m) => m.status !== "inactive" && !m.left_on).map((m) => m.athlete_id));
  return ((athletes ?? []) as { id: string; first_name: string; last_name: string; dob: string | null; gender: string | null }[])
    .map((a) => ({ id: a.id, name: `${a.first_name} ${a.last_name}`.trim(), birthYear: a.dob ? Number(a.dob.slice(0, 4)) : null, gender: a.gender, onTeam: on.has(a.id) }));
}
