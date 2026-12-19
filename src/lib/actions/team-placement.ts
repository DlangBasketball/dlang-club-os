"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { requireRole, type ActionResult } from "@/lib/people/server";
import { logError } from "@/lib/log";

/**
 * Place a player on a team from "Needs a team". The SQL function
 * team_place_player decides who may (admin, the team's coach, a coach of the
 * programme for one of its teams), checks the sign-up and the tenant, and
 * audits the placement.
 */

const placeSchema = z.object({
  teamId: z.string().uuid(),
  athleteId: z.string().uuid(),
  programId: z.string().uuid(),
  link: z.boolean().optional().default(false),
});

const ERRORS: Record<string, string> = {
  TEAM_NOT_FOUND: "teamPlacement.errors.teamNotFound",
  PROGRAM_NOT_FOUND: "teamPlacement.errors.programNotFound",
  ATHLETE_NOT_FOUND: "teamPlacement.errors.athleteNotFound",
  NOT_AUTHORIZED: "teamPlacement.errors.notAuthorized",
  NOT_ENROLLED: "teamPlacement.errors.notEnrolled",
  NOT_REGISTERED: "teamPlacement.errors.notRegistered",
  SELECTION_ROSTER_MANAGED: "teamPlacement.errors.otherProgramme",
  ALREADY_ON_TEAM: "teamPlacement.errors.alreadyOnTeam",
};

function placementErrorKey(message: string | null | undefined): string {
  const code = Object.keys(ERRORS).find((c) => (message ?? "").includes(c));
  return code ? ERRORS[code] : "teamPlacement.errors.failed";
}

export async function placeOnTeam(input: z.input<typeof placeSchema>): Promise<ActionResult<{ linked: boolean }>> {
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me) return { ok: false, error: t("teamPlacement.errors.notAuthorized") };
  const p = placeSchema.safeParse(input);
  if (!p.success) return { ok: false, error: t("teamPlacement.errors.failed") };
  const db = (await createClient()) as unknown as {
    rpc: (fn: string, args: Record<string, unknown>) => Promise<{ data: { linked?: boolean } | null; error: { message: string } | null }>;
  };
  const { data, error } = await db.rpc("team_place_player", {
    p_team: p.data.teamId, p_athlete: p.data.athleteId, p_program: p.data.programId, p_link: p.data.link,
  });
  if (error) {
    const key = placementErrorKey(error.message);
    if (key === "teamPlacement.errors.failed") logError("team_place_player", error);
    return { ok: false, error: t.dynamic(key) };
  }
  for (const path of ["/admin/teams", `/admin/teams/${p.data.teamId}`, `/admin/athletes/${p.data.athleteId}`, "/admin/approvals",
    "/admin/selection", "/admin/registrations", "/coach/team", "/coach/selection", "/coach", "/parent"]) revalidatePath(path);
  revalidatePath(`/admin/programs/${p.data.programId}`);
  return { ok: true, message: t(data?.linked ? "teamPlacement.placedLinked" : "teamPlacement.placed"), data: { linked: !!data?.linked } };
}
