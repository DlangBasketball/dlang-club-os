"use server";

import { orgCanWrite } from "@/lib/platform/org-entitlements";
import { assertFeature } from "@/lib/upgrades/server";
import { randomUUID } from "node:crypto";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getSessionUser } from "@/lib/auth/get-user";
import { getFormatter, getLocaleContext, getTranslations } from "@/lib/i18n/server";
import { dbErrorKey, eventScopeSchema, reasonSchema, shiftOccurrences, zodErrorKey, type EventScope } from "@/lib/club-ops/validation";
import { sportsDb, type ConflictRow } from "./db";
import { notifyEventChange } from "@/lib/family/notify";
import { notifyWebsite } from "@/lib/website/webhooks";
import { TEAM_SLUG_RE } from "@/lib/teams/slug";
import { createClient } from "@/lib/supabase/server";
import { attendanceErrorCode } from "@/lib/attendance/types";
import { CLUB_TZ } from "./time";
import { createAdminClient } from "@/lib/supabase/admin";
import { zonedWallTimeToUtc } from "@/lib/format";
import { firstOccurrence } from "./weekly-plan";
import { allSkippedMessage, decideRules, planSeriesWithRules, rulesMode, type RuleSkip, type RuleWindow, type RulesDecision } from "./rules-override";
import { localDay } from "@/lib/attendance/schedule";

export type ActionResult<T = undefined> = { ok: true; data?: T } | { ok: false; error: string };

const ERR: Record<string, string> = {
  NOT_AUTHORIZED: "You don't have permission to do that.",
  NOT_ON_TEAM: "That athlete isn't on this team.",
  EVENT_CLOSED: "This event is finished or cancelled — RSVPs are closed.",
  EVENT_NOT_FOUND: "That event no longer exists.",
  CROSS_ORG_REFERENCE: "That selection belongs to another organization.",
  NOT_A_GAME: "Scores can only be recorded for games and tournaments.",
};
function friendly(message: string): string {
  if (ERR[message]) return ERR[message];
  if (message.includes("events_space_no_overlap")) return "That court/field is already booked at this time.";
  if (message.includes("team_memberships_jersey_uniq")) return "That jersey number is already taken on this team.";
  if (message.includes("team_memberships_team_id_athlete_id_key")) return "That athlete is already on this team.";
  if (message.includes("seasons_one_current")) return "Another season is already marked as current.";
  if (message.includes("teams_name_per_season")) return "A team with that name already exists in this season.";
  if (message.includes("duplicate key")) return "That already exists.";
  if (message.includes("row-level security")) return ERR.NOT_AUTHORIZED;
  return message;
}

async function requireStaff(roles: ("admin" | "coach")[] = ["admin"]) {
  const me = await getSessionUser();
  if (!me || !me.orgId || !me.roles.some((r) => (roles as string[]).includes(r))) return null;
  return me;
}

const optText = z.string().trim().max(200).optional().transform((v) => (v ? v : null));
const uuid = z.string().uuid();
const optUuid = z.union([z.string().uuid(), z.literal(""), z.null()]).optional().transform((v) => (v ? v : null));
const parseErr = (e: z.ZodError) => e.issues.map((i) => `${i.path.join(".") || "input"}: ${i.message}`).join("; ");

/** Translated error for the club-ops edit paths (keys under editOps.*). */
async function tErr(key: string): Promise<{ ok: false; error: string }> {
  const t = await getTranslations();
  return { ok: false, error: t.dynamic(key, undefined, t("editOps.errors.generic")) };
}

function revalidateAll(teamId?: string | null) {
  revalidatePath("/admin/teams");
  if (teamId) revalidatePath(`/admin/teams/${teamId}`);
  revalidatePath("/admin/schedule");
  revalidatePath("/coach/team");
  revalidatePath("/coach/trainings");
  revalidatePath("/coach/calendar");
  revalidatePath("/coach/schedule");
  revalidatePath("/coach", "layout");
  revalidatePath("/admin/calendar");
  revalidatePath("/parent/schedule");
  revalidatePath("/parent/calendar");
}

// ===========================================================================
// Seasons
// ===========================================================================
const SeasonInput = z.object({
  name: z.string().trim().min(1).max(80),
  startsOn: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  endsOn: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  isCurrent: z.boolean().default(false),
}).refine((s) => s.endsOn >= s.startsOn, { message: "End date must be after start date", path: ["endsOn"] });
export type SeasonInput = z.input<typeof SeasonInput>;

export async function createSeason(input: SeasonInput): Promise<ActionResult<{ id: string }>> {
  const me = await requireStaff();
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const p = SeasonInput.safeParse(input);
  if (!p.success) return { ok: false, error: parseErr(p.error) };
  const db = await sportsDb();
  if (p.data.isCurrent) await db.from("seasons").update({ is_current: false }).eq("org_id", me.orgId!).eq("is_current", true);
  const { data, error } = await db.from("seasons")
    .insert({ org_id: me.orgId, name: p.data.name, starts_on: p.data.startsOn, ends_on: p.data.endsOn, is_current: p.data.isCurrent })
    .select("id").single();
  if (error) return { ok: false, error: friendly(error.message) };
  revalidateAll();
  return { ok: true, data: { id: data.id } };
}

// ===========================================================================
// Venues
// ===========================================================================
const VenueInput = z.object({
  name: z.string().trim().min(1).max(120),
  address: optText,
  city: optText,
  capacity: z.number().int().min(0).max(200000).nullable().optional(),
  spaces: z.array(z.string().trim().min(1).max(80)).max(40).default([]),
});
export type VenueInput = z.input<typeof VenueInput>;

export async function createVenue(input: VenueInput): Promise<ActionResult<{ id: string }>> {
  const me = await requireStaff();
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const p = VenueInput.safeParse(input);
  if (!p.success) return { ok: false, error: parseErr(p.error) };
  const db = await sportsDb();
  const { data, error } = await db.from("venues")
    .insert({ org_id: me.orgId, name: p.data.name, address: p.data.address, city: p.data.city, capacity: p.data.capacity ?? null })
    .select("id").single();
  if (error) return { ok: false, error: friendly(error.message) };
  const spaces = Array.from(new Set(p.data.spaces));
  if (spaces.length) {
    const { error: sErr } = await db.from("venue_spaces").insert(spaces.map((name) => ({ org_id: me.orgId, venue_id: data.id, name })));
    if (sErr) return { ok: false, error: friendly(sErr.message) };
  }
  revalidatePath("/admin/schedule/venues");
  return { ok: true, data: { id: data.id } };
}

export async function addVenueSpace(venueId: string, name: string): Promise<ActionResult> {
  const me = await requireStaff();
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const n = z.string().trim().min(1).max(80).safeParse(name);
  if (!uuid.safeParse(venueId).success || !n.success) return { ok: false, error: "Enter a name" };
  const db = await sportsDb();
  const { error } = await db.from("venue_spaces").insert({ org_id: me.orgId, venue_id: venueId, name: n.data });
  if (error) return { ok: false, error: friendly(error.message) };
  revalidatePath("/admin/schedule/venues");
  return { ok: true };
}

const VenueUpdate = z.object({
  name: z.string().trim().min(1, "editOps.errors.nameRequired").max(120, "editOps.errors.tooLong"),
  address: z.string().trim().max(200, "editOps.errors.tooLong").optional().transform((v) => (v ? v : null)),
  city: z.string().trim().max(100, "editOps.errors.tooLong").optional().transform((v) => (v ? v : null)),
  capacity: z.number().int().min(0).max(200000).nullable().optional(),
});
export type VenueUpdateInput = z.input<typeof VenueUpdate>;

/** Edit a club venue (admin). Events keep pointing at it, so changes show everywhere. */
export async function updateVenue(venueId: string, input: VenueUpdateInput): Promise<ActionResult> {
  const me = await requireStaff();
  if (!me) return tErr("editOps.errors.notPermitted");
  if (!uuid.safeParse(venueId).success) return tErr("editOps.errors.invalidRequest");
  const p = VenueUpdate.safeParse(input);
  if (!p.success) return tErr(zodErrorKey(p.error));
  const db = await sportsDb();
  const { data, error } = await db.from("venues")
    .update({ name: p.data.name, address: p.data.address, city: p.data.city, capacity: p.data.capacity ?? null })
    .eq("id", venueId).eq("org_id", me.orgId!).select("id");
  if (error) return error.message.includes("duplicate key") ? tErr("editOps.errors.venueExists") : tErr(dbErrorKey(error.message));
  if (!data?.length) return tErr("editOps.errors.notFound");
  revalidatePath("/admin/schedule/venues");
  revalidateAll();
  return { ok: true };
}

export async function setVenueActive(venueId: string, active: boolean): Promise<ActionResult> {
  const me = await requireStaff();
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const db = await sportsDb();
  const { error } = await db.from("venues").update({ is_active: active }).eq("id", venueId);
  if (error) return { ok: false, error: friendly(error.message) };
  revalidatePath("/admin/schedule/venues");
  return { ok: true };
}

// ===========================================================================
// Teams
// ===========================================================================
const TeamInput = z.object({
  name: z.string().trim().min(1).max(120),
  seasonId: optUuid,
  programId: optUuid,
  sport: optText,
  ageGroup: optText,
  gender: optText,
  level: optText,
  color: z.union([z.string().regex(/^#[0-9A-Fa-f]{6}$/), z.literal(""), z.null()]).optional().transform((v) => (v ? v : null)),
  notes: z.string().trim().max(2000).optional().transform((v) => (v ? v : null)),
  isActive: z.boolean().default(true),
  /** Season club membership fee. Omitted: unchanged. "": none. */
  seasonFee: z.union([z.literal(""), z.string().trim().regex(/^\d{1,7}(\.\d{1,2})?$/).transform(Number), z.number().min(0).max(1000000)]).optional(),
  /** Web address. Omitted: unchanged. "": automatic (generated from the name by the database). */
  slug: z.union([z.string().trim().regex(TEAM_SLUG_RE), z.literal("")]).optional(),
  coaches: z.array(z.object({ coachId: uuid, role: z.enum(["head", "assistant", "manager", "trainer"]) })).max(20).default([]),
});
export type TeamInput = z.input<typeof TeamInput>;

// Diff-based: unchanged assignments are kept, so the youth-team compliance
// check (team_coaches insert trigger) only runs for newly added coaches.
async function syncCoaches(teamId: string, orgId: string, coaches: { coachId: string; role: string }[]) {
  const db = await sportsDb();
  const unique = Array.from(new Map(coaches.map((c) => [c.coachId, c])).values());
  const { data: current, error: rErr } = await db.from("team_coaches").select("coach_id,role").eq("team_id", teamId);
  if (rErr) return rErr.message;
  const cur = new Map(((current ?? []) as { coach_id: string; role: string }[]).map((c) => [c.coach_id, c.role]));
  const keep = new Set(unique.map((c) => c.coachId));
  const removed = [...cur.keys()].filter((id) => !keep.has(id));
  if (removed.length) {
    const { error } = await db.from("team_coaches").delete().eq("team_id", teamId).in("coach_id", removed);
    if (error) return error.message;
  }
  for (const c of unique.filter((c) => cur.has(c.coachId) && cur.get(c.coachId) !== c.role)) {
    const { error } = await db.from("team_coaches").update({ role: c.role }).eq("team_id", teamId).eq("coach_id", c.coachId);
    if (error) return error.message;
  }
  const added = unique.filter((c) => !cur.has(c.coachId));
  if (!added.length) return null;
  const { error } = await db.from("team_coaches").insert(added.map((c) => ({ team_id: teamId, coach_id: c.coachId, org_id: orgId, role: c.role })));
  return error?.message ?? null;
}

export async function saveTeam(id: string | null, input: TeamInput): Promise<ActionResult<{ id: string }>> {
  await assertFeature("multi_team");
  const me = await requireStaff();
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const p = TeamInput.safeParse(input);
  if (!p.success) {
    if (p.error.issues.some((i) => i.path[0] === "slug")) return tErr("editOps.teams.slugInvalid");
    return { ok: false, error: parseErr(p.error) };
  }
  const t = p.data;
  const row = {
    name: t.name, season_id: t.seasonId, program_id: t.programId, sport: t.sport, age_group: t.ageGroup,
    gender: t.gender, level: t.level, color: t.color, notes: t.notes, is_active: t.isActive,
    // Slug: the trigger trg_teams_slug keeps it automatic (follows renames) unless an admin sets one.
    ...(t.slug === undefined ? {} : { slug: t.slug || null }),
    ...(t.seasonFee === undefined ? {} : { season_fee: t.seasonFee === "" ? null : Math.round(t.seasonFee * 100) / 100 }),
  };
  const db = await sportsDb();
  let teamId = id;
  if (id) {
    const { error } = await db.from("teams").update(row).eq("id", id).eq("org_id", me.orgId!);
    if (error) return error.message.includes("uq_teams_org_slug") ? tErr("editOps.teams.slugTaken") : { ok: false, error: friendly(error.message) };
  } else {
    const { data, error } = await db.from("teams").insert({ ...row, org_id: me.orgId }).select("id").single();
    if (error) return error.message.includes("uq_teams_org_slug") ? tErr("editOps.teams.slugTaken") : { ok: false, error: friendly(error.message) };
    teamId = data.id;
  }
  const cErr = await syncCoaches(teamId!, me.orgId!, t.coaches);
  if (cErr && cErr.includes("COACH_COMPLIANCE_MISSING")) {
    // Youth team + club setting: mandatory checks missing (admin override on the staff compliance page).
    return { ok: false, error: (await getTranslations())("clubadmin.errors.codes.COACH_COMPLIANCE_MISSING") };
  }
  if (cErr) return { ok: false, error: friendly(cErr) };
  revalidateAll(teamId);
  notifyWebsite(me.orgId, "teams", "events");
  return { ok: true, data: { id: teamId! } };
}

// ===========================================================================
// Roster (admin, or coach of the team — RLS enforces the coach scope)
// ===========================================================================
const MemberInput = z.object({
  athleteId: uuid,
  jerseyNumber: z.number().int().min(0).max(999).nullable().optional(),
  position: optText,
  status: z.enum(["active", "trial", "injured", "inactive"]).default("active"),
});
export type MemberInput = z.input<typeof MemberInput>;

export async function addTeamMember(teamId: string, input: MemberInput): Promise<ActionResult> {
  await assertFeature("multi_team");
  const me = await requireStaff(["admin", "coach"]);
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const p = MemberInput.safeParse(input);
  if (!p.success || !uuid.safeParse(teamId).success) return { ok: false, error: p.success ? "Invalid team" : parseErr(p.error) };
  const db = await sportsDb();
  const { error } = await db.from("team_memberships").insert({
    org_id: me.orgId, team_id: teamId, athlete_id: p.data.athleteId,
    jersey_number: p.data.jerseyNumber ?? null, position: p.data.position, status: p.data.status,
  });
  if (error) return { ok: false, error: friendly(error.message) };
  revalidateAll(teamId);
  notifyWebsite(me.orgId, "teams");
  return { ok: true };
}

export async function updateTeamMember(membershipId: string, teamId: string, input: Omit<MemberInput, "athleteId">): Promise<ActionResult> {
  await assertFeature("multi_team");
  const me = await requireStaff(["admin", "coach"]);
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const p = MemberInput.omit({ athleteId: true }).safeParse(input);
  if (!p.success) return { ok: false, error: parseErr(p.error) };
  const db = await sportsDb();
  const { error } = await db.from("team_memberships").update({
    jersey_number: p.data.jerseyNumber ?? null, position: p.data.position, status: p.data.status,
    left_on: p.data.status === "inactive" ? new Date().toISOString().slice(0, 10) : null,
  }).eq("id", membershipId);
  if (error) return { ok: false, error: friendly(error.message) };
  revalidateAll(teamId);
  notifyWebsite(me.orgId, "teams");
  return { ok: true };
}

export async function removeTeamMember(membershipId: string, teamId: string): Promise<ActionResult> {
  await assertFeature("multi_team");
  const me = await requireStaff(["admin", "coach"]);
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const db = await sportsDb();
  let { error } = await db.from("team_memberships").delete().eq("id", membershipId);
  if (error?.message.includes("MEMBERSHIP_HAS_ATTENDANCE")) {
    // Used by team attendance: keep the history, end the membership today.
    ({ error } = await db.from("team_memberships").update({ status: "inactive" }).eq("id", membershipId));
  }
  if (error) return { ok: false, error: friendly(error.message) };
  revalidateAll(teamId);
  notifyWebsite(me.orgId, "teams");
  return { ok: true };
}

// ===========================================================================
// Events
// ===========================================================================
const EventInput = z.object({
  teamId: optUuid,
  type: z.enum(["training", "game", "tournament", "meeting", "other"]),
  title: optText,
  venueId: optUuid,
  spaceId: optUuid,
  locationText: optText,
  startsAt: z.string().datetime({ offset: true }),
  endsAt: z.string().datetime({ offset: true }),
  opponent: optText,
  homeAway: z.union([z.enum(["home", "away", "neutral"]), z.literal(""), z.null()]).optional().transform((v) => (v ? v : null)),
  notes: z.string().trim().max(2000).optional().transform((v) => (v ? v : null)),
  status: z.enum(["scheduled", "postponed", "cancelled", "completed"]).default("scheduled"),
  /** Repeat weekly this many extra times (training blocks). */
  repeatWeeks: z.number().int().min(0).max(52).default(0),
  /**
   * Repeat weekly until this date (club time zone, inclusive); overrides
   * repeatWeeks. The form defaults it to the season's training end.
   */
  repeatUntil: z.union([z.string().regex(/^\d{4}-\d{2}-\d{2}$/), z.literal(""), z.null()]).optional().transform((v) => (v ? v : null)),
  /** Away game / other location: optional place name (address goes in locationText). */
  locationName: optText,
  /** Create this venue for the club and use it (admin only). */
  newVenue: z.object({
    name: z.string().trim().min(1, "editOps.errors.nameRequired").max(120, "editOps.errors.tooLong"),
    address: optText,
    city: optText,
  }).nullable().optional(),
}).refine((e) => Date.parse(e.endsAt) > Date.parse(e.startsAt), { message: "End must be after start", path: ["endsAt"] })
  .refine((e) => Date.parse(e.endsAt) - Date.parse(e.startsAt) <= 14 * 864e5, { message: "Events can last at most 14 days", path: ["endsAt"] })
  .refine((e) => !e.spaceId || e.venueId, { message: "Pick a venue for the court/field", path: ["spaceId"] });
export type EventInput = z.input<typeof EventInput>;

export type ConflictWarning = {
  eventId: string; label: string; startsAt: string; endsAt: string; sameSpace: boolean; spaceName: string | null;
  /** venue: same place at the same time; coach: one of the team's coaches is with another team then. */
  kind?: "venue" | "coach";
};
/** skipped: weekly dates of a new training series left out (outside the season's training window / inside a club break). */
/**
 * Dates of a new training series that fall in a club break or outside the
 * season's training window. Nothing was saved: the form lists them and asks
 * "Create anyway" (overrideRules) or "Skip these dates" (skipRuleDates).
 */
export type RulesSkippedResult = {
  ok: false; error: "RulesSkipped"; skipped: RuleSkip[]; remaining: number; window: RuleWindow;
  /** Translated summary (all dates affected: states the real reason). */
  message: string;
};
export type SaveEventResult =
  | ActionResult<{ ids: string[]; skipped?: { date: string; reason: "outside_window" | "break" }[]; overridden?: number }>
  | { ok: false; error: string; conflicts: ConflictWarning[] }
  | RulesSkippedResult;

/** Translated "nothing can be created" message naming the break / window. */
async function rulesMessage(orgId: string, skipped: RuleSkip[], window: RuleWindow): Promise<string> {
  const [t, f, ctx] = await Promise.all([getTranslations(orgId), getFormatter(orgId), getLocaleContext(orgId)]);
  return allSkippedMessage((k, v) => t.dynamic(k, v), f, skipped, window, ctx.locale);
}

/** Ask / nothing left: the result for the form; null when the decision is to proceed. */
async function rulesStop(orgId: string, d: RulesDecision, window: RuleWindow): Promise<SaveEventResult | null> {
  if (d.kind === "proceed") return null;
  const message = d.kind === "empty" || (d.kind === "prompt" && d.remaining === 0) ? await rulesMessage(orgId, d.skipped, window) : "";
  if (d.kind === "empty") return { ok: false, error: message };
  return { ok: false, error: "RulesSkipped", skipped: d.skipped, remaining: d.remaining, window, message };
}

/**
 * Training window of a season and the club breaks that apply to it, plus the
 * club time zone (recurring trainings never land outside / inside them).
 */
async function trainingRules(orgId: string, seasonId: string | null) {
  const db = await createClient();
  const [season, breaks, settings] = await Promise.all([
    seasonId ? db.from("seasons").select("training_starts_on,training_ends_on").eq("id", seasonId).eq("org_id", orgId).maybeSingle() : Promise.resolve({ data: null }),
    db.from("club_training_breaks").select("starts_on,ends_on,season_id,label").eq("org_id", orgId),
    db.rpc("attendance_settings"),
  ]);
  const s = season.data as { training_starts_on: string | null; training_ends_on: string | null } | null;
  const tz = (settings.data as { timezone?: string } | null)?.timezone || CLUB_TZ;
  return {
    timeZone: tz,
    window: s ? { startsOn: s.training_starts_on, endsOn: s.training_ends_on } : null,
    breaks: ((breaks.data ?? []) as { starts_on: string; ends_on: string; season_id: string | null; label: string | null }[])
      .filter((b) => !b.season_id || b.season_id === seasonId)
      .map((b) => ({ startsOn: b.starts_on, endsOn: b.ends_on, label: b.label })),
  };
}

const toWarning = (c: ConflictRow): ConflictWarning => ({
  eventId: c.event_id, label: c.title ?? `${c.team_name ?? "Club"} · ${c.type}`, startsAt: c.starts_at, endsAt: c.ends_at,
  sameSpace: c.same_space, spaceName: c.space_name,
});

/** Pre-flight conflict check (used by the form to warn before saving). */
export async function checkEventConflicts(args: { venueId: string | null; spaceId: string | null; startsAt: string; endsAt: string; excludeEventId?: string | null }): Promise<ConflictWarning[]> {
  if (!args.venueId || !Date.parse(args.startsAt) || !Date.parse(args.endsAt)) return [];
  const db = await sportsDb();
  const { data } = await db.rpc("event_conflicts", { p_venue: args.venueId, p_space: args.spaceId, p_start: args.startsAt, p_end: args.endsAt, p_exclude_event: args.excludeEventId ?? null });
  return (data ?? []).map(toWarning);
}

/**
 * Coach clashes: sessions of other teams, at overlapping times, that share a
 * coach with this team. Service role (coaches cannot read every team's
 * schedule), always filtered by org_id; only team and coach names and the
 * times are returned.
 */
async function coachClashes(orgId: string, teamId: string, slots: { id: string | null; startsAt: string; endsAt: string }[]): Promise<ConflictWarning[]> {
  if (!slots.length) return [];
  const admin = createAdminClient();
  const { data: mine } = await admin.from("team_coaches").select("coach_id").eq("org_id", orgId).eq("team_id", teamId);
  const coachIds = Array.from(new Set(((mine ?? []) as { coach_id: string }[]).map((r) => r.coach_id)));
  if (!coachIds.length) return [];
  const { data: links } = await admin.from("team_coaches").select("team_id,coach_id,coaches(display_name),teams(name)")
    .eq("org_id", orgId).in("coach_id", coachIds).neq("team_id", teamId);
  type Link = { team_id: string; coach_id: string; coaches: { display_name: string | null } | null; teams: { name: string | null } | null };
  const byTeam = new Map<string, { team: string; coaches: string[] }>();
  for (const l of (links ?? []) as unknown as Link[]) {
    const cur = byTeam.get(l.team_id) ?? { team: l.teams?.name ?? "", coaches: [] };
    if (l.coaches?.display_name) cur.coaches.push(l.coaches.display_name);
    byTeam.set(l.team_id, cur);
  }
  if (!byTeam.size) return [];
  const min = slots.reduce((m, s) => (s.startsAt < m ? s.startsAt : m), slots[0].startsAt);
  const max = slots.reduce((m, s) => (s.endsAt > m ? s.endsAt : m), slots[0].endsAt);
  const { data: evs } = await admin.from("events").select("id,team_id,title,type,starts_at,ends_at")
    .eq("org_id", orgId).in("team_id", Array.from(byTeam.keys())).neq("status", "cancelled")
    .lt("starts_at", max).gt("ends_at", min).limit(1000);
  const own = new Set(slots.map((s) => s.id).filter(Boolean));
  const out: ConflictWarning[] = [];
  for (const ev of (evs ?? []) as { id: string; team_id: string; title: string | null; starts_at: string; ends_at: string }[]) {
    if (own.has(ev.id)) continue;
    const a = Date.parse(ev.starts_at), b = Date.parse(ev.ends_at);
    if (!slots.some((s) => Date.parse(s.startsAt) < b && Date.parse(s.endsAt) > a)) continue;
    const info = byTeam.get(ev.team_id)!;
    out.push({ eventId: ev.id, label: `${Array.from(new Set(info.coaches)).join(", ")} · ${info.team}${ev.title ? ` · ${ev.title}` : ""}`,
      startsAt: ev.starts_at, endsAt: ev.ends_at, sameSpace: false, spaceName: null, kind: "coach" });
  }
  return out.sort((x, y) => x.startsAt.localeCompare(y.startsAt));
}

const SessionsInput = z.object({
  teamId: z.string().uuid(),
  weekdays: z.array(z.number().int().min(1).max(7)).min(1).max(7),
  start: z.string().regex(/^\d{2}:\d{2}$/),
  end: z.string().regex(/^\d{2}:\d{2}$/),
  from: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  until: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  venueId: optUuid,
  spaceId: optUuid,
  locationText: optText,
  title: optText,
  notes: z.string().trim().max(2000).optional().transform((v) => (v ? v : null)),
});
export type SessionsInput = z.input<typeof SessionsInput>;

/**
 * "Add session": one form for coaches and admins. Team, days, time, venue,
 * repeat until: every session of every chosen day is created as ONE series,
 * so it can later be edited or cancelled one at a time, from a date on, or
 * as a whole. Training sessions skip the club's breaks and stay inside the
 * season's training window: dates that do not are returned first as
 * RulesSkipped (nothing saved); `overrideRules` books them anyway
 * (events.rules_override; the database audits each one), `skipRuleDates`
 * leaves them out.
 * Venue and coach clashes are then returned as warnings (nothing saved)
 * unless `force` is set. Sessions appear for every player on the team and
 * their families through the team calendar.
 */
export async function addSessions(input: SessionsInput, force = false, overrideRules = false, skipRuleDates = false): Promise<SaveEventResult> {
  const me = await requireStaff(["admin", "coach"]);
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const p = SessionsInput.safeParse(input);
  if (!p.success) return tErr("editOps.errors.invalidRequest");
  const s = p.data;
  if (s.until < s.from) return tErr("weeklySchedule.errors.untilBeforeFrom");
  if (s.start === s.end) return tErr("weeklySchedule.errors.times");
  const db = await sportsDb();
  const { data: team } = await db.from("teams").select("id,season_id").eq("id", s.teamId).eq("org_id", me.orgId!).maybeSingle();
  if (!team) return tErr("editOps.errors.invalidRequest");
  // Coaches only for the teams they coach (RLS refuses the insert otherwise; say it plainly).
  if (!me.roles.includes("admin")) {
    const { data: ok } = await (db as unknown as { rpc: (fn: string, a: Record<string, unknown>) => Promise<{ data: unknown }> })
      .rpc("coach_coaches_team", { p_team: s.teamId });
    if (ok !== true) return tErr("editOps.errors.notPermitted");
  }
  const rules = await trainingRules(me.orgId!, team.season_id ?? null);
  const tz = rules?.timeZone ?? CLUB_TZ;
  const planned: { startsAt: string; endsAt: string }[] = [];
  let ruleSkips: RuleSkip[] = [];
  for (const wd of Array.from(new Set(s.weekdays)).sort()) {
    const date = firstOccurrence(s.from, wd, s.until);
    if (!date) continue;
    const startsAt = zonedWallTimeToUtc(date, s.start, rules?.timeZone ?? CLUB_TZ)?.toISOString();
    let endsAt = zonedWallTimeToUtc(date, s.end, rules?.timeZone ?? CLUB_TZ)?.toISOString();
    if (!startsAt || !endsAt) return tErr("weeklySchedule.errors.times");
    if (Date.parse(endsAt) <= Date.parse(startsAt)) endsAt = new Date(Date.parse(endsAt) + 864e5).toISOString();
    const plan = planSeriesWithRules({
      startsAt, endsAt, repeatWeeks: 0, repeatUntil: s.until,
      window: rules?.window ?? null, breaks: rules?.breaks ?? [], timeZone: tz, applyRules: true,
    });
    ruleSkips = ruleSkips.concat(plan.skipped);
    planned.push(...plan.all);
  }
  if (!planned.length) return tErr("weeklySchedule.rules.noDates");
  if (planned.length > 400) return tErr("weeklySchedule.errors.tooMany");
  planned.sort((a, b) => a.startsAt.localeCompare(b.startsAt));
  ruleSkips.sort((a, b) => a.date.localeCompare(b.date));
  const decision = decideRules(planned, ruleSkips, rulesMode(overrideRules, skipRuleDates), (o) => localDay(o.startsAt, tz));
  const stop = await rulesStop(me.orgId!, decision, rules?.window ?? null);
  if (stop || decision.kind !== "proceed") return stop ?? tErr("editOps.errors.generic");
  const occurrences = decision.occurrences.map((o) => ({ id: null, ...o }));
  const skipped = decision.skipped.map((x) => ({ date: x.date, reason: x.reason }));

  const venueId = s.venueId;
  if (!force) {
    const all: ConflictWarning[] = [];
    if (venueId) {
      for (const o of occurrences) {
        const found = await checkEventConflicts({ venueId, spaceId: s.spaceId, startsAt: o.startsAt, endsAt: o.endsAt });
        all.push(...found.map((c) => ({ ...c, kind: "venue" as const })));
      }
    }
    all.push(...await coachClashes(me.orgId!, s.teamId, occurrences));
    if (all.length) return { ok: false, error: "Conflict", conflicts: all };
  }

  // SaaS billing (N22): a read-only club creates no new events.
  if (!(await orgCanWrite(me.orgId))) return tErr("saasBilling.readOnlyError");
  const seriesId = occurrences.length > 1 ? randomUUID() : null;
  const { data, error } = await db.from("events").insert(occurrences.map((o) => ({
    org_id: me.orgId, created_by: me.id, team_id: s.teamId, season_id: team.season_id ?? null, type: "training" as const,
    title: s.title, venue_id: venueId, venue_space_id: venueId ? s.spaceId : null,
    location_text: venueId ? null : s.locationText, notes: s.notes, status: "scheduled" as const,
    series_id: seriesId, starts_at: o.startsAt, ends_at: o.endsAt, rules_override: o.override,
  }))).select("id");
  if (error) {
    const code = attendanceErrorCode(error.message);
    return code ? tErr(`teamAttendance.errors.${code}`) : { ok: false, error: friendly(error.message) };
  }
  const ids = (data ?? []).map((r) => r.id);
  revalidateAll(s.teamId);
  notifyWebsite(me.orgId, "events", "results");
  return { ok: true, data: { ids, skipped, overridden: decision.overridden.length } };
}

/**
 * Create (id=null) or update an event. Unless `force` is set, overlapping
 * bookings at the same venue are returned as warnings and nothing is saved.
 * Same-court overlaps are always refused by the database.
 */
export async function saveEvent(
  id: string | null, input: EventInput, force = false, scope: EventScope = "one", overrideRules = false, skipRuleDates = false,
): Promise<SaveEventResult> {
  const me = await requireStaff(["admin", "coach"]);
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const p = EventInput.safeParse(input);
  if (!p.success) {
    const key = zodErrorKey(p.error);
    return key === "editOps.errors.invalidRequest" ? { ok: false, error: parseErr(p.error) } : tErr(key);
  }
  const sc = eventScopeSchema.safeParse(scope);
  if (!sc.success) return tErr("editOps.errors.invalidRequest");
  const e = p.data;
  const isGame = e.type === "game" || e.type === "tournament";
  const db = await sportsDb();

  // "+ New venue": saved to the club's venues for reuse (admins only); an
  // existing venue with the same name is reused instead of duplicated.
  let venueId = e.venueId;
  if (e.newVenue) {
    if (!me.roles.includes("admin")) return tErr("editOps.errors.notPermitted");
    const { data: existing } = await db.from("venues").select("id,name").eq("org_id", me.orgId!).ilike("name", e.newVenue.name).maybeSingle();
    if (existing) venueId = existing.id;
    else {
      const { data: v, error: vErr } = await db.from("venues")
        .insert({ org_id: me.orgId, name: e.newVenue.name, address: e.newVenue.address, city: e.newVenue.city })
        .select("id").single();
      if (vErr || !v) return tErr(dbErrorKey(vErr?.message));
      venueId = v.id;
      revalidatePath("/admin/schedule/venues");
    }
  }
  const spaceId = venueId && venueId === e.venueId ? e.spaceId : null;

  let seasonId: string | null = null;
  if (e.teamId) {
    const { data: team } = await db.from("teams").select("season_id").eq("id", e.teamId).eq("org_id", me.orgId!).maybeSingle();
    seasonId = team?.season_id ?? null;
  }

  // Which rows get which times.
  let targets: { id: string | null; startsAt: string; endsAt: string; override?: boolean }[];
  let overridden: RuleSkip[] = [];
  let seriesId: string | null = null;
  let changedForFamilies = false;
  let skipped: { date: string; reason: "outside_window" | "break" }[] = [];
  if (id) {
    const { data: cur, error: cErr } = await db.from("events").select("id,starts_at,ends_at,series_id,venue_id,location_text,status").eq("id", id).eq("org_id", me.orgId!).maybeSingle();
    if (cErr) return { ok: false, error: friendly(cErr.message) };
    if (!cur) return { ok: false, error: ERR.EVENT_NOT_FOUND };
    // Time or venue moved on a live event: families get an in-app + push notice.
    changedForFamilies = cur.status !== "cancelled" && (
      Date.parse(cur.starts_at) !== Date.parse(e.startsAt) || Date.parse(cur.ends_at) !== Date.parse(e.endsAt)
      || (cur.venue_id ?? null) !== (venueId ?? null) || (!venueId && (cur.location_text ?? null) !== (e.locationText ?? null)));
    targets = [{ id, startsAt: e.startsAt, endsAt: e.endsAt }];
    if ((sc.data === "following" || sc.data === "all") && cur.series_id) {
      let q = db.from("events").select("id,starts_at").eq("org_id", me.orgId!).eq("series_id", cur.series_id).neq("id", cur.id);
      // "all": every session of the series that has not ended yet; "following": the later ones.
      q = sc.data === "all" ? q.gt("ends_at", new Date().toISOString()) : q.gt("starts_at", cur.starts_at);
      const { data: later, error: lErr } = await q.order("starts_at");
      if (lErr) return { ok: false, error: friendly(lErr.message) };
      targets.push(...shiftOccurrences({ oldStart: cur.starts_at, newStart: e.startsAt, newEnd: e.endsAt },
        (later ?? []).map((r) => ({ id: r.id, startsAt: r.starts_at }))));
    }
  } else if (e.repeatWeeks > 0 || e.repeatUntil) {
    // Weekly series: a training series stays inside the season's training
    // window and skips the club's training breaks.
    const isTraining = e.type === "training";
    const rules = isTraining ? await trainingRules(me.orgId!, seasonId) : null;
    const tz = rules?.timeZone ?? CLUB_TZ;
    const plan = planSeriesWithRules({
      startsAt: e.startsAt, endsAt: e.endsAt, repeatWeeks: e.repeatWeeks, repeatUntil: e.repeatUntil,
      window: rules?.window ?? null, breaks: rules?.breaks ?? [], timeZone: tz, applyRules: isTraining,
    });
    const decision = decideRules(plan.all, plan.skipped, rulesMode(overrideRules, skipRuleDates), (o) => localDay(o.startsAt, tz));
    const stop = await rulesStop(me.orgId!, decision, rules?.window ?? null);
    if (stop || decision.kind !== "proceed") return stop ?? tErr("editOps.errors.generic");
    skipped = decision.skipped.map((x) => ({ date: x.date, reason: x.reason }));
    overridden = decision.overridden;
    targets = decision.occurrences.map((o) => ({ id: null, ...o }));
    if (!targets.length) return tErr("editOps.errors.invalidRequest");
    if (targets.length > 1) seriesId = randomUUID();
  } else {
    targets = [{ id: null, startsAt: e.startsAt, endsAt: e.endsAt }];
  }

  if (!force && venueId && e.status !== "cancelled") {
    const all: ConflictWarning[] = [];
    const own = new Set(targets.map((o) => o.id).filter(Boolean));
    for (const o of targets) {
      const found = await checkEventConflicts({ venueId, spaceId, startsAt: o.startsAt, endsAt: o.endsAt, excludeEventId: o.id });
      all.push(...found.filter((c) => !own.has(c.eventId)));
    }
    if (all.length) return { ok: false, error: "Venue conflict", conflicts: all };
  }
  if (!force && e.teamId && e.status !== "cancelled") {
    const clashes = await coachClashes(me.orgId!, e.teamId, targets);
    if (clashes.length) return { ok: false, error: "Coach conflict", conflicts: clashes };
  }

  const away = !venueId;
  const base = {
    team_id: e.teamId, season_id: seasonId, type: e.type, title: e.title, venue_id: venueId, venue_space_id: spaceId,
    location_text: away ? e.locationText : null, location_name: away ? e.locationName : null,
    opponent: isGame ? e.opponent : null, home_away: isGame ? e.homeAway : null,
    notes: e.notes, status: e.status,
  };
  if (id) {
    for (const o of targets) {
      const { error } = await db.from("events").update({ ...base, starts_at: o.startsAt, ends_at: o.endsAt }).eq("id", o.id!).eq("org_id", me.orgId!);
      if (error) return { ok: false, error: friendly(error.message) };
      revalidatePath(`/admin/schedule/${o.id}`);
    }
    revalidateAll(e.teamId);
    notifyWebsite(me.orgId, "events", "results");
    if (changedForFamilies && e.status !== "cancelled") await notifyEventChange(me.orgId!, targets.map((o) => o.id!), "changed");
    return { ok: true, data: { ids: targets.map((o) => o.id!) } };
  }
  if (!(await orgCanWrite(me.orgId))) return tErr("saasBilling.readOnlyError");
  const { data, error } = await db.from("events")
    .insert(targets.map((o) => ({ ...base, org_id: me.orgId, created_by: me.id, series_id: seriesId, starts_at: o.startsAt, ends_at: o.endsAt,
      rules_override: o.override === true })))
    .select("id");
  if (error) {
    const code = attendanceErrorCode(error.message);
    return code ? tErr(`teamAttendance.errors.${code}`) : { ok: false, error: friendly(error.message) };
  }
  const ids = (data ?? []).map((r) => r.id);
  revalidateAll(e.teamId);
  notifyWebsite(me.orgId, "events", "results");
  return { ok: true, data: { ids, skipped, overridden: overridden.length } };
}

/** Rows affected by a status change / delete: this event, or this and the later ones of its series. */
async function scopeIds(db: Awaited<ReturnType<typeof sportsDb>>, orgId: string, id: string, scope: EventScope): Promise<string[] | null> {
  const { data: cur } = await db.from("events").select("id,starts_at,series_id").eq("id", id).eq("org_id", orgId).maybeSingle();
  if (!cur) return null;
  if (scope === "one" || !cur.series_id) return [cur.id];
  const q = db.from("events").select("id").eq("org_id", orgId).eq("series_id", cur.series_id);
  const { data } = scope === "all" ? await q.gt("ends_at", new Date().toISOString()) : await q.gte("starts_at", cur.starts_at);
  return Array.from(new Set([cur.id, ...(data ?? []).map((r) => r.id)]));
}

export async function setEventStatus(
  id: string,
  status: "scheduled" | "postponed" | "cancelled" | "completed",
  opts: { reason?: string; scope?: EventScope } = {},
): Promise<ActionResult> {
  const me = await requireStaff(["admin", "coach"]);
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  if (!uuid.safeParse(id).success || !["scheduled", "postponed", "cancelled", "completed"].includes(status)) return tErr("editOps.errors.invalidRequest");
  const reason = reasonSchema.safeParse(opts.reason ?? "");
  if (!reason.success) return tErr(zodErrorKey(reason.error));
  const sc = eventScopeSchema.safeParse(opts.scope ?? "one");
  if (!sc.success) return tErr("editOps.errors.invalidRequest");
  const db = await sportsDb();
  const ids = await scopeIds(db, me.orgId!, id, sc.data);
  if (!ids) return { ok: false, error: ERR.EVENT_NOT_FOUND };
  const patch: Record<string, unknown> = { status };
  if (status === "cancelled") patch.cancel_reason = reason.data || null;
  const { error } = await db.from("events").update(patch).in("id", ids).eq("org_id", me.orgId!);
  if (error) return { ok: false, error: friendly(error.message) };
  revalidateAll();
  notifyWebsite(me.orgId, "events", "results");
  for (const x of ids) revalidatePath(`/admin/schedule/${x}`);
  revalidatePath(`/coach/team/events/${id}`);
  if (status === "cancelled" || status === "postponed") await notifyEventChange(me.orgId!, ids, status);
  return { ok: true };
}

export async function deleteEvent(id: string, scope: EventScope = "one"): Promise<ActionResult> {
  const me = await requireStaff();
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const sc = eventScopeSchema.safeParse(scope);
  if (!uuid.safeParse(id).success || !sc.success) return tErr("editOps.errors.invalidRequest");
  const db = await sportsDb();
  const ids = await scopeIds(db, me.orgId!, id, sc.data);
  if (!ids) return { ok: false, error: ERR.EVENT_NOT_FOUND };
  const { error } = await db.from("events").delete().in("id", ids).eq("org_id", me.orgId!);
  if (error) return { ok: false, error: friendly(error.message) };
  revalidateAll();
  notifyWebsite(me.orgId, "events", "results");
  return { ok: true };
}

// ===========================================================================
// Results + RSVP
// ===========================================================================
export async function recordResult(eventId: string, scoreFor: number, scoreAgainst: number, notes?: string): Promise<ActionResult> {
  const me = await requireStaff(["admin", "coach"]);
  if (!me) return { ok: false, error: ERR.NOT_AUTHORIZED };
  const s = z.object({ a: z.number().int().min(0).max(100000), b: z.number().int().min(0).max(100000) }).safeParse({ a: scoreFor, b: scoreAgainst });
  if (!s.success) return { ok: false, error: "Scores must be whole numbers ≥ 0" };
  const db = await sportsDb();
  const { error } = await db.rpc("record_game_result", { p_event: eventId, p_score_for: s.data.a, p_score_against: s.data.b, p_notes: notes ?? null });
  if (error) return { ok: false, error: friendly(error.message) };
  revalidateAll();
  notifyWebsite(me.orgId, "results", "events");
  revalidatePath(`/admin/schedule/${eventId}`);
  revalidatePath(`/coach/team/events/${eventId}`);
  return { ok: true };
}

export async function setRsvp(eventId: string, athleteId: string, status: "going" | "maybe" | "not_going", note?: string): Promise<ActionResult> {
  const me = await getSessionUser();
  if (!me) return { ok: false, error: "Not signed in" };
  if (!uuid.safeParse(eventId).success || !uuid.safeParse(athleteId).success) return { ok: false, error: "Invalid request" };
  const db = await sportsDb();
  const { error } = await db.rpc("set_event_rsvp", { p_event: eventId, p_athlete: athleteId, p_status: status, p_note: note?.slice(0, 500) ?? null });
  if (error) return { ok: false, error: friendly(error.message) };
  revalidatePath("/parent/schedule");
  revalidatePath("/parent/home");
  revalidatePath("/player/home");
  revalidatePath("/coach/team");
  revalidatePath(`/coach/team/events/${eventId}`);
  revalidatePath(`/admin/schedule/${eventId}`);
  return { ok: true };
}
