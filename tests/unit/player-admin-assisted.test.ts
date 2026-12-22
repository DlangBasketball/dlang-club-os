import { beforeEach, describe, expect, it, vi } from "vitest";
import fs from "node:fs";
import path from "node:path";

// Admin-assisted set-up and approval of a player login (migration
// 20250420109860). Synthetic values only.

const ATHLETE = "00000000-0000-0000-0000-00000000a001";
const GUARDIAN = "00000000-0000-0000-0000-00000000b001";
const ORG = "00000000-0000-0000-0000-00000000c001";

// ---------------------------------------------------------------------------
// Server-action mocks: session, database client, after(), revalidate, jobs.
// ---------------------------------------------------------------------------
const state = vi.hoisted(() => ({
  roles: ["admin"] as string[],
  signedIn: true,
  rpc: vi.fn(),
  after: [] as (() => unknown)[],
  deliver: vi.fn(async () => 1),
  dispatch: vi.fn(async () => ({ notificationId: null, emailLogId: "l1", emailOk: true })),
}));

vi.mock("server-only", () => ({}));
vi.mock("next/server", () => ({ after: (fn: () => unknown) => { state.after.push(fn); } }));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/log", () => ({ logError: vi.fn() }));
vi.mock("@/lib/player/jobs", () => ({ deliverAssistedNotices: state.deliver }));
vi.mock("@/lib/notifications/dispatch", () => ({ dispatchNotification: state.dispatch }));
vi.mock("@/lib/player/db", () => ({ playerDb: async () => ({ rpc: state.rpc }) }));
vi.mock("@/lib/player/server", async () => {
  const { playerErrorCode } = await import("@/lib/player/contract");
  const t = ((k: string) => k) as unknown as { dynamic: (k: string) => string };
  t.dynamic = (k: string) => k;
  const failWith = (_t: unknown, code: string) => ({ ok: false, code, error: `playerPortal.errors.${code}` });
  return {
    playerSession: async () => ({
      me: state.signedIn ? { id: "00000000-0000-0000-0000-00000000d001", orgId: ORG, roles: state.roles, fullName: "Synthetic Admin" } : null,
      t,
    }),
    failWith,
    failRpc: (_t: unknown, e: { message?: string } | string | null) => failWith(_t, playerErrorCode(typeof e === "string" ? e : e?.message ?? "")),
  };
});

import { adminAssistedApprove, adminCreatePairingCode, adminInvitePlayer } from "@/lib/player/admin-actions";
import {
  adminListSchema,
  adminPanelActions,
  assistedApproveSchema,
  isFutureDay,
  mapAdminRows,
  mapAdminView,
  type AdminPlayerAccountView,
} from "@/lib/player/admin";
import { playerErrorCode } from "@/lib/player/contract";
import { render } from "@/lib/notifications/templates";

const valid = { athleteId: ATHLETE, guardianProfileId: GUARDIAN, channel: "phone", confirmedOn: "2026-12-20", note: " Called the mother ", confirmed: true as const };

beforeEach(() => {
  state.roles = ["admin"];
  state.signedIn = true;
  state.rpc.mockReset();
  state.after = [];
  state.deliver.mockClear();
  state.dispatch.mockClear();
});

describe("assisted approval input", () => {
  it("accepts the full form and trims the note", () => {
    const p = assistedApproveSchema.parse(valid);
    expect(p.note).toBe("Called the mother");
    expect(p.channel).toBe("phone");
  });
  it("requires the confirmation tick, a known channel, a date and a short note", () => {
    expect(assistedApproveSchema.safeParse({ ...valid, confirmed: false }).success).toBe(false);
    expect(assistedApproveSchema.safeParse({ ...valid, channel: "sms" }).success).toBe(false);
    expect(assistedApproveSchema.safeParse({ ...valid, confirmedOn: "20.12.2026" }).success).toBe(false);
    expect(assistedApproveSchema.safeParse({ ...valid, note: "x".repeat(301) }).success).toBe(false);
    expect(assistedApproveSchema.safeParse({ ...valid, guardianProfileId: "nobody" }).success).toBe(false);
    expect(assistedApproveSchema.parse({ ...valid, note: "   " }).note).toBeNull();
  });
  it("flags a future club day", () => {
    expect(isFutureDay("2026-12-23", "2026-12-22")).toBe(true);
    expect(isFutureDay("2026-12-22", "2026-12-22")).toBe(false);
  });
  it("falls back to the pending list for unknown filters", () => {
    expect(adminListSchema.parse({ status: "bogus", q: "x".repeat(200) })).toEqual({ status: "pending", q: "" });
    expect(adminListSchema.parse({ status: "revoked", q: " Lopes " })).toEqual({ status: "revoked", q: "Lopes" });
  });
});

describe("database error codes", () => {
  it("maps the new codes to translated contract codes", () => {
    for (const c of ["ASSISTED_FORM_REQUIRED", "GUARDIAN_REQUIRED", "GUARDIAN_MISMATCH", "RESTORE_GUARDIAN_ONLY", "RESTORE_REQUIRED", "DATE_IN_FUTURE", "NO_LOGIN"]) {
      expect(playerErrorCode(`ERROR: ${c}`)).toBe(c);
    }
  });
});

const baseView: AdminPlayerAccountView = mapAdminView({
  feature_on: true, athlete_id: ATHLETE, first_name: "Zoé", age: 10, approval_age: 12, guardian_only: false,
  status: "pending", has_login: true, unconfirmed: false, method: "device", approval_required: true,
  guardians: [{ profile_id: GUARDIAN, name: "Synthetic Guardian", can_confirm: true, is_revoker: false, email: "leak@example.test" }],
  last_assisted: null, email: "leak@example.test",
});

describe("admin panel view", () => {
  it("whitelists fields (no contact data passes through)", () => {
    expect(JSON.stringify(baseView)).not.toContain("leak@example.test");
    expect(baseView.guardians).toEqual([{ profileId: GUARDIAN, name: "Synthetic Guardian", canConfirm: true, isRevoker: false, tooNew: false, isStaff: false }]);
  });
  it("maps the revoker-left flag and too-new guardians (109870)", () => {
    expect(baseView.revokerInFamily).toBe(true);
    const v = mapAdminView({ feature_on: true, athlete_id: ATHLETE, status: "revoked", has_login: true, revoked_by: "guardian", revoker_in_family: false,
      guardians: [{ profile_id: GUARDIAN, name: "G", can_confirm: false, is_revoker: false, too_new: true }] });
    expect(v.revokerInFamily).toBe(false);
    expect(v.guardians[0].tooNew).toBe(true);
    expect(adminPanelActions(v).assist).toBe(false);
  });
  it("never offers the form for a copy of a paused child; maps staff guardians (109880)", () => {
    expect(adminPanelActions({ ...baseView, duplicateOfPaused: true }).assist).toBe(false);
    const v = mapAdminView({ feature_on: true, athlete_id: ATHLETE, status: "pending", has_login: true, duplicate_of_paused: true,
      guardians: [{ profile_id: GUARDIAN, name: "G", can_confirm: false, is_staff: true }] });
    expect(v.duplicateOfPaused).toBe(true);
    expect(v.guardians[0].isStaff).toBe(true);
  });
  it("offers the assisted form for a pending account with a guardian", () => {
    expect(adminPanelActions(baseView)).toEqual({ setup: false, assist: true, assistKind: "approve" });
  });
  it("offers set-up only without a login", () => {
    expect(adminPanelActions({ ...baseView, status: "none", hasLogin: false })).toEqual({ setup: true, assist: false, assistKind: null });
  });
  it("never offers the assisted form for a US under-13 (COPPA)", () => {
    expect(adminPanelActions({ ...baseView, guardianOnly: true }).assist).toBe(false);
  });
  it("offers a restore only when a guardian may be named", () => {
    const revoked = { ...baseView, status: "revoked" as const };
    expect(adminPanelActions(revoked)).toEqual({ setup: false, assist: true, assistKind: "restore" });
    expect(adminPanelActions({ ...revoked, guardians: [{ ...revoked.guardians[0], canConfirm: false }] }).assist).toBe(false);
  });
  it("offers nothing when the portal is off or the account is already approved", () => {
    expect(adminPanelActions({ ...baseView, featureOn: false })).toEqual({ setup: false, assist: false, assistKind: null });
    expect(adminPanelActions({ ...baseView, status: "active" }).assist).toBe(false);
    expect(adminPanelActions({ ...baseView, status: "active", unconfirmed: true }).assist).toBe(true);
  });
  it("maps list rows", () => {
    const [r] = mapAdminRows([{ athlete_id: ATHLETE, first_name: "Zoé", last_name: "Synthetic", status: "weird", guardians_with_login: "2" }]);
    expect(r.status).toBe("pending");
    expect(r.guardiansWithLogin).toBe(2);
  });
});

describe("adminAssistedApprove", () => {
  it("refuses a non-admin before touching the database", async () => {
    state.roles = ["finance"];
    const r = await adminAssistedApprove(valid);
    expect(r).toMatchObject({ ok: false, code: "NOT_AUTHORIZED" });
    expect(state.rpc).not.toHaveBeenCalled();
  });
  it("refuses a signed-out caller", async () => {
    state.signedIn = false;
    expect(await adminAssistedApprove(valid)).toMatchObject({ ok: false, code: "NOT_AUTHENTICATED" });
  });
  it("requires the confirmation tick", async () => {
    expect(await adminAssistedApprove({ ...valid, confirmed: false })).toMatchObject({ ok: false, code: "CONSENT_REQUIRED" });
    expect(state.rpc).not.toHaveBeenCalled();
  });
  it("sends only the form fields (never an org id) and queues the guardians' notice", async () => {
    state.rpc.mockResolvedValue({ data: { status: "active", kind: "approve", replayed: false }, error: null });
    const r = await adminAssistedApprove({ ...valid, orgId: "attacker-org" });
    expect(r).toEqual({ ok: true, data: { status: "active", kind: "approve" } });
    expect(state.rpc).toHaveBeenCalledWith("player_account_assisted_approve", {
      p_athlete: ATHLETE, p_guardian: GUARDIAN, p_channel: "phone", p_confirmed_on: "2026-12-20", p_note: "Called the mother", p_confirmed: true,
    });
    expect(state.after).toHaveLength(1);
    await state.after[0]();
    expect(state.deliver).toHaveBeenCalled();
  });
  it("does not notify again on a replay", async () => {
    state.rpc.mockResolvedValue({ data: { status: "active", replayed: true }, error: null });
    await adminAssistedApprove(valid);
    expect(state.after).toHaveLength(0);
  });
  it("returns the COPPA refusal as a translated code", async () => {
    state.rpc.mockResolvedValue({ data: null, error: { message: "GUARDIAN_REQUIRED" } });
    expect(await adminAssistedApprove(valid)).toEqual({ ok: false, code: "GUARDIAN_REQUIRED", error: "playerPortal.errors.GUARDIAN_REQUIRED" });
  });
  it("returns the restore rule as a translated code", async () => {
    state.rpc.mockResolvedValue({ data: null, error: { message: "RESTORE_GUARDIAN_ONLY" } });
    expect(await adminAssistedApprove(valid)).toMatchObject({ ok: false, code: "RESTORE_GUARDIAN_ONLY" });
  });
});

describe("adminCreatePairingCode / adminInvitePlayer", () => {
  it("creates a code: only its hash goes to the database", async () => {
    state.rpc.mockResolvedValue({ data: { expires_at: "2026-12-22T10:10:00Z" }, error: null });
    const r = await adminCreatePairingCode({ athleteId: ATHLETE });
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.data.code).toMatch(/^[A-Z2-9]{8}$/);
    expect(r.data.consentVersion).toBeNull();
    const [fn, args] = state.rpc.mock.calls[0];
    expect(fn).toBe("player_pair_create_admin");
    expect(args.p_code_hash).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(args)).not.toContain(r.data.code);
  });
  it("maps the restore-first refusal", async () => {
    state.rpc.mockResolvedValue({ data: null, error: { message: "RESTORE_REQUIRED" } });
    expect(await adminCreatePairingCode({ athleteId: ATHLETE })).toMatchObject({ ok: false, code: "RESTORE_REQUIRED" });
  });
  it("refuses coaches", async () => {
    state.roles = ["coach"];
    expect(await adminCreatePairingCode({ athleteId: ATHLETE })).toMatchObject({ ok: false, code: "NOT_AUTHORIZED" });
    expect(await adminInvitePlayer({ athleteId: ATHLETE, email: "kid@example.test" })).toMatchObject({ ok: false, code: "NOT_AUTHORIZED" });
    expect(state.rpc).not.toHaveBeenCalled();
  });
  it("validates the e-mail and sends the invite after the database accepted it", async () => {
    expect(await adminInvitePlayer({ athleteId: ATHLETE, email: "not-an-email" })).toMatchObject({ ok: false, code: "INVALID_INPUT" });
    state.rpc.mockResolvedValue({ data: { invitation_id: "i1", expires_at: "2026-12-29T10:00:00Z" }, error: null });
    const r = await adminInvitePlayer({ athleteId: ATHLETE, email: " Kid@Example.test " });
    expect(r.ok).toBe(true);
    const [fn, args] = state.rpc.mock.calls[0];
    expect(fn).toBe("player_invite_create_admin");
    expect(args.p_email).toBe("kid@example.test");
    expect(args.p_token_hash).toMatch(/^[0-9a-f]{64}$/);
    await state.after[0]();
    expect(state.dispatch).toHaveBeenCalledWith(expect.objectContaining({ orgId: ORG, type: "staff_invitation", toEmail: "kid@example.test" }));
  });
});

describe("safeguard notice e-mail", () => {
  const vars = {
    parent_name: "Guardian", athlete_name: "Zoélie", club_name: "Test Club", confirmed_by: "Synthetic Mum",
    channel: "phone" as const, portal_path: `/parent/children/${ATHLETE}/player`, token_path: "/consent/player/tok_ABCDEFGHIJKLMNOPQRSTUV",
  };
  it("subject carries the club only; body names the confirming guardian and channel; pause link carries the token", () => {
    for (const language of ["en", "fr", "de", "it", "es"]) {
      const r = render("player_account_assisted", vars, { language, baseUrl: "https://club.example" });
      expect(r.subject).toContain("Test Club");
      expect(r.subject).not.toContain("Zoélie");
      expect(r.subject).not.toContain("Synthetic Mum");
      expect(r.title).toContain("Zoélie");
      expect(r.body).toContain("Synthetic Mum");
      expect(r.html).toContain("https://club.example/consent/player/tok_ABCDEFGHIJKLMNOPQRSTUV");
      expect(r.html).not.toContain(ATHLETE);
      expect(r.link ?? "").not.toContain("tok_");
      for (const f of [r.subject, r.title, r.body, r.html]) expect(f).not.toMatch(/\bundefined\b|\bnull\b|\{\{|playerAccess\./);
    }
  });
  it("renders in English and French", () => {
    const en = render("player_account_assisted", vars, { language: "en" });
    expect(en.title).toBe("Test Club activated Zoélie's player account");
    expect(en.body).toBe("Confirmed by Synthetic Mum by phone. If this wasn't agreed, pause access.");
    const fr = render("player_account_assisted", { ...vars, channel: "paper_form" }, { language: "fr" });
    expect(fr.subject).toBe("Un compte joueur a été activé en votre nom (Test Club)");
    expect(fr.body).toBe("Confirmé par Synthetic Mum par formulaire papier signé. Si ce n'était pas convenu, suspendez l'accès.");
  });
});

describe("catalogs", () => {
  it("has every admin key in the 5 languages", () => {
    const flat = (o: unknown, p = ""): string[] =>
      o && typeof o === "object" ? Object.entries(o as Record<string, unknown>).flatMap(([k, v]) => flat(v, p ? `${p}.${k}` : k)) : [p];
    const read = (loc: string) => JSON.parse(fs.readFileSync(path.join(process.cwd(), "src/messages", `${loc}.json`), "utf8"));
    const en = read("en");
    const keys = [...flat(en.playerAccess.admin, "admin"), ...flat(en.playerAccess.email.assisted, "assisted")];
    expect(keys.length).toBeGreaterThan(80);
    for (const loc of ["fr", "de", "it", "es"]) {
      const c = read(loc);
      const have = new Set([...flat(c.playerAccess.admin, "admin"), ...flat(c.playerAccess.email.assisted, "assisted")]);
      for (const k of keys) expect(have.has(k), `${loc} ${k}`).toBe(true);
    }
  });
});
