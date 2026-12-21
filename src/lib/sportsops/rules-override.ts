/**
 * Training rules (season training window, club breaks) for new sessions, and
 * the staff override ("Create anyway"). Pure, no I/O: the server actions
 * (addSessions, saveEvent weekly series) plan with it and decide whether to
 * ask, skip the affected dates, or book them with events.rules_override.
 */
import { localDay, planWeeklySeries, type DateRange, type SeriesPlanInput } from "@/lib/attendance/schedule";

export type LabeledBreak = DateRange & { label?: string | null };
export type RuleWindow = { startsOn: string | null; endsOn: string | null } | null;

/** A date the rules would skip, with why (and which break). */
export type RuleSkip = {
  date: string;
  reason: "break" | "outside_window";
  /** Break label ("Christmas break") and its dates, when reason = break. */
  label?: string;
  startsOn?: string;
  endsOn?: string;
};

export type Occurrence = { startsAt: string; endsAt: string };
export type RulesPlan = { all: Occurrence[]; skipped: RuleSkip[] };

/** "ask" (default): prompt when dates are affected; "override": book them; "skip": leave them out. */
export type RulesMode = "ask" | "override" | "skip";

export function rulesMode(overrideRules?: boolean, skipRuleDates?: boolean): RulesMode {
  if (overrideRules) return "override";
  if (skipRuleDates) return "skip";
  return "ask";
}

/** Why a club-local day breaks the rules, or null. Window first (as the DB guard). */
export function ruleFor(day: string, window: RuleWindow, breaks: LabeledBreak[]): Omit<RuleSkip, "date"> | null {
  if (window && ((window.startsOn && day < window.startsOn) || (window.endsOn && day > window.endsOn))) return { reason: "outside_window" };
  const b = breaks.find((r) => day >= r.startsOn && day <= r.endsOn);
  if (b) return { reason: "break", ...(b.label ? { label: b.label } : {}), startsOn: b.startsOn, endsOn: b.endsOn };
  return null;
}

/**
 * Every weekly occurrence (rules not applied) plus the dates the rules would
 * skip. `applyRules` false (not a training) -> nothing is ever skipped.
 */
export function planSeriesWithRules(input: Omit<SeriesPlanInput, "breaks" | "applyRules"> & { breaks?: LabeledBreak[]; applyRules: boolean }): RulesPlan {
  const all = planWeeklySeries({ ...input, breaks: [], window: null, applyRules: false }).occurrences;
  if (!input.applyRules) return { all, skipped: [] };
  const skipped: RuleSkip[] = [];
  for (const o of all) {
    const day = localDay(o.startsAt, input.timeZone);
    const r = ruleFor(day, input.window ?? null, input.breaks ?? []);
    if (r) skipped.push({ date: day, ...r });
  }
  return { all, skipped };
}

export type RulesDecision =
  /** Nothing saved: the UI lists the dates and asks (Create anyway / Skip these dates). */
  | { kind: "prompt"; skipped: RuleSkip[]; remaining: number }
  /** Skip mode and every date is affected: nothing to create. */
  | { kind: "empty"; skipped: RuleSkip[] }
  /** Go on with these occurrences; `override` marks the ones booked against the rules. */
  | { kind: "proceed"; occurrences: (Occurrence & { override: boolean })[]; skipped: RuleSkip[]; overridden: RuleSkip[] };

/**
 * Decide what to do with the affected dates. `occurrences` and `affectedDays`
 * use the same club-local day keys (`dayOf`).
 */
export function decideRules(
  occurrences: Occurrence[], skipped: RuleSkip[], mode: RulesMode, dayOf: (o: Occurrence) => string,
): RulesDecision {
  const affected = new Set(skipped.map((s) => s.date));
  const isAffected = (o: Occurrence) => affected.has(dayOf(o));
  const kept = occurrences.filter((o) => !isAffected(o));
  if (!skipped.length) return { kind: "proceed", occurrences: occurrences.map((o) => ({ ...o, override: false })), skipped: [], overridden: [] };
  if (mode === "ask") return { kind: "prompt", skipped, remaining: kept.length };
  if (mode === "skip") {
    return kept.length ? { kind: "proceed", occurrences: kept.map((o) => ({ ...o, override: false })), skipped, overridden: [] } : { kind: "empty", skipped };
  }
  return { kind: "proceed", occurrences: occurrences.map((o) => ({ ...o, override: isAffected(o) })), skipped: [], overridden: skipped };
}

/** Distinct reasons of a skip list (each break once, the window once), in date order. */
export function skipReasons(skipped: RuleSkip[]): RuleSkip[] {
  const seen = new Set<string>();
  const out: RuleSkip[] = [];
  for (const s of [...skipped].sort((a, b) => a.date.localeCompare(b.date))) {
    const k = s.reason === "break" ? `b:${s.label ?? ""}:${s.startsOn}:${s.endsOn}` : "w";
    if (seen.has(k)) continue;
    seen.add(k);
    out.push(s);
  }
  return out;
}

type T = (key: string, vars?: Record<string, string | number>) => string;
type F = { date: (d: string) => string; dateRange: (a: string, b: string) => string };

/** Season training window as text: "17 Aug 2026 – 18 Jun 2027" / "from …" / "until …" / "". */
export function windowText(f: F, t: T, window: RuleWindow): string {
  if (!window) return "";
  if (window.startsOn && window.endsOn) return f.dateRange(window.startsOn, window.endsOn);
  if (window.startsOn) return t("weeklySchedule.rules.windowFrom", { date: f.date(window.startsOn) });
  if (window.endsOn) return t("weeklySchedule.rules.windowUntil", { date: f.date(window.endsOn) });
  return "";
}

/** One reason as text: "Christmas break (21 Dec 2026 – 8 Jan 2027)" / "outside the season's training dates 17 Aug 2026 – 18 Jun 2027". */
export function reasonText(t: T, f: F, s: RuleSkip, window: RuleWindow): string {
  if (s.reason === "break") {
    const range = s.startsOn && s.endsOn ? f.dateRange(s.startsOn, s.endsOn) : "";
    return s.label ? t("weeklySchedule.rules.reasonBreak", { label: s.label, range }) : t("weeklySchedule.rules.reasonBreakUnnamed", { range });
  }
  const w = windowText(f, t, window);
  return w ? t("weeklySchedule.rules.reasonWindow", { range: w }) : t("weeklySchedule.rules.reasonWindowOpen");
}

/** "No session can be created. Reason: Christmas break (…)." — when every date is affected. */
export function allSkippedMessage(t: T, f: F, skipped: RuleSkip[], window: RuleWindow, locale: string): string {
  const parts = skipReasons(skipped).map((s) => reasonText(t, f, s, window));
  let reasons = parts.join("; ");
  try { reasons = new Intl.ListFormat(locale, { type: "conjunction" }).format(parts); } catch { /* keep "; " */ }
  return t("weeklySchedule.rules.allSkipped", { reasons });
}
