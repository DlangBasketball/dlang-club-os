import { beforeEach, describe, expect, it, vi } from "vitest";

// Safeguard notice after an admin-assisted approval: lease + settle, never
// sent without a pause link (migration 20250420109870, review round 2 S1).
// Plus GUARDIAN_TOO_NEW (N1) and the pending / paused "Myself" rule (N2).
// Synthetic values only.

const ORG = "00000000-0000-0000-0000-00000000c001";
const ATHLETE = "00000000-0000-0000-0000-00000000a001";
const G1 = "00000000-0000-0000-0000-00000000b001";
const G2 = "00000000-0000-0000-0000-00000000b002";

const state = vi.hoisted(() => ({
  rpc: vi.fn(),
  notify: vi.fn(),
  logError: vi.fn(),
}));

vi.mock("server-only", () => ({}));
vi.mock("next/headers", () => ({ cookies: vi.fn(), headers: vi.fn() }));
vi.mock("@/lib/auth/get-user", () => ({ getSessionUser: vi.fn() }));
vi.mock("@/lib/i18n/server", () => ({ getTranslations: vi.fn() }));
vi.mock("@/lib/log", () => ({ logError: state.logError }));
vi.mock("@/lib/env", () => ({ env: { contactFormSecret: () => "x" } }));
vi.mock("@/lib/supabase/admin", () => ({ createAdminClient: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createClient: vi.fn() }));
vi.mock("@/lib/player/db", () => ({ playerAdminDb: () => ({ rpc: state.rpc }), playerDb: async () => ({ rpc: state.rpc }) }));
vi.mock("@/lib/notifications/player-access", () => ({
  notifyPlayerAccountAssisted: state.notify,
  notifyPlayerAccountApproval: vi.fn(),
  notifyPlayerAccountNotice: vi.fn(),
  notifyPlayerAccountRevoked: vi.fn(),
  notifyPlayerRequestDecided: vi.fn(),
  notifyPlayerRequestReceived: vi.fn(),
}));

import { assistedNoticeComplete, deliverClaimedNotices, parseClaimedNotices, type ClaimedNotice } from "@/lib/player/notice";
import { noticeAccountAssisted } from "@/lib/player/server";
import { playerErrorCode } from "@/lib/player/contract";
import { selfAccountBlocked } from "@/lib/participants/server";

const sent = (emailOk: boolean, notificationId: string | null = "n1") => ({ notificationId, emailLogId: "l1", emailOk });

describe("assistedNoticeComplete", () => {
  it("is complete only when every recipient got it with a token", () => {
    const rs = [{ profileId: G1, email: "g1@example.test", token: "t1" }, { profileId: G2, email: null, token: "t2" }];
    expect(assistedNoticeComplete(rs, [sent(true), sent(false, "n2")])).toBe(true);
  });
  it("a failed e-mail makes it incomplete", () => {
    const rs = [{ profileId: G1, email: "g1@example.test", token: "t1" }, { profileId: G2, email: "g2@example.test", token: "t2" }];
    expect(assistedNoticeComplete(rs, [sent(true), sent(false)])).toBe(false);
  });
  it("a recipient without a token makes it incomplete", () => {
    expect(assistedNoticeComplete([{ profileId: G1, email: "g1@example.test", token: null }], [sent(true)])).toBe(false);
  });
  it("a login-only guardian needs the in-app notice", () => {
    expect(assistedNoticeComplete([{ profileId: G1, email: null, token: "t" }], [sent(false, null)])).toBe(false);
  });
  it("missing results are incomplete", () => {
    expect(assistedNoticeComplete([{ profileId: G1, email: "g1@example.test", token: "t" }], [])).toBe(false);
  });
});

describe("parseClaimedNotices", () => {
  it("keeps rows with an id and a lease, whitelists the channel", () => {
    const rows = parseClaimedNotices([
      { id: "r1", org_id: ORG, athlete_id: ATHLETE, claimed_at: "2026-12-22T10:00:00Z", guardian_name: "Synthetic", channel: "phone" },
      { id: "r2", org_id: ORG, athlete_id: ATHLETE, claimed_at: null, channel: "phone" },
      { id: "r3", org_id: ORG, athlete_id: ATHLETE, claimed_at: "2026-12-22T10:00:00Z", channel: "fax" },
    ]);
    expect(rows.map((r) => r.id)).toEqual(["r1", "r3"]);
    expect(rows[1].channel).toBe("in_person");
    expect(parseClaimedNotices(null)).toEqual([]);
  });
});

describe("deliverClaimedNotices", () => {
  const row = (id: string): ClaimedNotice => ({ id, orgId: ORG, athleteId: ATHLETE, claimedAt: "2026-12-22T10:00:00Z", guardianName: "G", channel: "phone" });
  it("settles as sent only complete sends; failures and throws are left for the retry", async () => {
    const settle = vi.fn(async (_r: ClaimedNotice, ok: boolean) => ok);
    const send = vi.fn(async (r: ClaimedNotice) => {
      if (r.id === "boom") throw new Error("smtp down");
      return r.id === "ok";
    });
    const n = await deliverClaimedNotices([row("ok"), row("partial"), row("boom")], send, settle);
    expect(n).toBe(1);
    expect(settle.mock.calls.map((c) => [c[0].id, c[1]])).toEqual([["ok", true], ["partial", false], ["boom", false]]);
  });
  it("a settle error does not stop the batch", async () => {
    const settle = vi.fn(async (r: ClaimedNotice) => { if (r.id === "a") throw new Error("db"); return true; });
    expect(await deliverClaimedNotices([row("a"), row("b")], async () => true, settle)).toBe(1);
  });
});

describe("noticeAccountAssisted (all or nothing)", () => {
  const recipients = [
    { profile_id: G1, email: "g1@example.test", locale: "en", first_name: "Zoe" },
    { profile_id: null, email: "family@example.test", locale: null, first_name: "Zoe" },
  ];
  beforeEach(() => {
    state.rpc.mockReset();
    state.notify.mockReset();
    state.logError.mockReset();
  });

  it("issues a pause token per guardian, then sends; complete -> true", async () => {
    state.rpc.mockImplementation(async (fn: string) =>
      fn === "player_guardian_recipients" ? { data: recipients, error: null } : { data: { expires_at: "2027-01-05" }, error: null });
    state.notify.mockResolvedValue([sent(true), sent(true, null)]);
    expect(await noticeAccountAssisted(ORG, ATHLETE, "Synthetic", "phone")).toBe(true);
    const tokenCalls = state.rpc.mock.calls.filter((c) => c[0] === "player_account_issue_token");
    expect(tokenCalls).toHaveLength(2);
    expect(tokenCalls.every((c) => c[1].p_kind === "revoke" && /^[0-9a-f]{64}$/.test(c[1].p_token_hash))).toBe(true);
    const arg = state.notify.mock.calls[0][0];
    expect(arg.recipients.every((r: { token?: string | null }) => typeof r.token === "string" && r.token.length > 10)).toBe(true);
  });

  it("never sends when a token cannot be issued (retry instead)", async () => {
    state.rpc.mockImplementation(async (fn: string, args: Record<string, unknown>) =>
      fn === "player_guardian_recipients" ? { data: recipients, error: null }
        : args.p_recipient === null ? { data: null, error: { message: "boom" } } : { data: {}, error: null });
    expect(await noticeAccountAssisted(ORG, ATHLETE, "Synthetic", "phone")).toBe(false);
    expect(state.notify).not.toHaveBeenCalled();
  });

  it("a recipients read error is a retry, not an empty success", async () => {
    state.rpc.mockResolvedValue({ data: null, error: { message: "timeout" } });
    expect(await noticeAccountAssisted(ORG, ATHLETE, "Synthetic", "phone")).toBe(false);
    expect(state.notify).not.toHaveBeenCalled();
  });

  it("a failed e-mail is a retry", async () => {
    state.rpc.mockImplementation(async (fn: string) =>
      fn === "player_guardian_recipients" ? { data: recipients, error: null } : { data: {}, error: null });
    state.notify.mockResolvedValue([sent(true), sent(false, null)]);
    expect(await noticeAccountAssisted(ORG, ATHLETE, "Synthetic", "phone")).toBe(false);
  });

  it("no guardian to tell: settled (nothing to retry)", async () => {
    state.rpc.mockResolvedValue({ data: [], error: null });
    expect(await noticeAccountAssisted(ORG, ATHLETE, "Synthetic", "phone")).toBe(true);
    expect(state.notify).not.toHaveBeenCalled();
  });
});

describe("N1 / N2", () => {
  it("maps GUARDIAN_TOO_NEW", () => {
    expect(playerErrorCode("ERROR: GUARDIAN_TOO_NEW")).toBe("GUARDIAN_TOO_NEW");
    expect(playerErrorCode("ERROR: GUARDIAN_IS_STAFF")).toBe("GUARDIAN_IS_STAFF");
    expect(playerErrorCode("ERROR: DUPLICATE_OF_PAUSED")).toBe("DUPLICATE_OF_PAUSED");
    expect(playerErrorCode("ERROR: GUARDIAN_MISMATCH")).toBe("GUARDIAN_MISMATCH");
  });
  it("a pending or paused player account is not a bookable Myself", () => {
    expect(selfAccountBlocked("pending")).toBe(true);
    expect(selfAccountBlocked("revoked")).toBe(true);
    expect(selfAccountBlocked("active")).toBe(false);
    expect(selfAccountBlocked(undefined)).toBe(false);
  });
});
