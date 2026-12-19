import { describe, expect, it } from "vitest";
import { addDays, countOccurrences, firstOccurrence, isoWeekday, slotValid } from "@/lib/sportsops/weekly-plan";

describe("weekly schedule builder dates", () => {
  it("knows ISO weekdays", () => {
    expect(isoWeekday("2026-12-21")).toBe(1); // Monday
    expect(isoWeekday("2026-12-27")).toBe(7); // Sunday
  });
  it("adds days across months and years", () => {
    expect(addDays("2026-12-30", 3)).toBe("2027-01-02");
  });
  it("finds the first practice day on or after the start", () => {
    expect(firstOccurrence("2026-12-21", 1, null)).toBe("2026-12-21");
    expect(firstOccurrence("2026-12-21", 3, null)).toBe("2026-12-23");
    expect(firstOccurrence("2026-12-23", 1, null)).toBe("2026-12-28");
    expect(firstOccurrence("2026-12-21", 5, "2026-12-24")).toBeNull();
    expect(firstOccurrence("bad", 1, null)).toBeNull();
  });
  it("counts the weekly dates up to the end date (inclusive)", () => {
    expect(countOccurrences("2026-12-21", 1, "2027-01-04")).toBe(3);
    expect(countOccurrences("2026-12-21", 2, "2027-01-04")).toBe(2);
    expect(countOccurrences("2026-12-21", 1, "2026-12-20")).toBe(0);
    expect(countOccurrences("2026-12-21", 1, null)).toBe(1);
  });
  it("checks slot times", () => {
    expect(slotValid({ weekday: 1, start: "17:00", end: "18:30" })).toBe(true);
    expect(slotValid({ weekday: 1, start: "17:00", end: "17:00" })).toBe(false);
    expect(slotValid({ weekday: 8, start: "17:00", end: "18:00" })).toBe(false);
    expect(slotValid({ weekday: 2, start: "", end: "18:00" })).toBe(false);
  });
});
