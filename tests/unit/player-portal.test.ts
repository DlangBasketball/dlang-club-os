import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import {
  PLAYER_PORTAL_DEFAULTS,
  PLAYER_PORTAL_ERROR_CODES,
  playerErrorCode,
  playerThreadPath,
} from "@/lib/player/contract";
import {
  PAIR_ALPHABET,
  PAIR_CODE_LENGTH,
  addDays,
  approveSchema,
  createPairingSchema,
  deviceHash,
  hashPairingCode,
  invitePlayerSchema,
  isManagedEmail,
  managedEmail,
  mapAccountState,
  mapCampOffers,
  mapGuardianRequests,
  mapPlayerRequests,
  mapRoster,
  mapSettings,
  newPairingCode,
  normalizePairingCode,
  requestTrainingSchema,
  settingsSchema,
} from "@/lib/player/validation";
import {
  inQuietHours,
  minorThreadValid,
  playerCanMessage,
  playerCanPost,
  staffCanMessagePlayer,
} from "@/lib/messaging/permissions";
import { FEATURE_CATALOG, defaultPlanFeatures } from "@/lib/upgrades/catalog";

const ORG = "00000000-0000-0000-0000-000000000001";
const OTHER = "10000000-0000-0000-0000-000000000002";
const ID = "00000000-0000-0000-0000-00000000aa51";

describe("player portal: error codes", () => {
  it("maps raw database messages to contract codes", () => {
    expect(playerErrorCode("REVOKED_BY_OTHER")).toBe("REVOKED_BY_OTHER");
    expect(playerErrorCode("ERROR: NOT_GUARDIAN")).toBe("NOT_GUARDIAN");
    expect(playerErrorCode("APPROVAL_AGE_BELOW_FLOOR")).toBe("APPROVAL_AGE_BELOW_FLOOR");
    expect(playerErrorCode("CODE_LOCKED")).toBe("CODE_LOCKED");
    expect(playerErrorCode("ATHLETE_NOT_FOUND")).toBe("NOT_FOUND");
    expect(playerErrorCode("EDITION_FULL")).toBe("FULL");
    expect(playerErrorCode("PLAYER_ALREADY_LINKED")).toBe("ALREADY_LINKED");
    expect(playerErrorCode("something else")).toBe("UNKNOWN");
    expect(playerErrorCode(null)).toBe("UNKNOWN");
  });

  it("has a translation for every code in all five catalogs", () => {
    for (const loc of ["en", "fr", "de", "it", "es"]) {
      const cat = JSON.parse(fs.readFileSync(path.resolve(__dirname, `../../src/messages/${loc}.json`), "utf8"));
      for (const c of PLAYER_PORTAL_ERROR_CODES) expect(cat.playerPortal?.errors?.[c], `${loc} ${c}`).toBeTruthy();
    }
  });
});

describe("player portal: pairing codes", () => {
  it("generates 8 characters without look-alikes", () => {
    for (let i = 0; i < 200; i++) {
      const c = newPairingCode();
      expect(c).toHaveLength(PAIR_CODE_LENGTH);
      for (const ch of c) expect(PAIR_ALPHABET).toContain(ch);
    }
    expect(PAIR_ALPHABET).not.toMatch(/[01OIL]/);
  });

  it("normalises user input and rejects impossible codes", () => {
    expect(normalizePairingCode("abcd-2345")).toBe("ABCD2345");
    expect(normalizePairingCode(" AB CD 23 45 ")).toBe("ABCD2345");
    expect(normalizePairingCode("ABCD234")).toBeNull();
    expect(normalizePairingCode("ABCD2340")).toBeNull();
    expect(normalizePairingCode("")).toBeNull();
  });

  it("stores only a sha256 hash (the DB test helper uses the same hex)", () => {
    expect(hashPairingCode("ABCD2345")).toMatch(/^[0-9a-f]{64}$/);
    expect(hashPairingCode("ABCD2345")).not.toContain("ABCD");
  });

  it("device hash depends on the secret and never exposes the key", () => {
    const a = deviceHash("s1", "dev-key");
    expect(a).toMatch(/^[0-9a-f]{64}$/);
    expect(deviceHash("s2", "dev-key")).not.toBe(a);
  });

  it("managed logins use an undeliverable placeholder address", () => {
    const e = managedEmail(ID);
    expect(e.endsWith("@players.invalid")).toBe(true);
    expect(isManagedEmail(e)).toBe(true);
    expect(isManagedEmail("kid@example.test")).toBe(false);
    expect(isManagedEmail(null)).toBe(false);
  });
});

describe("player portal: input validation", () => {
  it("requires explicit consent to pair or approve", () => {
    expect(createPairingSchema.safeParse({ athleteId: ID, acceptConsent: true }).success).toBe(true);
    expect(createPairingSchema.safeParse({ athleteId: ID, acceptConsent: false }).success).toBe(false);
    expect(approveSchema.safeParse({ athleteId: ID }).success).toBe(false);
  });

  it("refuses placeholder and malformed invite addresses", () => {
    expect(invitePlayerSchema.safeParse({ athleteId: ID, email: "Kid@Example.test" }).data?.email).toBe("kid@example.test");
    expect(invitePlayerSchema.safeParse({ athleteId: ID, email: "x@players.invalid" }).success).toBe(false);
    expect(invitePlayerSchema.safeParse({ athleteId: ID, email: "nope" }).success).toBe(false);
  });

  it("training request needs a session or a start time", () => {
    const base = { serviceId: ID, requestId: ID };
    expect(requestTrainingSchema.safeParse(base).success).toBe(false);
    expect(requestTrainingSchema.safeParse({ ...base, sessionId: ID }).success).toBe(true);
    expect(requestTrainingSchema.safeParse({ ...base, startsAt: "2027-01-10T10:00:00+01:00" }).success).toBe(true);
  });

  it("settings: founder defaults are valid; bounds enforced", () => {
    expect(settingsSchema.safeParse(PLAYER_PORTAL_DEFAULTS).success).toBe(true);
    expect(PLAYER_PORTAL_DEFAULTS).toMatchObject({ portalEnabled: false, approvalAge: 12, quietStart: "21:00", quietEnd: "07:00", retentionMonths: 24, repliesInChannels: true });
    expect(settingsSchema.safeParse({ ...PLAYER_PORTAL_DEFAULTS, retentionMonths: 6 }).success).toBe(false);
    expect(settingsSchema.safeParse({ ...PLAYER_PORTAL_DEFAULTS, quietStart: "25:00" }).success).toBe(false);
    expect(settingsSchema.safeParse({ ...PLAYER_PORTAL_DEFAULTS, approvalAge: 19 }).success).toBe(false);
  });
});

describe("player portal: mappers whitelist fields", () => {
  it("account state: unlinked and pending", () => {
    expect(mapAccountState(null)).toEqual({ linked: false, featureEnabled: false });
    const s = mapAccountState({ linked: true, status: "pending", method: "device", athlete_id: ID, first_name: "Noa", timezone: "Europe/Zurich", feature_enabled: true });
    expect(s).toMatchObject({ linked: true, status: "pending", method: "device", athleteId: ID, timezone: "Europe/Zurich" });
    expect(s).toMatchObject({ quietStart: "21:00", quietEnd: "07:00" });
    expect(mapAccountState({ linked: true, athlete_id: ID, quiet_start: "22:00", quiet_end: "06:30" })).toMatchObject({ quietStart: "22:00", quietEnd: "06:30" });
    expect(playerErrorCode("DAYS_REQUIRED")).toBe("DAYS_REQUIRED");
  });

  it("camp offers and player requests carry no money even if the RPC sent some", () => {
    const camps = mapCampOffers([{ program_id: ID, edition_id: ID, program_name: "Camp", starts_on: "2027-01-01", ends_on: "2027-01-05", options: [{ id: ID, label: "Week", days_count: 5, price: 250 }], price: 250, availability: "ok" }]);
    expect(JSON.stringify(camps)).not.toContain("250");
    expect(camps[0].options[0].daysCount).toBe(5);
    const reqs = mapPlayerRequests([{ consent_request_id: ID, kind: "camp", item_id: ID, title: "Camp", status: "awaiting_payment", amount: 250, created_at: "2026-12-22" }]);
    expect(JSON.stringify(reqs)).not.toContain("250");
    expect(reqs[0].status).toBe("awaiting_payment");
    expect(mapPlayerRequests([{ consent_request_id: ID, item_id: ID, status: "weird", created_at: "x" }])[0].status).toBe("awaiting_club");
  });

  it("roster keeps only first name, initial, number, position, consented photo", () => {
    const r = mapRoster([{ athlete_id: ID, first_name: "Lucas", last_initial: "Sm", last_name: "Smith", dob: "2014-01-01", email: "x@example.test", jersey_number: 11, player_position: "center", photo_path: null, is_me: false }]);
    expect(r[0]).toEqual({ athleteId: ID, firstName: "Lucas", lastInitial: "S", jerseyNumber: 11, position: "center", photoPath: null, isMe: false });
  });

  it("guardian requests show the amount and currency from the record", () => {
    const g = mapGuardianRequests([{ consent_request_id: ID, athlete_id: ID, athlete_first_name: "Noa", status: "pending", created_at: "x",
      items: [{ id: ID, kind: "camp", activity: "Camp", edition: "PW1", starts_on: "2027-01-01", status: "pending" }],
      prices: [{ id: ID, amount: 250, currency: "EUR" }], consent_forms: [] }]);
    expect(g[0].items[0]).toMatchObject({ amount: 250, currency: "EUR", title: "Camp — PW1" });
  });

  it("settings mapper", () => {
    expect(mapSettings({ portal_enabled: true, feature_enabled: true, approval_age: 13, approval_age_floor: 13, retention_months: 24 })).toMatchObject({ portalEnabled: true, approvalAge: 13, approvalAgeFloor: 13 });
  });

  it("dates", () => {
    expect(addDays("2026-12-30", 3)).toBe("2027-01-02");
  });
});

describe("player portal: messaging rules mirror", () => {
  const player = { orgId: ORG, active: true, messagingAllowed: true, isMinor: true };

  it("player -> office or a serving, unblocked coach only", () => {
    expect(playerCanMessage(player, { orgId: ORG, kind: "office" })).toBe(true);
    expect(playerCanMessage(player, { orgId: ORG, kind: "coach", servesPlayer: true })).toBe(true);
    expect(playerCanMessage(player, { orgId: ORG, kind: "coach", servesPlayer: false })).toBe(false);
    expect(playerCanMessage(player, { orgId: ORG, kind: "coach", servesPlayer: true, blocked: true })).toBe(false);
    expect(playerCanMessage(player, { orgId: ORG, kind: "player" })).toBe(false);
    expect(playerCanMessage(player, { orgId: ORG, kind: "guardian" })).toBe(false);
    expect(playerCanMessage(player, { orgId: OTHER, kind: "office" })).toBe(false);
    expect(playerCanMessage({ ...player, active: false }, { orgId: ORG, kind: "office" })).toBe(false);
    expect(playerCanMessage({ ...player, messagingAllowed: false }, { orgId: ORG, kind: "office" })).toBe(false);
  });

  it("staff -> player: office, or the coach who serves the athlete, unless blocked", () => {
    const coach = { id: "c", orgId: ORG, roles: ["coach"] as const };
    const admin = { id: "a", orgId: ORG, roles: ["admin"] as const };
    const p = { ...player, servedByStaff: false, blockedForStaff: false };
    expect(staffCanMessagePlayer(admin, p)).toBe(true);
    expect(staffCanMessagePlayer(coach, p)).toBe(false);
    expect(staffCanMessagePlayer(coach, { ...p, servedByStaff: true })).toBe(true);
    expect(staffCanMessagePlayer(coach, { ...p, servedByStaff: true, blockedForStaff: true })).toBe(false);
    expect(staffCanMessagePlayer({ ...admin, orgId: OTHER }, p)).toBe(false);
  });

  it("posting and the guardian-copy invariant", () => {
    const base = { kind: "direct" as const, status: "open" as const, blocked: false, isMember: true, allowReplies: true, repliesInChannels: true };
    expect(playerCanPost(base)).toBe(true);
    expect(playerCanPost({ ...base, blocked: true })).toBe(false);
    expect(playerCanPost({ ...base, kind: "channel", repliesInChannels: false })).toBe(false);
    expect(minorThreadValid({ players: 1, guardians: 0, playerIsMinor: true })).toBe(false);
    expect(minorThreadValid({ players: 1, guardians: 2, playerIsMinor: true })).toBe(true);
    expect(minorThreadValid({ players: 2, guardians: 2, playerIsMinor: true })).toBe(false);
    expect(minorThreadValid({ players: 1, guardians: 0, playerIsMinor: false })).toBe(true);
  });

  it("quiet hours wrap midnight (founder default 21:00-07:00)", () => {
    expect(inQuietHours("22:30", "21:00", "07:00")).toBe(true);
    expect(inQuietHours("06:59", "21:00", "07:00")).toBe(true);
    expect(inQuietHours("07:00", "21:00", "07:00")).toBe(false);
    expect(inQuietHours("12:00", "21:00", "07:00")).toBe(false);
    expect(inQuietHours("13:00", "12:00", "14:00")).toBe(true);
    expect(inQuietHours("13:00", "12:00", "12:00")).toBe(false);
  });

  it("thread path for players", () => {
    expect(playerThreadPath(ID)).toBe(`/player/messages/${ID}`);
  });
});

describe("player portal: feature flag", () => {
  it("is in the catalog, in no plan by default (platform grant + club switch)", () => {
    const f = FEATURE_CATALOG.find((x) => x.key === "player_portal");
    expect(f).toMatchObject({ category: "family", tier: null, addon: null });
    for (const t of ["starter", "club", "academy", "federation"] as const) expect(defaultPlanFeatures(t).player_portal).toBeUndefined();
  });
});
