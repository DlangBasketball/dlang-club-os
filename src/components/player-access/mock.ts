import "server-only";
import { cookies } from "next/headers";
import { getMyAthletes } from "@/lib/participants/my-athletes";
import { getI18n } from "@/lib/i18n/server";
import type * as C from "@/lib/player/contract";
import { PLAYER_PORTAL_DEFAULTS } from "@/lib/player/contract";
import { PAIR_CODE_ALPHABET, PAIR_CODE_TTL_MS } from "./pairing";

/**
 * DEVELOPMENT-ONLY stand-in for the stream A implementation, so the parent
 * screens can be built and screenshotted before the database side lands.
 * Active only when PLAYER_ACCESS_MOCK=1 AND NODE_ENV is not "production";
 * never in a production build. Uses the signed-in guardian's own (synthetic,
 * local) children for names; all statuses live in process memory.
 * Delete this file once stream A is merged (see WAVE2-player-parent.md).
 */
export function isPlayerAccessMock(): boolean {
  return process.env.NODE_ENV !== "production" && process.env.PLAYER_ACCESS_MOCK === "1";
}

type Store = {
  status: Record<string, C.GuardianPlayerAccount["status"]>;
  requests: Record<string, C.GuardianRequest["status"]>;
  settings: C.PlayerPortalSettings | null;
  signedOut: Record<string, boolean>;
};
const g = globalThis as unknown as { __playerAccessMock?: Record<string, Store> };
/** In-memory state, one per UI language so FR and EN e2e runs start from the same fixtures. */
export async function mockStore(): Promise<Store> {
  const scope = (await cookies()).get("locale")?.value ?? "default";
  g.__playerAccessMock ??= {};
  g.__playerAccessMock[scope] ??= { status: {}, requests: {}, settings: null, signedOut: {} };
  return g.__playerAccessMock[scope];
}

const iso = (ms: number) => new Date(Date.now() + ms).toISOString();

export async function mockAccounts(): Promise<C.GuardianPlayerAccount[]> {
  const kids = (await getMyAthletes()).filter((a) => a.kind === "child");
  const s = await mockStore();
  return kids.map((a, i) => {
    const initial: C.GuardianPlayerAccount["status"] = i === 0 ? "pending" : i === 1 ? "none" : "active";
    const status = s.status[a.id] ?? initial;
    return {
      athleteId: a.id,
      firstName: a.firstName,
      age: i === 0 ? 10 : a.age,
      status,
      method: status === "none" ? null : i === 0 ? "email" : "device",
      approvalRequired: i === 0,
      approvedAt: status === "active" ? iso(-86_400_000) : null,
      revokedAt: status === "revoked" ? iso(-60_000) : null,
      canReapprove: status === "revoked",
      expiresAt: status === "pending" ? iso(13 * 86_400_000) : null,
    };
  });
}

export async function mockDevices(athleteId: string): Promise<C.PlayerDevice[]> {
  const s = await mockStore();
  if (s.signedOut[athleteId] || s.status[athleteId] === "revoked") return [];
  return [{ id: `mock-session-${athleteId.slice(0, 4)}`, createdAt: iso(-3 * 86_400_000), lastSeenAt: iso(-3_600_000), userAgent: "Mobile Safari" }];
}

export async function mockRequests(): Promise<C.GuardianRequest[]> {
  const kids = (await getMyAthletes()).filter((a) => a.kind === "child");
  const { ctx } = await getI18n();
  const s = await mockStore();
  if (!kids.length) return [];
  const a = kids[0];
  const b = kids[1] ?? kids[0];
  return [
    {
      consentRequestId: "mock-req-camp", athleteId: a.id, athleteFirstName: a.firstName,
      status: s.requests["mock-req-camp"] ?? "pending", createdAt: iso(-7_200_000), expiresAt: iso(46 * 3_600_000),
      items: [{ kind: "camp", itemId: "mock-item-1", title: "Summer Camp · Week 1", startsAt: "2027-07-05", endsAt: "2027-07-09", amount: 290, currency: ctx.currency, status: "pending" }],
      consentForms: [{ id: "mock-form-1", key: "camp_rules", title: "Camp rules", version: 2, required: true }],
    },
    {
      consentRequestId: "mock-req-pt", athleteId: b.id, athleteFirstName: b.firstName,
      status: s.requests["mock-req-pt"] ?? "pending", createdAt: iso(-3_600_000), expiresAt: iso(47 * 3_600_000),
      items: [{ kind: "training", itemId: "mock-item-2", title: "Shooting 1:1", startsAt: iso(5 * 86_400_000), endsAt: iso(5 * 86_400_000 + 3_600_000), amount: 80, currency: ctx.currency, status: "requested" }],
      consentForms: [],
    },
  ];
}

export async function mockTokenView(token: string): Promise<C.PlayerAccountTokenView | null> {
  if (!token.startsWith("mock")) return null;
  const s = await mockStore();
  const id = "mock-athlete";
  const initial = token.startsWith("mock-notice") ? "active" : "pending";
  const st = s.status[id] ?? initial;
  return {
    athleteId: id, athleteFirstName: "Léa", status: st === "none" ? "pending" : st,
    method: initial === "active" ? "email" : "email", clubName: "Demo Club", expiresAt: iso(13 * 86_400_000),
    consentForm: { id: "mock-form-pa", key: "player_account", title: "Player account", body: null, version: 1 }, canApprove: true,
  };
}

export async function mockSettings(): Promise<C.PlayerPortalSettings> {
  return (await mockStore()).settings ?? { featureEnabled: true, approvalAgeFloor: 0, ...PLAYER_PORTAL_DEFAULTS, portalEnabled: true };
}

export function mockPairCode(): C.PairingCode {
  let code = "";
  for (let i = 0; i < 8; i++) code += PAIR_CODE_ALPHABET[Math.floor(Math.random() * PAIR_CODE_ALPHABET.length)];
  return { code, expiresAt: new Date(Date.now() + PAIR_CODE_TTL_MS).toISOString(), consentVersion: 1 };
}
