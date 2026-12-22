"use server";

import { after } from "next/server";
import { revalidatePath } from "next/cache";
import { logError } from "@/lib/log";
import { writeAudit } from "@/lib/people/server";
import { msgDb } from "@/lib/messaging/db";
import { notifyNewMessage } from "@/lib/messaging/notify";
import { newConsentToken } from "@/lib/public-entry/token";
import { INVITE_PATH_PREFIX } from "@/lib/auth/auth-paths";
import { allowAuthAttempt } from "@/lib/auth/throttle";
import { dispatchNotification } from "@/lib/notifications/dispatch";
import type * as C from "./contract";
import { playerAdminDb, playerDb } from "./db";
import {
  createManagedLogin,
  currentDeviceHash,
  deleteManagedLogin,
  failRpc,
  failWith,
  hashApprovalToken,
  loginEmail,
  noticeAccountApproved,
  noticeAccountRevoked,
  noticeRequestCreated,
  noticeRequestDecided,
  playerSession,
  signInDevice,
} from "./server";
import {
  approveRequestSchema,
  approveSchema,
  blockSchema,
  createPairingSchema,
  declineNoteSchema,
  hashPairingCode,
  invitePlayerSchema,
  mapSettings,
  newPairingCode,
  normalizePairingCode,
  reportSchema,
  requestCampSchema,
  requestTrainingSchema,
  revokeSchema,
  rsvpSchema,
  sendMessageSchema,
  settingsSchema,
  startDirectSchema,
  uuid,
} from "./validation";

/**
 * Player portal server actions (contract: ./contract.ts PlayerActionsApi).
 * Every action: session user -> zod -> one SQL function that re-checks the
 * caller, the club (current_org_id()) and the account status. No org id,
 * role or athlete id from the client is trusted: the player's athlete is
 * resolved in SQL (current_player_athlete_id()).
 */

type J = Record<string, unknown>;
const ok = <T>(data: T, message?: string): C.PlayerResult<T> => ({ ok: true, data, message });

function statusOf(data: unknown): C.PlayerAccountStatus {
  const s = (data as J | null)?.status;
  return s === "active" || s === "revoked" ? s : "pending";
}

function revalidatePlayer(): void {
  revalidatePath("/player", "layout");
}
function revalidateGuardian(): void {
  revalidatePath("/parent", "layout");
}

// ---------------------------------------------------------------------------
// Player
// ---------------------------------------------------------------------------
export async function setPlayerRsvp(input: { eventId: string; status: C.PlayerRsvp; note?: string | null }): Promise<C.PlayerResult> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = rsvpSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const db = await playerDb();
  const { data: st, error: sErr } = await db.rpc("player_account_state");
  const s = (st ?? {}) as J;
  if (sErr || s.status !== "active" || typeof s.athlete_id !== "string") return failWith(t, "NOT_ACTIVE");
  // set_event_rsvp checks the athlete is the caller's own (player) and on the event's roster.
  const { error } = await db.rpc("set_event_rsvp", { p_event: p.data.eventId, p_athlete: s.athlete_id, p_status: p.data.status, p_note: p.data.note ?? null });
  if (error) return failRpc(t, error);
  revalidatePlayer();
  return ok(undefined);
}

type RequestOut = { consentRequestId: string; itemId: string; expiresAt: string | null };

/** New request -> every guardian (the request's consent link to the address it was sent to). */
async function afterRequest(orgId: string, r: J, token: string): Promise<void> {
  if (r.replayed === true || typeof r.consent_request_id !== "string") return;
  await noticeRequestCreated(orgId, r.consent_request_id, token);
}

export async function requestCamp(input: C.RequestCampInput): Promise<C.PlayerResult<RequestOut>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = requestCampSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const { token, hash } = newConsentToken();
  const db = await playerDb();
  const { data, error } = await db.rpc("player_request_camp", {
    p_payload: {
      program_id: p.data.programId,
      edition_id: p.data.editionId,
      age_group_id: p.data.ageGroupId,
      price_option_id: p.data.priceOptionId,
      days: p.data.days ?? null,
      token_hash: hash,
    },
    p_request_id: p.data.requestId,
  });
  if (error) return failRpc(t, error);
  const r = (data ?? {}) as J;
  after(() => afterRequest(me.orgId, r, token));
  revalidatePlayer();
  return ok({ consentRequestId: String(r.consent_request_id), itemId: String(r.item_id), expiresAt: (r.expires_at as string) ?? null });
}

export async function requestTraining(input: C.RequestTrainingInput): Promise<C.PlayerResult<RequestOut>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = requestTrainingSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const { token, hash } = newConsentToken();
  const db = await playerDb();
  const { data, error } = await db.rpc("player_request_training", {
    p_payload: {
      service_id: p.data.serviceId,
      coach_id: p.data.coachId ?? null,
      session_id: p.data.sessionId ?? null,
      starts_at: p.data.startsAt ?? null,
      notes: p.data.notes ?? null,
      token_hash: hash,
    },
    p_request_id: p.data.requestId,
  });
  if (error) return failRpc(t, error);
  const r = (data ?? {}) as J;
  after(() => afterRequest(me.orgId, r, token));
  revalidatePlayer();
  return ok({ consentRequestId: String(r.consent_request_id), itemId: String(r.item_id), expiresAt: (r.expires_at as string) ?? null });
}

export async function cancelPlayerRequest(consentRequestId: string): Promise<C.PlayerResult> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  if (!uuid.safeParse(consentRequestId).success) return failWith(t, "INVALID_INPUT");
  const { error } = await (await playerDb()).rpc("player_request_cancel", { p_request: consentRequestId });
  if (error) return failRpc(t, error);
  revalidatePlayer();
  return ok(undefined);
}

// ---------------------------------------------------------------------------
// Messages
// ---------------------------------------------------------------------------
export async function startPlayerDirect(input: C.StartPlayerDirectInput): Promise<C.PlayerResult<{ conversationId: string }>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = startDirectSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  // msg_start_direct dispatches to the player rules (guardians added for minors).
  const { data, error } = await (await playerDb()).rpc("msg_start_direct", { p_target: p.data.targetId, p_body: p.data.body });
  if (error || typeof data !== "string") return failRpc(t, error);
  await writeAudit(me, "message.player.start", "msg_conversations", data);
  after(() => notifyNewMessage({ orgId: me.orgId, conversationId: data, senderId: me.id, body: p.data.body }));
  revalidatePlayer();
  return ok({ conversationId: data });
}

export async function sendPlayerMessage(input: C.SendPlayerMessageInput): Promise<C.PlayerResult<{ messageId: string }>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = sendMessageSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const supabase = await msgDb();
  const { data: canPost } = await (await playerDb()).rpc("msg_can_post", { p_conv: p.data.conversationId });
  if (canPost !== true) return failWith(t, "NOT_ALLOWED");
  // org_id = the session's club; RLS (msg_can_post + msg_same_org_guard) re-checks it.
  const { data, error } = await supabase
    .from("msg_messages")
    .insert({ org_id: me.orgId, conversation_id: p.data.conversationId, sender_id: me.id, body: p.data.body })
    .select("id")
    .single();
  if (error || !data) return failRpc(t, error);
  await writeAudit(me, "message.send", "msg_messages", data.id, { conversation_id: p.data.conversationId, player: true });
  after(() => notifyNewMessage({ orgId: me.orgId, conversationId: p.data.conversationId, senderId: me.id, body: p.data.body }));
  revalidatePlayer();
  return ok({ messageId: data.id });
}

export async function markPlayerThreadRead(conversationId: string): Promise<C.PlayerResult> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  if (!uuid.safeParse(conversationId).success) return failWith(t, "INVALID_INPUT");
  const { error } = await (await playerDb()).rpc("msg_mark_read", { p_conv: conversationId });
  if (error) return failRpc(t, error);
  return ok(undefined);
}

export async function blockThread(input: C.BlockThreadInput): Promise<C.PlayerResult> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = blockSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  // msg_block: the player or a guardian blocks; only they or an admin lift it (audited in SQL).
  const { error } = await (await playerDb()).rpc("msg_block", { p_conv: p.data.conversationId, p_blocked: p.data.blocked });
  if (error) return failRpc(t, error);
  revalidatePlayer();
  revalidateGuardian();
  return ok(undefined);
}

export async function reportPlayerMessage(input: C.ReportMessageInput): Promise<C.PlayerResult> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = reportSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const supabase = await msgDb();
  const { data: msg } = await supabase.from("msg_messages").select("id,conversation_id").eq("id", p.data.messageId).maybeSingle();
  if (!msg) return failWith(t, "NOT_FOUND");
  const { error } = await supabase.from("msg_reports").insert({
    org_id: me.orgId,
    conversation_id: msg.conversation_id,
    message_id: msg.id,
    reporter_id: me.id,
    reason: p.data.reason,
  });
  if (error) return failRpc(t, error);
  await writeAudit(me, "message.report", "msg_messages", msg.id, { player: true });
  return ok(undefined);
}

// ---------------------------------------------------------------------------
// Pairing (device) — the player side is signed OUT: the code decides the club.
// ---------------------------------------------------------------------------
export async function redeemPairingCode(input: C.RedeemPairingInput): Promise<C.PlayerResult<C.RedeemPairingResult>> {
  const { me, t } = await playerSession();
  const code = normalizePairingCode(String(input?.code ?? ""));
  if (!code) return failWith(t, "CODE_INVALID");
  const device = await currentDeviceHash();
  // Per IP (and per device) on top of the database's device lock.
  if (!(await allowAuthAttempt("pairing", device))) return failWith(t, "CODE_LOCKED");
  const admin = playerAdminDb();
  const codeHash = hashPairingCode(code);
  const { data: peek, error: pErr } = await admin.rpc("player_pair_peek", { p_code_hash: codeHash, p_device_hash: device });
  if (pErr) return failRpc(t, pErr);
  const pk = (peek ?? {}) as J;
  if (typeof pk.error === "string") return failRpc(t, pk.error);
  const orgId = String(pk.org_id);
  // A signed-in guardian / staff member must never become the player.
  if (me) return failWith(t, "PLAYER_IS_GUARDIAN");
  let profileId = typeof pk.reuse_profile_id === "string" ? pk.reuse_profile_id : null;
  let created = false;
  if (!profileId) {
    const login = await createManagedLogin(orgId, `${pk.first_name ?? ""} ${pk.last_initial ?? ""}`.trim());
    if (!login) return failWith(t, "UNKNOWN");
    profileId = login.id;
    created = true;
  }
  const { data: red, error: rErr } = await admin.rpc("player_pair_redeem", { p_code_hash: codeHash, p_profile: profileId, p_device_hash: device });
  if (rErr) {
    if (created) await deleteManagedLogin(profileId);
    return failRpc(t, rErr);
  }
  const email = await loginEmail(profileId);
  if (!email || !(await signInDevice(email))) return failWith(t, "UNKNOWN");
  const r = (red ?? {}) as J;
  // The guardians' "now has a login" notice (with their revoke links) is sent
  // by notifyNewAccounts (messaging cron, every 5 minutes): one path for all links.
  return ok({ athleteId: String(r.athlete_id), redirectTo: "/player" });
}

// ---------------------------------------------------------------------------
// Guardian
// ---------------------------------------------------------------------------
export async function createPairingCode(input: C.CreatePairingInput): Promise<C.PlayerResult<C.PairingCode>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = createPairingSchema.safeParse(input);
  if (!p.success) return failWith(t, p.error.issues.some((i) => i.path[0] === "acceptConsent") ? "CONSENT_REQUIRED" : "INVALID_INPUT");
  const code = newPairingCode();
  const { data, error } = await (await playerDb()).rpc("player_pair_create", { p_athlete: p.data.athleteId, p_code_hash: hashPairingCode(code) });
  if (error) return failRpc(t, error);
  const r = (data ?? {}) as J;
  return ok({ code, expiresAt: String(r.expires_at), consentVersion: typeof r.consent_version === "number" ? r.consent_version : null });
}

export async function invitePlayerByEmail(input: C.InvitePlayerInput): Promise<C.PlayerResult> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = invitePlayerSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const { token, hash } = newConsentToken();
  const { data, error } = await (await playerDb()).rpc("player_invite_create", { p_athlete: p.data.athleteId, p_email: p.data.email, p_token_hash: hash });
  if (error) return failRpc(t, error);
  const r = (data ?? {}) as J;
  const expiresAt = typeof r.expires_at === "string" ? r.expires_at : null;
  after(async () => {
    try {
      const res = await dispatchNotification({
        orgId: me.orgId,
        type: "staff_invitation",
        recipientProfileId: null,
        toEmail: p.data.email,
        vars: { role: "player", is_test: false, booker_name: me.fullName ?? "", expires_at: expiresAt ?? undefined, portal_path: `${INVITE_PATH_PREFIX}${token}` },
      });
      if (!res.emailOk) logError("player.invite.email", "not sent");
    } catch (e) {
      logError("player.invite", e);
    }
  });
  revalidateGuardian();
  return ok(undefined);
}

export async function approvePlayerAccount(input: C.ApproveAccountInput): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = approveSchema.safeParse(input);
  if (!p.success) return failWith(t, "CONSENT_REQUIRED");
  const { data, error } = await (await playerDb()).rpc("player_account_approve", { p_athlete: p.data.athleteId });
  if (error) return failRpc(t, error);
  if ((data as J | null)?.replayed !== true) after(() => noticeAccountApproved(me.orgId, p.data.athleteId, me.id));
  revalidateGuardian();
  return ok({ status: statusOf(data) });
}

export async function approvePlayerAccountByToken(input: { token: string; acceptConsent: true }): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus; athleteId: string }>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  if (input?.acceptConsent !== true) return failWith(t, "CONSENT_REQUIRED");
  const token = String(input?.token ?? "");
  if (token.length < 20 || token.length > 200) return failWith(t, "NOT_FOUND");
  const { data, error } = await (await playerDb()).rpc("player_account_approve_token", { p_token_hash: hashApprovalToken(token) });
  if (error) return failRpc(t, error);
  const athleteId = String((data as J | null)?.athlete_id ?? "");
  const orgId = String((data as J | null)?.org_id ?? me.orgId);
  if ((data as J | null)?.replayed !== true && athleteId) after(() => noticeAccountApproved(orgId, athleteId, me.id));
  revalidateGuardian();
  return ok({ status: statusOf(data), athleteId });
}

export async function revokePlayerAccount(input: C.RevokeAccountInput): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = revokeSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  // The database blocks every read at once and deletes the device sessions.
  const { data, error } = await (await playerDb()).rpc("player_account_revoke", { p_athlete: p.data.athleteId, p_reason: p.data.reason ?? null });
  if (error) return failRpc(t, error);
  if ((data as J | null)?.replayed !== true) after(() => noticeAccountRevoked(me.orgId, p.data.athleteId, me.id));
  revalidateGuardian();
  return ok({ status: statusOf(data) });
}

/**
 * The e-mailed one-time revoke link: works SIGNED OUT (the safe direction).
 * The token decides the club and the child; it is hashed, single use,
 * 14 days, and bound to the login it was sent for.
 */
export async function revokePlayerAccountByToken(token: string): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  const { t } = await playerSession();
  const raw = String(token ?? "");
  if (raw.length < 20 || raw.length > 200) return failWith(t, "NOT_FOUND");
  const { data, error } = await (await playerDb()).rpc("player_account_revoke_token", { p_token_hash: hashApprovalToken(raw) });
  if (error) return failRpc(t, error);
  const r = (data ?? {}) as J;
  if (r.replayed !== true && typeof r.org_id === "string" && typeof r.athlete_id === "string") {
    const orgId = r.org_id;
    const athleteId = r.athlete_id;
    const by = typeof r.revoked_by === "string" ? r.revoked_by : null;
    after(() => noticeAccountRevoked(orgId, athleteId, by));
  }
  revalidateGuardian();
  return ok({ status: statusOf(data) });
}

export async function signOutPlayerDevices(athleteId: string): Promise<C.PlayerResult> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  if (!uuid.safeParse(athleteId).success) return failWith(t, "INVALID_INPUT");
  const { error } = await (await playerDb()).rpc("player_sign_out_sessions", { p_athlete: athleteId });
  if (error) return failRpc(t, error);
  revalidateGuardian();
  return ok(undefined);
}

export async function approveRequest(input: C.ApproveRequestInput): Promise<C.PlayerResult<C.ApproveRequestResult>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = approveRequestSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const { data, error } = await (await playerDb()).rpc("guardian_consent_accept_in_app", {
    p_request: p.data.consentRequestId,
    p_payload: { accepted_keys: p.data.acceptedKeys },
  });
  if (error) return failRpc(t, error);
  const r = (data ?? {}) as J;
  const invoiceIds = Array.isArray(r.invoice_ids) ? (r.invoice_ids as unknown[]).map(String) : [];
  after(() => noticeRequestDecided(me.orgId, p.data.consentRequestId, "approved"));
  revalidateGuardian();
  revalidatePlayer();
  return ok({ status: "accepted", invoiceIds, payPath: invoiceIds.length === 1 ? `/parent/invoices/${invoiceIds[0]}` : invoiceIds.length ? "/parent/invoices" : null });
}

export async function declineRequest(consentRequestId: string, note?: string | null): Promise<C.PlayerResult> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  if (!uuid.safeParse(consentRequestId).success) return failWith(t, "INVALID_INPUT");
  const n = declineNoteSchema.safeParse(note ?? null);
  if (!n.success) return failWith(t, "INVALID_INPUT");
  const { data, error } = await (await playerDb()).rpc("guardian_consent_decline_in_app", { p_request: consentRequestId, p_note: n.data });
  if (error) return failRpc(t, error);
  if ((data as J | null)?.replayed !== true) after(() => noticeRequestDecided(me.orgId, consentRequestId, "declined"));
  revalidateGuardian();
  revalidatePlayer();
  return ok(undefined);
}

// ---------------------------------------------------------------------------
// Admin
// ---------------------------------------------------------------------------
export async function updatePlayerPortalSettings(input: C.PlayerPortalSettingsInput): Promise<C.PlayerResult<C.PlayerPortalSettings>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = settingsSchema.safeParse(input);
  if (!p.success) {
    const field = p.error.issues[0]?.path[0];
    return failWith(t, field === "quietStart" || field === "quietEnd" ? "INVALID_QUIET_HOURS" : field === "retentionMonths" ? "RETENTION_TOO_SHORT" : "INVALID_INPUT");
  }
  const s = p.data;
  const { data, error } = await (await playerDb()).rpc("player_portal_settings_save", {
    p: {
      portal_enabled: s.portalEnabled,
      approval_age: s.approvalAge,
      requests_enabled: s.requestsEnabled,
      messaging_enabled: s.messagingEnabled,
      replies_in_channels: s.repliesInChannels,
      quiet_start: s.quietStart,
      quiet_end: s.quietEnd,
      retention_months: s.retentionMonths,
    },
  });
  if (error) return failRpc(t, error);
  await writeAudit(me, "player.settings.save", "app_settings", me.orgId);
  revalidatePath("/admin/settings", "layout");
  return ok(mapSettings((data ?? {}) as J));
}
