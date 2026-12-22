import "server-only";
import { cookies } from "next/headers";
import { getPlayerMe } from "@/lib/attendance/data";
import { getPlayerFamilyOverview } from "@/lib/attendance/family-data";
import { isBookedSession } from "@/lib/attendance/family";
import { sportsDb } from "@/lib/sportsops/db";
import { addDayKey, zonedDayKey } from "@/lib/staff/hours";
import type * as C from "@/lib/player/contract";

/**
 * DEVELOPMENT-ONLY preview data for the player portal screens, used until
 * the stream A loaders and migrations run on the local stack. On only when
 * NODE_ENV !== "production" AND PLAYER_PORTAL_UI_MOCK=1; never in a build
 * that is deployed. Schedule items come from the real player RPC
 * (player_attendance_overview), so RSVP works end to end; camps, PT slots,
 * requests, threads and roster are synthetic (no real personal data).
 * Cookies: `pp_mock_state=pending|revoked` previews the account states,
 * `pp_mock_flag=off` the club flag off, `pp_mock_adult=1` an 18+ player.
 */
export function mockOn(): boolean {
  return process.env.NODE_ENV !== "production" && process.env.PLAYER_PORTAL_UI_MOCK === "1";
}

const TZ = "Europe/Zurich";
const iso = (dayKey: string, hhmm: string) => new Date(`${dayKey}T${hhmm}:00+01:00`).toISOString();
const today = () => zonedDayKey(new Date(), TZ);

export async function mockAccountState(): Promise<C.PlayerAccountState> {
  const me = await getPlayerMe();
  const jar = await cookies();
  const state = jar.get("pp_mock_state")?.value;
  const status: C.PlayerAccountStatus = state === "pending" || state === "revoked" ? state : "active";
  const featureEnabled = jar.get("pp_mock_flag")?.value !== "off";
  if (!me.data && status === "active") return { linked: false, featureEnabled };
  return {
    linked: true,
    featureEnabled,
    athleteId: me.data?.athleteId ?? "00000000-0000-4000-8000-000000000000",
    firstName: me.data?.firstName ?? "Noah",
    status,
    method: "device",
    approvalRequired: true,
    expiresAt: null,
    revokedAt: status === "revoked" ? new Date().toISOString() : null,
    isAdult: jar.get("pp_mock_adult")?.value === "1",
    messagingAllowed: true,
    requestsAllowed: true,
    repliesInChannels: true,
    timezone: TZ,
  };
}

export async function mockWeek(from?: string, days = 7): Promise<C.PlayerWeek> {
  const start = from ?? today();
  const end = addDayKey(start, days - 1);
  const [me, ov] = await Promise.all([getPlayerMe(), getPlayerFamilyOverview()]);
  const upcoming = (ov.data?.upcoming ?? []).filter((s) => {
    const k = zonedDayKey(s.starts_at, TZ);
    return k >= start && k <= end;
  });
  const rsvps = new Map<string, C.PlayerRsvp>();
  if (me.data && upcoming.length) {
    const db = await sportsDb();
    const { data } = await db.from("event_rsvps").select("event_id,status").eq("athlete_id", me.data.athleteId).in("event_id", upcoming.map((s) => s.event_id));
    for (const r of data ?? []) rsvps.set(r.event_id, r.status as C.PlayerRsvp);
  }
  const now = Date.now();
  return {
    from: start,
    to: end,
    timezone: ov.data?.timezone ?? TZ,
    items: upcoming.map((s) => ({
      kind: isBookedSession(s) ? "booked_session" : s.team_id ? "team_event" : "club_event",
      eventId: s.event_id,
      bookingId: null,
      type: s.type,
      title: s.title ?? s.team_name,
      startsAt: s.starts_at,
      endsAt: s.ends_at,
      location: s.location,
      teamId: s.team_id,
      teamName: s.team_name,
      status: s.status === "cancelled" ? "cancelled" : "scheduled",
      rsvp: rsvps.get(s.event_id) ?? null,
      rsvpOpen: !isBookedSession(s) && s.status !== "cancelled" && Date.parse(s.starts_at) > now,
    })),
  };
}

export function mockCamps(): C.PlayerCampOffer[] {
  const d = today();
  return [
    { programId: "c0000000-0000-4000-8000-000000000001", editionId: "e0000000-0000-4000-8000-000000000001", programName: "Easter Camp", editionName: "Week 1",
      startsOn: addDayKey(d, 100), endsOn: addDayKey(d, 104), ageGroupId: null, ageGroupLabel: "U12–U16",
      options: [{ id: "o1", label: "Full day", daysCount: 5 }, { id: "o2", label: "Mornings", daysCount: 5 }], availability: "ok", alreadyRequested: false },
    { programId: "c0000000-0000-4000-8000-000000000002", editionId: "e0000000-0000-4000-8000-000000000002", programName: "Summer Elite Camp", editionName: null,
      startsOn: addDayKey(d, 190), endsOn: addDayKey(d, 194), ageGroupId: null, ageGroupLabel: null,
      options: [{ id: "o3", label: "Week", daysCount: 5 }], availability: "approval", alreadyRequested: true },
    { programId: "c0000000-0000-4000-8000-000000000003", editionId: "e0000000-0000-4000-8000-000000000003", programName: "Shooting Clinic", editionName: null,
      startsOn: addDayKey(d, 40), endsOn: addDayKey(d, 41), ageGroupId: null, ageGroupLabel: null, options: [], availability: "full", alreadyRequested: false },
  ];
}

export function mockTraining(): C.PlayerTrainingCatalog {
  const d = today();
  const slot = (day: number, time: string, coachId: string, coachName: string): C.PlayerTrainingSlot => ({
    serviceId: "s1", serviceName: "Skills 1:1", kind: "private", coachId, coachName, sessionId: null,
    startsAt: iso(addDayKey(d, day), time), endsAt: iso(addDayKey(d, day), `${String(Number(time.slice(0, 2)) + 1).padStart(2, "0")}${time.slice(2)}`), placesLeft: 1, location: "Main gym",
  });
  return {
    timezone: TZ, enabled: true,
    services: [{ id: "s1", name: "Skills 1:1", kind: "private", durationMin: 60, coaches: [{ id: "k1", name: "Coach Alex" }, { id: "k2", name: "Coach Sam" }] }],
    slots: [slot(2, "16:00", "k1", "Coach Alex"), slot(3, "17:00", "k1", "Coach Alex"), slot(5, "10:00", "k2", "Coach Sam")],
  };
}

export function mockRequests(): C.PlayerRequest[] {
  const d = today();
  const now = new Date();
  return [
    { consentRequestId: "r1", kind: "camp", itemId: "i1", title: "Summer Elite Camp", startsAt: addDayKey(d, 190), endsAt: addDayKey(d, 194), status: "awaiting_guardian",
      expiresAt: new Date(now.getTime() + 40 * 3600_000).toISOString(), createdAt: now.toISOString() },
    { consentRequestId: "r2", kind: "training", itemId: "i2", title: "Skills 1:1 · Coach Alex", startsAt: iso(addDayKey(d, 1), "16:00"), endsAt: null, status: "awaiting_payment", expiresAt: null, createdAt: now.toISOString() },
    { consentRequestId: "r3", kind: "camp", itemId: "i3", title: "Autumn Camp", startsAt: addDayKey(d, -40), endsAt: addDayKey(d, -36), status: "confirmed", expiresAt: null, createdAt: now.toISOString() },
  ];
}

const T0 = () => Date.now();
export function mockThreads(): C.PlayerThreadSummary[] {
  return [
    { conversationId: "a0000000-0000-4000-8000-000000000001", kind: "channel", title: "U16 Team", lastMessageAt: new Date(T0() - 2 * 3600_000).toISOString(), unread: 2, guardiansCopied: false, blocked: false, canPost: true },
    { conversationId: "a0000000-0000-4000-8000-000000000002", kind: "direct", title: "Coach Alex", lastMessageAt: new Date(T0() - 26 * 3600_000).toISOString(), unread: 0, guardiansCopied: true, blocked: false, canPost: true },
  ];
}

export function mockThread(id: string): C.PlayerThread | null {
  const s = mockThreads().find((x) => x.conversationId === id);
  if (!s) return null;
  const at = (h: number) => new Date(T0() - h * 3600_000).toISOString();
  return s.kind === "channel"
    ? { ...s, people: [{ name: "Coach Alex", side: "staff" }], messages: [
        { id: "m1", senderName: "Coach Alex", side: "staff", mine: false, body: "Practice moves to the main gym on Thursday.", createdAt: at(3), hidden: false },
        { id: "m2", senderName: null, side: "player", mine: true, body: "Got it, see you there!", createdAt: at(2), hidden: false },
      ] }
    : { ...s, people: [{ name: "Coach Alex", side: "staff" }, { name: "Parent", side: "family" }], messages: [
        { id: "m3", senderName: null, side: "player", mine: true, body: "Can I work on my left-hand layups next session?", createdAt: at(27), hidden: false },
        { id: "m4", senderName: "Coach Alex", side: "staff", mine: false, body: "Sure, we'll start with that.", createdAt: at(26), hidden: false },
      ] };
}

export function mockContacts(): C.PlayerContact[] {
  return [
    { profileId: "k1", name: "Coach Alex", kind: "coach" },
    { profileId: "k2", name: "Coach Sam", kind: "coach" },
    { profileId: null, name: null, kind: "office" },
  ];
}

export function mockRoster(teamId: string, meId: string): C.PlayerRosterRow[] {
  return [
    { athleteId: meId, firstName: "Noah", lastInitial: "B", jerseyNumber: 7, position: "Guard", photoPath: null, isMe: true },
    { athleteId: `${teamId}-2`, firstName: "Léa", lastInitial: "M", jerseyNumber: 4, position: "Forward", photoPath: null, isMe: false },
    { athleteId: `${teamId}-3`, firstName: "Luca", lastInitial: "R", jerseyNumber: 12, position: "Center", photoPath: null, isMe: false },
    { athleteId: `${teamId}-4`, firstName: "Mia", lastInitial: "S", jerseyNumber: null, position: null, photoPath: null, isMe: false },
  ];
}
