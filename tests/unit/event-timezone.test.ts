import { describe, expect, it } from "vitest";
import { zonedWallTimeToUtc } from "@/lib/format";
import { localParts } from "@/lib/sportsops/time";

// SCALE-17: the event form converts the club's wall-clock time with the org's
// own time zone (from the server-resolved locale context), not Europe/Zurich.
describe("event wall-clock time in the club time zone", () => {
  it("Chicago 18:00 is stored as 00:00Z next day and shown back as 18:00", () => {
    const iso = zonedWallTimeToUtc("2027-01-15", "18:00", "America/Chicago")!.toISOString();
    expect(iso).toBe("2027-01-16T00:00:00.000Z");
    expect(localParts(iso, "America/Chicago")).toEqual({ date: "2027-01-15", time: "18:00" });
  });
  it("Zurich 18:00 is 17:00Z in winter", () => {
    expect(zonedWallTimeToUtc("2027-01-15", "18:00", "Europe/Zurich")!.toISOString()).toBe("2027-01-15T17:00:00.000Z");
  });
});
