import "server-only";
import { createClient } from "@/lib/supabase/server";
import { getSessionUser } from "@/lib/auth/get-user";

/**
 * "Needs a team": players enrolled in / signed up for a team programme who
 * are on none of its teams (migration 20250420107300_team_placement.sql).
 * The SQL function scopes the rows: admins see the whole club, coaches the
 * programmes and teams they coach.
 */

type Rpc = { rpc: (fn: string, args?: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }> };

type QueueRow = {
  program_id: string; program_name: string; athlete_id: string; first_name: string; last_name: string; birth_year: number | null;
  source: "selection" | "registration"; status: string; application_id: string | null; registration_id: string | null;
  division_id: string | null; division_name: string | null; suggested_team_id: string | null; program_team_ids: string[] | null;
  since: string | null;
};

export type PlacementTeam = { id: string; name: string; programId: string | null };

export type PlacementItem = {
  key: string;
  programId: string;
  programName: string;
  athleteId: string;
  name: string;
  birthYear: number | null;
  source: "selection" | "registration";
  status: string;
  divisionName: string | null;
  suggestedTeamId: string | null;
  programTeamIds: string[];
  since: string | null;
};

export type PlacementQueue = { items: PlacementItem[]; teams: PlacementTeam[]; canLink: boolean; error: string | null };

export async function getPlacementQueue(opts: { programId?: string | null; teamIds?: string[] } = {}): Promise<PlacementQueue> {
  const me = await getSessionUser();
  if (!me?.orgId) return { items: [], teams: [], canLink: false, error: null };
  const db = (await createClient()) as unknown as Rpc & { from: (t: string) => any };
  const { data, error } = await db.rpc("team_placement_queue", { p_program: opts.programId ?? null });
  if (error) return { items: [], teams: [], canLink: false, error: error.message };
  let rows = (data ?? []) as QueueRow[];
  // On a team page: only players whose programme uses this team (or who have no team option yet).
  if (opts.teamIds?.length) {
    const ids = new Set(opts.teamIds);
    rows = rows.filter((r) => (r.program_team_ids ?? []).some((id) => ids.has(id)) || !(r.program_team_ids ?? []).length);
  }
  const isAdmin = me.roles.includes("admin");
  const { data: teamRows } = await db.from("teams").select("id,name,program_id").eq("org_id", me.orgId).eq("is_active", true).order("name");
  let teams = ((teamRows ?? []) as { id: string; name: string; program_id: string | null }[])
    .map((t) => ({ id: t.id, name: t.name, programId: t.program_id }));
  if (!isAdmin) {
    // Coaches: their own teams plus the teams of programmes they coach.
    const { data: own } = await db.from("team_coaches").select("team_id, coaches!inner(profile_id)").eq("coaches.profile_id", me.id);
    const allowed = new Set<string>(((own ?? []) as { team_id: string }[]).map((r) => r.team_id));
    for (const r of rows) for (const id of r.program_team_ids ?? []) allowed.add(id);
    teams = teams.filter((t) => allowed.has(t.id));
  }
  return {
    error: null,
    canLink: isAdmin,
    teams,
    items: rows.map((r) => ({
      key: `${r.program_id}:${r.athlete_id}`,
      programId: r.program_id,
      programName: r.program_name,
      athleteId: r.athlete_id,
      name: `${r.first_name ?? ""} ${r.last_name ?? ""}`.trim(),
      birthYear: r.birth_year,
      source: r.source,
      status: r.status,
      divisionName: r.division_name,
      suggestedTeamId: r.suggested_team_id,
      programTeamIds: r.program_team_ids ?? [],
      since: r.since,
    })),
  };
}
