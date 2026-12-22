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

/** What the camp / PT buttons do for this player. */
export function bookingMode(account: Pick<PlayerAccountFlags, "isAdult" | "requestsAllowed">): "book" | "ask" | "none" {
  if (account.isAdult) return "book";
  return account.requestsAllowed ? "ask" : "none";
}

/** Client-side check of a pairing code before it is sent: 8 chars of A-Z / 2-9. */
export function normalizePairCode(raw: string): string {
  return raw.toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, 8);
}
export function isPairCodeShape(code: string): boolean {
  return /^[A-Z0-9]{8}$/.test(code);
}
