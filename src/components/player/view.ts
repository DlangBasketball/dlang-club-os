/**
 * Pure helpers of the player portal (no I/O, no React): week grouping in the
 * club's time zone, request status chips, roster names, quiet hours and the
 * player nav. Unit-tested in tests/unit/player-portal-ui.test.ts.
 */
import { addDayKey, zonedDayKey, zonedParts } from "@/lib/staff/hours";
import type { PlayerAccountFlags, PlayerRequestStatus, PlayerScheduleItem, PlayerTrainingSlot } from "./types";

/** Seven consecutive day keys (YYYY-MM-DD) starting today in `timeZone`. */
export function weekDayKeys(now: Date, timeZone: string, days = 7): string[] {
  const first = zonedDayKey(now, timeZone);
  return Array.from({ length: days }, (_, i) => addDayKey(first, i));
}

/** Events per day key (club time), in start order; days without events map to []. */
export function groupByDay(events: PlayerScheduleItem[], dayKeys: string[], timeZone: string): Map<string, PlayerScheduleItem[]> {
  const out = new Map<string, PlayerScheduleItem[]>(dayKeys.map((k) => [k, []]));
  const sorted = [...events].sort((a, b) => Date.parse(a.startsAt) - Date.parse(b.startsAt));
  for (const e of sorted) {
    const k = zonedDayKey(e.startsAt, timeZone);
    out.get(k)?.push(e);
  }
  return out;
}

/** Noon UTC of a day key: a safe Date for weekday / day labels in any zone. */
export function dayKeyDate(key: string): Date {
  return new Date(`${key}T12:00:00Z`);
}

/**
 * Camp days a player can pick (YYYY-MM-DD): the weekdays (Mon-Fri) from
 * `startsOn` to `endsOn`, the same rule as the database (isodow < 6).
 */
export function campWeekdays(startsOn: string, endsOn: string): string[] {
  const out: string[] = [];
  if (!/^\d{4}-\d{2}-\d{2}$/.test(startsOn) || !/^\d{4}-\d{2}-\d{2}$/.test(endsOn)) return out;
  for (let k = startsOn, i = 0; k <= endsOn && i < 70; k = addDayKey(k, 1), i++) {
    const wd = dayKeyDate(k).getUTCDay();
    if (wd !== 0 && wd !== 6) out.push(k);
  }
  return out;
}

/** A day-pick option (fewer days than the camp's weekdays): the player must choose `daysCount` days. */
export function needsDayPick(daysCount: number | null | undefined, weekdays: number): boolean {
  return typeof daysCount === "number" && daysCount > 0 && daysCount < weekdays;
}

export type ChipTone = "success" | "warning" | "danger" | "neutral" | "accent";

/** i18n key (under playerPortal.status.*) and badge tone for a request status. */
export function requestChip(status: PlayerRequestStatus): { key: `playerPortal.status.${PlayerRequestStatus}`; tone: ChipTone } {
  const tone: Record<PlayerRequestStatus, ChipTone> = {
    awaiting_guardian: "warning",
    awaiting_club: "warning",
    awaiting_payment: "accent",
    confirmed: "success",
    declined: "danger",
    expired: "neutral",
    cancelled: "neutral",
  };
  return { key: `playerPortal.status.${status}`, tone: tone[status] ?? "neutral" };
}

/** Requests the player can still cancel (the hold is still waiting for a guardian). */
export function canCancelRequest(status: PlayerRequestStatus): boolean {
  return status === "awaiting_guardian";
}

/** Stable key of a PT slot (an open session, or a free-time start of one coach). */
export function slotKey(s: Pick<PlayerTrainingSlot, "sessionId" | "serviceId" | "coachId" | "startsAt">): string {
  return s.sessionId ?? `${s.serviceId}:${s.coachId}:${s.startsAt}`;
}

/** "Léa M." from first name + last name (or an initial already cut by the server). */
export function rosterName(firstName: string, lastInitial: string): string {
  const initial = lastInitial.trim().charAt(0).toLocaleUpperCase();
  return initial ? `${firstName.trim()} ${initial}.` : firstName.trim();
}

/** "HH:MM" -> minutes after midnight; null for anything else. */
function minutes(hhmm: string | null | undefined): number | null {
  const m = /^(\d{1,2}):(\d{2})/.exec(hhmm ?? "");
  if (!m) return null;
  const h = Number(m[1]);
  const mi = Number(m[2]);
  return h < 24 && mi < 60 ? h * 60 + mi : null;
}

/** True when `now` (club time) is inside the quiet window, which may wrap midnight. */
export function inQuietHours(now: Date, timeZone: string, start: string | null | undefined, end: string | null | undefined): boolean {
  const s = minutes(start);
  const e = minutes(end);
  if (s === null || e === null || s === e) return false;
  const cur = minutes(zonedParts(now, timeZone).time);
  if (cur === null) return false;
  return s < e ? cur >= s && cur < e : cur >= s || cur < e;
}

/** Player nav destinations (nav-config.ts `player:`) that the new portal adds. */
export const PORTAL_ONLY_HREFS = ["/player/schedule", "/player/book", "/player/messages", "/player/team", "/player/account"] as const;
/** The old read-only bookings page: inside "Book" once the portal is on. */
export const LEGACY_BOOKINGS_HREF = "/player/bookings";

/**
 * Hidden nav entries. Portal off: exactly today's four tabs (Home, Attendance,
 * Bookings, Notifications). Portal on: Bookings moves into Book, and Messages
 * goes away when messaging is off (club switch, or US under-13).
 */
export function playerHiddenHrefs(portalOn: boolean, account: Pick<PlayerAccountFlags, "messagingAllowed"> | null): string[] {
  if (!portalOn) return [...PORTAL_ONLY_HREFS];
  const hidden: string[] = [LEGACY_BOOKINGS_HREF];
  if (!account?.messagingAllowed) hidden.push("/player/messages");
  return hidden;
}

/**
 * What the camp / PT buttons do for this player. 18+ books in the parent
 * app's "Myself" flow, which only a login with the parent app (a family
 * member) can open; an 18+ player login without it asks the family instead
 * (billing stays with the family, spec Q5), never a dead link.
 */
export function bookingMode(
  account: Pick<PlayerAccountFlags, "isAdult" | "requestsAllowed">,
  parentApp: boolean,
  self?: { allowed: boolean; reason?: string } | null,
): BookingMode {
  if (account.isAdult && parentApp) return "book";
  if (!account.requestsAllowed) return "none";
  // 109910: a guardian's "off" outranks the age on file (DOB edits): ask.
  if (self && !self.allowed && self.reason === "guardian_off") return "ask";
  // Self-booking (109900): 18+ and minors with permission book in the app ("Book", QA F).
  return self?.allowed || account.isAdult ? "self" : "ask";
}

/** book: adult flow of the parent app; self: book + pay in the player app; ask: ask my parent. */
export type BookingMode = "book" | "self" | "ask" | "none";

/**
 * Message after a camp / 1-on-1 request (pure, unit tested): booked at once,
 * or sent to the parents and why (above the monthly limit, a form only a
 * parent can fill in, self-booking switched off).
 */
export function requestOutcome(data: unknown): { booked: boolean; hint: "askedLimit" | "askedConsents" | "askedOff" | "askedNoGuardian" | null } {
  const d = (data ?? {}) as { selfBooked?: unknown; reason?: unknown };
  if (d.selfBooked === true) return { booked: true, hint: null };
  const hint = d.reason === "limit" ? "askedLimit" : d.reason === "consents" ? "askedConsents"
    : d.reason === "guardian_off" || d.reason === "club_off" ? "askedOff" : d.reason === "no_guardian" ? "askedNoGuardian" : null;
  return { booked: false, hint };
}

/** Client-side check of a pairing code before it is sent: 8 chars of A-Z / 2-9. */
export function normalizePairCode(raw: string): string {
  return raw.toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, 8);
}
export function isPairCodeShape(code: string): boolean {
  return /^[A-Z0-9]{8}$/.test(code);
}
