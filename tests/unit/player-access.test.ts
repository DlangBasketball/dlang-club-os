import { describe, expect, it } from "vitest";
import { render, type NotifType } from "@/lib/notifications/templates";
import { formatCountdown, formatPairCode, isPlayerLinkToken, pairUrl, remainingMs, PAIR_CODE_ALPHABET } from "@/components/player-access/pairing";
import { accountActions, isRecentNotice, requestTotal, settingsIssues, sortRequests } from "@/components/player-access/rules";
import type { GuardianPlayerAccount, GuardianRequest } from "@/lib/player/contract";

// Synthetic values only.
const CHILD = "Zoélie";
const CLUB = "Test Club";
const TOKEN = "tok_ABCDEFGHIJKLMNOPQRSTUV";
const ATHLETE = "00000000-0000-0000-0000-00000000a001";

describe("pairing helpers", () => {
  it("formats an 8-character code as two groups", () => {
    expect(formatPairCode("abcd2345")).toBe("ABCD-2345");
    expect(formatPairCode("AB-CD 23 45")).toBe("ABCD-2345");
    expect(formatPairCode("ABC")).toBe("ABC");
  });
  it("uses an alphabet without look-alike characters", () => {
    expect(PAIR_CODE_ALPHABET).not.toMatch(/[01IOL]/);
  });
  it("counts down to zero and never below", () => {
    const now = Date.parse("2026-12-22T10:00:00Z");
    expect(remainingMs("2026-12-22T10:10:00Z", now)).toBe(600_000);
    expect(remainingMs("2026-12-22T09:59:00Z", now)).toBe(0);
    expect(remainingMs("garbage", now)).toBe(0);
    expect(formatCountdown(600_000)).toBe("10:00");
    expect(formatCountdown(59_001)).toBe("1:00");
    expect(formatCountdown(9_000)).toBe("0:09");
    expect(formatCountdown(-5)).toBe("0:00");
  });
  it("builds the QR payload on the same host, code only", () => {
    expect(pairUrl("https://club.example/", "abcd-2345")).toBe("https://club.example/player/pair?code=ABCD2345");
  });
  it("accepts opaque tokens and refuses ids / junk", () => {
    expect(isPlayerLinkToken(TOKEN)).toBe(true);
    expect(isPlayerLinkToken("short")).toBe(false);
    expect(isPlayerLinkToken("../../etc/passwd")).toBe(false);
  });
});

const acct = (o: Partial<GuardianPlayerAccount>): GuardianPlayerAccount => ({
  athleteId: ATHLETE, firstName: CHILD, age: 10, status: "none", method: null, approvalRequired: false,
  approvedAt: null, revokedAt: null, canReapprove: false, expiresAt: null, ...o,
});

describe("account rules", () => {
  it("offers pairing and invite only without a login", () => {
    expect(accountActions(acct({ status: "none" }))).toMatchObject({ pair: true, invite: true, approve: false, revoke: false });
  });
  it("pending: approve or revoke", () => {
    expect(accountActions(acct({ status: "pending" }))).toMatchObject({ approve: true, revoke: true, pair: false });
  });
  it("active: revoke + devices; re-pair only for phone-managed logins", () => {
    expect(accountActions(acct({ status: "active", method: "device" }))).toMatchObject({ revoke: true, devices: true, pair: true });
    expect(accountActions(acct({ status: "active", method: "email" }))).toMatchObject({ revoke: true, devices: true, pair: false });
  });
  it("revoked: only the revoking guardian (canReapprove) may restore", () => {
    expect(accountActions(acct({ status: "revoked", canReapprove: false })).restore).toBe(false);
    expect(accountActions(acct({ status: "revoked", canReapprove: true })).restore).toBe(true);
    expect(accountActions(acct({ status: "revoked", canReapprove: true })).approve).toBe(false);
  });
  it("shows the 12-17 notice only for recent logins that needed no approval", () => {
    const now = Date.parse("2026-12-22T10:00:00Z");
    expect(isRecentNotice(acct({ status: "active", approvalRequired: false, approvedAt: "2026-12-20T10:00:00Z" }), now)).toBe(true);
    expect(isRecentNotice(acct({ status: "active", approvalRequired: false, approvedAt: "2026-11-01T10:00:00Z" }), now)).toBe(false);
    expect(isRecentNotice(acct({ status: "active", approvalRequired: true, approvedAt: "2026-12-20T10:00:00Z" }), now)).toBe(false);
    expect(isRecentNotice(acct({ status: "pending" }), now)).toBe(false);
  });
});

const req = (o: Partial<GuardianRequest>): GuardianRequest => ({
  consentRequestId: "r", athleteId: ATHLETE, athleteFirstName: CHILD, status: "pending", createdAt: "2026-12-20T10:00:00Z",
  expiresAt: "2026-12-22T10:00:00Z", items: [], consentForms: [], ...o,
});

describe("requests inbox rules", () => {
  it("lists pending first by hold end, then the rest newest first", () => {
    const { open, past } = sortRequests([
      req({ consentRequestId: "a", expiresAt: "2026-12-23T00:00:00Z" }),
      req({ consentRequestId: "b", expiresAt: "2026-12-22T00:00:00Z" }),
      req({ consentRequestId: "c", status: "declined", createdAt: "2026-12-01T00:00:00Z" }),
      req({ consentRequestId: "d", status: "accepted", createdAt: "2026-12-10T00:00:00Z" }),
    ]);
    expect(open.map((r) => r.consentRequestId)).toEqual(["b", "a"]);
    expect(past.map((r) => r.consentRequestId)).toEqual(["d", "c"]);
  });
  it("totals in the record currency, refuses mixed currencies", () => {
    const item = { kind: "camp" as const, itemId: "i", title: "x", startsAt: null, endsAt: null, status: "pending" };
    expect(requestTotal(req({ items: [{ ...item, amount: 100, currency: "EUR" }, { ...item, amount: 50, currency: "EUR" }] }))).toEqual({ amount: 150, currency: "EUR" });
    expect(requestTotal(req({ items: [{ ...item, amount: 100, currency: "EUR" }, { ...item, amount: 50, currency: "USD" }] }))).toBeNull();
    expect(requestTotal(req({ items: [{ ...item, amount: null, currency: null }] }))).toBeNull();
  });
});

describe("admin settings validation", () => {
  const ok = { portalEnabled: true, approvalAge: 12, requestsEnabled: true, messagingEnabled: true, repliesInChannels: true, quietStart: "21:00", quietEnd: "07:00", retentionMonths: 24, selfBookingEnabled: true, selfBookingMinAge: 13 };
  it("accepts the founder defaults", () => expect(settingsIssues(ok, 0)).toEqual([]));
  it("enforces the US / EU floor and the 18 ceiling", () => {
    expect(settingsIssues(ok, 13)).toEqual(["belowFloor"]);
    expect(settingsIssues({ ...ok, approvalAge: 16, selfBookingMinAge: 16 }, 16)).toEqual([]);
    expect(settingsIssues({ ...ok, approvalAge: 19 }, 0)).toEqual(["aboveCeiling"]);
    expect(settingsIssues({ ...ok, approvalAge: Number.NaN }, 0)).toContain("belowFloor");
  });
  it("clamps the self-booking age to the legal floor and 18", () => {
    expect(settingsIssues({ ...ok, approvalAge: 13 }, 13)).toEqual([]);
    expect(settingsIssues({ ...ok, approvalAge: 13, selfBookingMinAge: 12 }, 13)).toEqual(["selfAgeBelowFloor"]);
    expect(settingsIssues({ ...ok, selfBookingMinAge: 19 }, 0)).toEqual(["selfAgeAboveCeiling"]);
  });
  it("checks quiet hours and retention", () => {
    expect(settingsIssues({ ...ok, quietStart: "21:00", quietEnd: "21:00" }, 0)).toEqual(["quietHours"]);
    expect(settingsIssues({ ...ok, quietStart: "25:00" }, 0)).toEqual(["quietHours"]);
    expect(settingsIssues({ ...ok, retentionMonths: 11 }, 0)).toEqual(["retention"]);
  });
});

const TYPES: NotifType[] = ["player_account_approval", "player_account_notice", "player_account_revoked", "player_request_received", "player_request_decided"];
const vars = {
  parent_name: "Guardian", athlete_name: CHILD, club_name: CLUB, expires_at: "2027-01-05T10:00:00Z",
  portal_path: `/parent/children/${ATHLETE}/player`, token_path: `/consent/player/${TOKEN}`,
  request_kind: "camp" as const, program_name: "Winter Camp", decision: "declined" as const, message: "Next time",
};

describe("player portal e-mails", () => {
  it.each(TYPES)("%s: subject carries no personal data", (type) => {
    for (const language of ["en", "fr", "de", "it", "es"]) {
      const r = render(type, vars, { language, baseUrl: "https://club.example" });
      expect(r.subject).not.toContain(CHILD);
      expect(r.subject).not.toContain("Guardian");
      expect(r.subject).toContain(CLUB);
      for (const f of [r.subject, r.title, r.body, r.html]) expect(f).not.toMatch(/\bundefined\b|\bnull\b|\bNaN\b|\{\{|playerAccess\./);
    }
  });

  it("e-mail links carry the token, never the athlete id; the in-app link never carries the token", () => {
    for (const type of ["player_account_approval", "player_account_notice"] as const) {
      const r = render(type, vars, { language: "en", baseUrl: "https://club.example" });
      expect(r.html).toContain(`https://club.example/consent/player/${TOKEN}`);
      expect(r.html).not.toContain(ATHLETE);
      expect(r.link ?? "").not.toContain(TOKEN);
    }
  });

  it("the decision to the player never shows money", () => {
    const r = render("player_request_decided", { ...vars, amount_due: 290 }, { language: "en", currency: "CHF" });
    expect(r.html).not.toMatch(/CHF|290/);
    expect(r.body).toContain("Next time");
  });

  it("renders the approval request in French", () => {
    const r = render("player_account_approval", vars, { language: "fr" });
    expect(r.subject).toBe(`Un compte joueur attend votre approbation (${CLUB})`);
    expect(r.title).toBe(`Approuver le compte joueur de ${CHILD}`);
  });

  it.each(TYPES)("%s: snapshot of subject / title / body (en)", (type) => {
    const r = render(type, vars, { language: "en" });
    expect({ subject: r.subject, title: r.title, body: r.body, link: r.link }).toMatchSnapshot();
  });
});
