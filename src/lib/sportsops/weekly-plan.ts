/**
 * Weekly schedule builder helpers (pure, shared by client and tests).
 * A slot is one practice per week: weekday (1 = Monday … 7 = Sunday, ISO),
 * start / end wall-clock times in the club time zone.
 */

export type WeeklySlot = { weekday: number; start: string; end: string };

/** ISO weekday (1 = Monday … 7 = Sunday) of a YYYY-MM-DD date. */
export function isoWeekday(date: string): number {
  const [y, m, d] = date.split("-").map(Number);
  const wd = new Date(Date.UTC(y, m - 1, d)).getUTCDay();
  return wd === 0 ? 7 : wd;
}

/** Add days to a YYYY-MM-DD date. */
export function addDays(date: string, days: number): string {
  const [y, m, d] = date.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d + days)).toISOString().slice(0, 10);
}

/** First date on or after `from` that falls on `weekday`; null when after `until`. */
export function firstOccurrence(from: string, weekday: number, until: string | null): string | null {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(from) || weekday < 1 || weekday > 7) return null;
  const date = addDays(from, (weekday - isoWeekday(from) + 7) % 7);
  if (until && date > until) return null;
  return date;
}

/** Number of weekly dates of a slot between from and until (inclusive). */
export function countOccurrences(from: string, weekday: number, until: string | null): number {
  const first = firstOccurrence(from, weekday, until);
  if (!first || !until) return first ? 1 : 0;
  const [a, b] = [first, until].map((s) => Date.UTC(+s.slice(0, 4), +s.slice(5, 7) - 1, +s.slice(8, 10)));
  return Math.floor((b - a) / (7 * 864e5)) + 1;
}

/** Slot problems: end must differ from start; HH:MM format. */
export function slotValid(s: WeeklySlot): boolean {
  return /^\d{2}:\d{2}$/.test(s.start) && /^\d{2}:\d{2}$/.test(s.end) && s.start !== s.end && s.weekday >= 1 && s.weekday <= 7;
}
