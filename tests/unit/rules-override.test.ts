import { describe, expect, it } from "vitest";
import { localDay } from "@/lib/attendance/schedule";
import { zonedWallTimeToUtc } from "@/lib/format";
import {
  allSkippedMessage, decideRules, planSeriesWithRules, reasonText, ruleFor, rulesMode, skipReasons, windowText,
  type RuleSkip,
} from "@/lib/sportsops/rules-override";

const TZ = "Europe/Zurich";
const WINDOW = { startsOn: "2026-08-17", endsOn: "2027-06-18" };
const XMAS = { startsOn: "2026-12-21", endsOn: "2027-01-08", label: "Christmas break" };
const at = (d: string, t: string) => zonedWallTimeToUtc(d, t, TZ)!.toISOString();
const dayOf = (o: { startsAt: string }) => localDay(o.startsAt, TZ);

/** Tue + Wed 17:00-18:30 from `from` until `until`, as addSessions plans it. */
function plan(first: string[], until: string, window = WINDOW, breaks = [XMAS]) {
  const all: { startsAt: string; endsAt: string }[] = [];
  let skipped: RuleSkip[] = [];
  for (const d of first) {
    const p = planSeriesWithRules({ startsAt: at(d, "17:00"), endsAt: at(d, "18:30"), repeatWeeks: 0, repeatUntil: until,
      window, breaks, timeZone: TZ, applyRules: true });
    all.push(...p.all);
    skipped = skipped.concat(p.skipped);
  }
  all.sort((a, b) => a.startsAt.localeCompare(b.startsAt));
  skipped.sort((a, b) => a.date.localeCompare(b.date));
  return { all, skipped };
}

describe("training rules: planning", () => {
  it("reports break dates with the break label (founder case: U12 Tue+Wed 21-23 Dec 2026)", () => {
    const p = plan(["2026-12-22", "2026-12-23"], "2026-12-23");
    expect(p.all).toHaveLength(2);
    expect(p.skipped).toEqual([
      { date: "2026-12-22", reason: "break", label: "Christmas break", startsOn: "2026-12-21", endsOn: "2027-01-08" },
      { date: "2026-12-23", reason: "break", label: "Christmas break", startsOn: "2026-12-21", endsOn: "2027-01-08" },
    ]);
  });
  it("reports dates outside the season window (every one, not only the first)", () => {
    const p = plan(["2027-06-15"], "2027-07-06");
    expect(p.all.map(dayOf)).toEqual(["2027-06-15", "2027-06-22", "2027-06-29", "2027-07-06"]);
    expect(p.skipped.map((s) => [s.date, s.reason])).toEqual([
      ["2027-06-22", "outside_window"], ["2027-06-29", "outside_window"], ["2027-07-06", "outside_window"],
    ]);
  });
  it("never skips anything for non-training events", () => {
    const p = planSeriesWithRules({ startsAt: at("2026-12-22", "17:00"), endsAt: at("2026-12-22", "18:30"), repeatWeeks: 2,
      window: WINDOW, breaks: [XMAS], timeZone: TZ, applyRules: false });
    expect(p.all).toHaveLength(3);
    expect(p.skipped).toEqual([]);
  });
  it("window wins over a break (same order as the database guard)", () => {
    expect(ruleFor("2027-07-01", WINDOW, [{ startsOn: "2027-06-30", endsOn: "2027-07-10" }])?.reason).toBe("outside_window");
    expect(ruleFor("2026-12-24", null, [XMAS])?.label).toBe("Christmas break");
    expect(ruleFor("2026-12-15", WINDOW, [XMAS])).toBeNull();
  });
});

describe("training rules: decision", () => {
  it("mode from the flags (override wins)", () => {
    expect(rulesMode()).toBe("ask");
    expect(rulesMode(false, true)).toBe("skip");
    expect(rulesMode(true, true)).toBe("override");
  });
  it("no affected date: proceeds with every date, no override", () => {
    const p = plan(["2026-12-08"], "2026-12-15");
    const d = decideRules(p.all, p.skipped, "ask", dayOf);
    expect(d.kind).toBe("proceed");
    if (d.kind === "proceed") { expect(d.occurrences.every((o) => !o.override)).toBe(true); expect(d.occurrences).toHaveLength(2); }
  });
  it("ask: prompts (nothing saved) with the dates and the remaining count", () => {
    const p = plan(["2026-12-15", "2026-12-16"], "2026-12-23");
    const d = decideRules(p.all, p.skipped, "ask", dayOf);
    expect(d).toMatchObject({ kind: "prompt", remaining: 2 });
    if (d.kind === "prompt") expect(d.skipped.map((s) => s.date)).toEqual(["2026-12-22", "2026-12-23"]);
  });
  it("ask with every date affected: prompt with remaining 0 (only 'Create anyway')", () => {
    const p = plan(["2026-12-22", "2026-12-23"], "2026-12-23");
    expect(decideRules(p.all, p.skipped, "ask", dayOf)).toMatchObject({ kind: "prompt", remaining: 0 });
  });
  it("override: every date, the affected ones flagged rules_override", () => {
    const p = plan(["2026-12-15", "2026-12-16"], "2026-12-23");
    const d = decideRules(p.all, p.skipped, "override", dayOf);
    expect(d.kind).toBe("proceed");
    if (d.kind !== "proceed") return;
    expect(d.occurrences.map((o) => [dayOf(o), o.override])).toEqual([
      ["2026-12-15", false], ["2026-12-16", false], ["2026-12-22", true], ["2026-12-23", true],
    ]);
    expect(d.overridden).toHaveLength(2);
    expect(d.skipped).toEqual([]);
  });
  it("skip: previous behaviour, only the dates within the rules", () => {
    const p = plan(["2026-12-15", "2026-12-16"], "2026-12-23");
    const d = decideRules(p.all, p.skipped, "skip", dayOf);
    expect(d.kind).toBe("proceed");
    if (d.kind !== "proceed") return;
    expect(d.occurrences.map(dayOf)).toEqual(["2026-12-15", "2026-12-16"]);
    expect(d.occurrences.every((o) => !o.override)).toBe(true);
    expect(d.skipped).toHaveLength(2);
  });
  it("skip with every date affected: empty (nothing to create)", () => {
    const p = plan(["2026-12-22"], "2026-12-29");
    expect(decideRules(p.all, p.skipped, "skip", dayOf)).toMatchObject({ kind: "empty" });
  });
});

describe("training rules: messages state the real reason", () => {
  const t = (k: string, v?: Record<string, string | number>) => `${k}${v ? JSON.stringify(v) : ""}`;
  const f = { date: (d: string) => d, dateRange: (a: string, b: string) => `${a}..${b}` };
  it("break reason names the break and its dates", () => {
    expect(reasonText(t, f, { date: "2026-12-22", reason: "break", label: "Christmas break", startsOn: "2026-12-21", endsOn: "2027-01-08" }, WINDOW))
      .toBe('weeklySchedule.rules.reasonBreak{"label":"Christmas break","range":"2026-12-21..2027-01-08"}');
  });
  it("window reason shows the season's training dates", () => {
    expect(reasonText(t, f, { date: "2027-07-01", reason: "outside_window" }, WINDOW))
      .toBe('weeklySchedule.rules.reasonWindow{"range":"2026-08-17..2027-06-18"}');
    expect(windowText(f, t, { startsOn: null, endsOn: "2027-06-18" })).toBe('weeklySchedule.rules.windowUntil{"date":"2027-06-18"}');
    expect(reasonText(t, f, { date: "2027-07-01", reason: "outside_window" }, null)).toBe("weeklySchedule.rules.reasonWindowOpen");
  });
  it("all-skipped message lists each distinct reason once", () => {
    const skipped: RuleSkip[] = [
      { date: "2026-12-22", reason: "break", label: "Christmas break", startsOn: "2026-12-21", endsOn: "2027-01-08" },
      { date: "2026-12-23", reason: "break", label: "Christmas break", startsOn: "2026-12-21", endsOn: "2027-01-08" },
      { date: "2027-07-01", reason: "outside_window" },
    ];
    expect(skipReasons(skipped)).toHaveLength(2);
    const m = allSkippedMessage(t, f, skipped, WINDOW, "en");
    expect(m.startsWith("weeklySchedule.rules.allSkipped")).toBe(true);
    expect(m).toContain("Christmas break");
    expect(m).toContain("reasonWindow");
    expect(m).not.toContain("TRAINING_OUTSIDE_SEASON_WINDOW");
  });
});
