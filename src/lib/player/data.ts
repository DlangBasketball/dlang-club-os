import "server-only";
import { cache } from "react";
import { getSessionUser } from "@/lib/auth/get-user";
import { logError } from "@/lib/log";
import { msgDb } from "@/lib/messaging/db";
import type * as C from "./contract";
import { playerDb } from "./db";
import { hashApprovalToken } from "./server";
import {
  addDays,
  localDate,
  mapAccountState,
  mapCampOffers,
  mapGuardianAccounts,
  mapGuardianRequests,
  mapGuardianSelfBooking,
  mapPtAvailability,
  mapSelfBookingStatus,
  mapPlayerRequests,
  mapRoster,
  mapSettings,
  mapTrainingCatalog,
  mapWeek,
  uuid,
} from "./validation";

/**
 * Player portal loaders (contract: ./contract.ts PlayerDataApi). Every read
 * goes through the signed-in user's client: the SQL functions resolve the
 * org and the athlete (current_player_athlete_id(): active accounts only).
 * A failed read returns an empty / null result and is logged; it never leaks
 * another family's or club's rows (RLS + definer checks decide).
 */

type J = Record<string, unknown>;

async function rpc<T = unknown>(fn: Parameters<Awaited<ReturnType<typeof playerDb>>["rpc"]>[0], args?: Record<string, unknown>): Promise<T | null> {
  const db = await playerDb();
  const { data, error } = await db.rpc(fn, args);
  if (error) {
    // NOT_ACTIVE / FEATURE_OFF are normal states for a waiting player: not logged.
    if (!/NOT_ACTIVE|FEATURE_OFF|NOT_AUTHENTICATED|NOT_FOUND|EXPIRED/.test(error.message)) logError(`player.${fn}`, error);
    return null;
  }
  return (data ?? null) as T | null;
}

export const getPlayerAccountState = cache(async (): Promise<C.PlayerAccountState> => {
  const j = await rpc<J>("player_account_state");
  return mapAccountState(j);
});

async function activeAccount(): Promise<Extract<C.PlayerAccountState, { linked: true }> | null> {
  const s = await getPlayerAccountState();
  return s.linked && s.status === "active" && s.featureEnabled ? s : null;
}

export async function getPlayerWeek(from?: string, days?: number): Promise<C.PlayerWeek | null> {
  const acc = await activeAccount();
  if (!acc) return null;
  const start = from && /^\d{4}-\d{2}-\d{2}$/.test(from) ? from : localDate(acc.timezone);
  const span = Math.min(Math.max(Math.trunc(days ?? 7), 1), 42);
  const j = await rpc<J>("player_schedule", { p_from: start, p_to: addDays(start, span - 1) });
  return j ? mapWeek(j) : null;
}

export async function getPlayerTeamRoster(teamId: string): Promise<C.PlayerRosterRow[]> {
  if (!uuid.safeParse(teamId).success) return [];
  const rows = await rpc<J[]>("player_team_roster", { p_team: teamId });
  return mapRoster(rows ?? []);
}

export async function listPlayerCamps(): Promise<C.PlayerCampOffer[]> {
  if (!(await activeAccount())) return [];
  return mapCampOffers((await rpc<J[]>("player_camp_offers")) ?? []);
}

export async function getPlayerTrainingCatalog(): Promise<C.PlayerTrainingCatalog | null> {
  if (!(await activeAccount())) return null;
  const j = await rpc<J>("player_training_catalog");
  return j ? mapTrainingCatalog(j) : null;
}

export async function listPlayerRequests(): Promise<C.PlayerRequest[]> {
  if (!(await activeAccount())) return [];
  return mapPlayerRequests((await rpc<J[]>("player_requests")) ?? []);
}

/** May the player book and pay themselves (109900)? Never an amount. */
export async function getPlayerSelfBookingStatus(): Promise<C.PlayerSelfBookingStatus | null> {
  if (!(await activeAccount())) return null;
  const j = await rpc<J>("player_self_booking_status");
  return j ? mapSelfBookingStatus(j) : null;
}

/** Private 1-on-1 availability of one service (times only; slots via generateSlots). */
export async function getPlayerPtAvailability(serviceId: string, fromDate?: string | null, days = 14): Promise<C.PlayerPtAvailability | null> {
  if (!uuid.safeParse(serviceId).success) return null;
  if (!(await activeAccount())) return null;
  const from = fromDate && /^\d{4}-\d{2}-\d{2}$/.test(fromDate) ? fromDate : null;
  const j = await rpc<J>("player_training_availability", { p_service: serviceId, p_from: from, p_days: Math.min(Math.max(Math.trunc(days), 1), 28) });
  return j ? mapPtAvailability(j) : null;
}

// ---------------------------------------------------------------------------
// Messages (existing messaging tables; the player rules live in SQL)
// ---------------------------------------------------------------------------
type InboxRow = {
  conversation_id: string;
  kind: "direct" | "channel";
  subject: string | null;
  status: string;
  office: boolean;
  scope_name: string | null;
  last_message_at: string;
  unread: number;
  has_family_side: boolean;
  people: string | null;
};

async function blockedSet(ids: string[]): Promise<Set<string>> {
  if (!ids.length) return new Set();
  const supabase = await msgDb();
  const { data } = await supabase.from("msg_participants").select("conversation_id").in("conversation_id", ids).not("blocked_at", "is", null);
  return new Set(((data ?? []) as { conversation_id: string }[]).map((r) => r.conversation_id));
}

function summary(r: InboxRow, blocked: Set<string>, repliesInChannels: boolean): C.PlayerThreadSummary {
  const isBlocked = blocked.has(r.conversation_id);
  return {
    conversationId: r.conversation_id,
    kind: r.kind,
    // Raw names only; the UI labels "office" / untitled threads from the catalog.
    title: r.subject ?? r.scope_name ?? r.people ?? "",
    lastMessageAt: r.last_message_at,
    unread: Number(r.unread ?? 0),
    guardiansCopied: r.kind === "direct" && Boolean(r.has_family_side),
    blocked: isBlocked,
    canPost: !isBlocked && r.status === "open" && (r.kind === "direct" || repliesInChannels),
  };
}

export async function listPlayerThreads(): Promise<C.PlayerThreadSummary[]> {
  const acc = await activeAccount();
  if (!acc) return [];
  const rows = (await rpc<InboxRow[]>("msg_inbox", { p_all: false, p_limit: 100 })) ?? [];
  const blocked = await blockedSet(rows.map((r) => r.conversation_id));
  return rows.map((r) => summary(r, blocked, acc.repliesInChannels));
}

export async function getPlayerThread(conversationId: string): Promise<C.PlayerThread | null> {
  const me = await getSessionUser();
  const acc = await activeAccount();
  if (!me || !acc || !uuid.safeParse(conversationId).success) return null;
  const rows = (await rpc<InboxRow[]>("msg_inbox", { p_all: true, p_limit: 500 })) ?? [];
  const row = rows.find((r) => r.conversation_id === conversationId);
  if (!row) return null;
  const supabase = await msgDb();
  const [blocked, people, msgs, canPost] = await Promise.all([
    blockedSet([conversationId]),
    rpc<{ profile_id: string; display_name: string | null; side: string; is_participant: boolean }[]>("msg_people", { p_conv: conversationId }),
    supabase
      .from("msg_messages")
      .select("id,sender_id,body,created_at,hidden_at")
      .eq("conversation_id", conversationId)
      .order("created_at", { ascending: true })
      .limit(500),
    rpc<boolean>("msg_can_post", { p_conv: conversationId }),
  ]);
  const side = (s: string | undefined): "staff" | "family" | "player" => (s === "family" || s === "player" ? s : "staff");
  const byId = new Map((people ?? []).map((p) => [p.profile_id, p]));
  const base = summary(row, blocked, acc.repliesInChannels);
  return {
    ...base,
    canPost: canPost === true && !base.blocked,
    people: (people ?? []).filter((p) => p.is_participant).map((p) => ({ name: p.display_name, side: side(p.side) })),
    messages: ((msgs.data ?? []) as { id: string; sender_id: string | null; body: string; created_at: string; hidden_at: string | null }[]).map((m) => ({
      id: m.id,
      senderName: m.sender_id ? byId.get(m.sender_id)?.display_name ?? null : null,
      side: m.sender_id === me.id ? "player" : side(m.sender_id ? byId.get(m.sender_id)?.side : undefined),
      mine: m.sender_id === me.id,
      body: m.hidden_at ? "" : m.body,
      createdAt: m.created_at,
      hidden: Boolean(m.hidden_at),
    })),
  };
}

export async function listPlayerContacts(): Promise<C.PlayerContact[]> {
  const acc = await activeAccount();
  if (!acc || !acc.messagingAllowed) return [];
  const rows = (await rpc<{ profile_id: string; display_name: string | null; kind: string }[]>("msg_contacts")) ?? [];
  // The office is one contact (a thread with the whole office), not each admin.
  const coaches = rows.filter((r) => r.kind === "coach").map((r) => ({ profileId: r.profile_id, name: r.display_name, kind: "coach" as const }));
  return [{ profileId: null, name: null, kind: "office" }, ...coaches];
}

export async function getPlayerHome(): Promise<C.PlayerHome | null> {
  const account = await activeAccount();
  if (!account) return null;
  const [week, threads, camps, catalog, requests] = await Promise.all([
    getPlayerWeek(undefined, 7),
    listPlayerThreads(),
    account.requestsAllowed ? listPlayerCamps() : Promise.resolve([]),
    account.requestsAllowed ? getPlayerTrainingCatalog() : Promise.resolve(null),
    listPlayerRequests(),
  ]);
  return {
    account,
    week: week ?? { from: localDate(account.timezone), to: localDate(account.timezone), timezone: account.timezone, items: [] },
    messages: { unread: threads.reduce((n, t) => n + t.unread, 0), threads: threads.slice(0, 5) },
    camps: camps.slice(0, 6),
    trainingSlots: (catalog?.slots ?? []).slice(0, 6),
    requests: requests.slice(0, 10),
  };
}

// ---------------------------------------------------------------------------
// Guardian side
// ---------------------------------------------------------------------------
export async function listGuardianPlayerAccounts(): Promise<C.GuardianPlayerAccount[]> {
  return mapGuardianAccounts((await rpc<J[]>("guardian_player_accounts")) ?? []);
}

export async function listPlayerDevices(athleteId: string): Promise<C.PlayerDevice[]> {
  if (!uuid.safeParse(athleteId).success) return [];
  const rows = (await rpc<J[]>("player_devices", { p_athlete: athleteId })) ?? [];
  return rows.map((r) => ({
    id: String(r.id),
    createdAt: String(r.created_at),
    lastSeenAt: typeof r.last_seen_at === "string" ? r.last_seen_at : null,
    userAgent: typeof r.user_agent === "string" ? r.user_agent : null,
  }));
}

/** The per-child "book and pay in the app" switch (guardian or admin of the club). */
export async function getGuardianSelfBooking(athleteId: string): Promise<C.GuardianSelfBookingView | null> {
  if (!uuid.safeParse(athleteId).success) return null;
  const j = await rpc<J>("guardian_self_booking_view", { p_athlete: athleteId });
  return j ? mapGuardianSelfBooking(j) : null;
}

export async function listGuardianRequests(): Promise<C.GuardianRequest[]> {
  return mapGuardianRequests((await rpc<J[]>("guardian_requests")) ?? []);
}

export async function getPlayerAccountByToken(token: string): Promise<C.PlayerAccountTokenView | null> {
  if (!token || token.length < 20 || token.length > 200) return null;
  const j = await rpc<J>("player_account_view", { p_token_hash: hashApprovalToken(token) });
  if (!j) return null;
  const status = j.status === "active" || j.status === "revoked" ? j.status : "pending";
  const method = j.method === "device" || j.method === "legacy" || j.method === "self_join" ? j.method : "email";
  const f = (j.consent_form ?? null) as J | null;
  return {
    athleteId: String(j.athlete_id),
    athleteFirstName: String(j.first_name ?? ""),
    status,
    method,
    clubName: String(j.club_name ?? ""),
    expiresAt: typeof j.expires_at === "string" ? j.expires_at : null,
    consentForm: f
      ? { id: String(f.id), key: String(f.key), title: String(f.title ?? ""), body: typeof f.body === "string" ? f.body : null, version: Number(f.version ?? 1) }
      : null,
    canApprove: j.can_approve === true,
  };
}

export async function getPlayerPortalSettings(): Promise<C.PlayerPortalSettings | null> {
  const j = await rpc<J>("player_portal_settings");
  return j ? mapSettings(j) : null;
}

export async function getQuietHoursNotice(conversationId: string): Promise<C.QuietHoursNotice> {
  if (!uuid.safeParse(conversationId).success) return { deferred: false, deliverAt: null };
  const j = await rpc<J>("msg_player_quiet_notice", { p_conv: conversationId });
  return { deferred: j?.deferred === true, deliverAt: typeof j?.deliver_at === "string" ? j.deliver_at : null };
}

/** Signed out allowed: the e-mailed revoke link's preview (null for unknown / approve tokens). */
export async function getPlayerRevokeByToken(token: string): Promise<C.PlayerRevokeTokenView | null> {
  if (!token || token.length < 20 || token.length > 200) return null;
  const j = await rpc<J>("player_account_revoke_view", { p_token_hash: hashApprovalToken(token) });
  if (!j) return null;
  const allows = (j.allows ?? {}) as J;
  const status = j.status === "active" || j.status === "revoked" ? j.status : "pending";
  return {
    clubName: String(j.club_name ?? ""),
    athleteFirstName: String(j.first_name ?? ""),
    status,
    canRevoke: j.can_revoke === true,
    expiresAt: typeof j.expires_at === "string" ? j.expires_at : null,
    allows: { schedule: allows.schedule !== false, requests: allows.requests === true, messaging: allows.messaging === true },
  };
}

/** The portal is live for the signed-in user's club (feature AND club switch). */
export async function isPlayerPortalOn(): Promise<boolean> {
  return (await getPlayerAccountState()).featureEnabled;
}
