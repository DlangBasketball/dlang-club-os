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
import { getStripeForOrg } from "@/lib/stripe";
import { CheckoutRefused, createInvoiceCheckout } from "@/lib/stripe-connect";
import { methodsForInvoice } from "@/lib/payments/settings";
import { getInvoicePaymentProfile } from "@/lib/payments/invoice-settings";
import type * as C from "./contract";
import { playerAdminDb, playerDb } from "./db";
import { deliverSelfBookedCopies } from "./jobs";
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
  adminSelfBookingSchema,
  mapGuardianSelfBooking,
  mapRequestOutcome,
  mapSettings,
  selfBookingLimitSchema,
  selfBookingSetSchema,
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

type RequestOut = C.PlayerRequestOutcome & { expiresAt: string | null };

/**
 * New request -> every guardian (the request's consent link to the address it
 * was sent to). Self-booked (109900) -> the booking copy (first name, item,
 * amount, pay link / paid, how to switch it off) is queued by the database
 * (109910 outbox) and sent here right away; the 5-minute cron retries it until
 * every guardian has it. 18+: no copy.
 */
async function afterRequest(orgId: string, r: J, token: string): Promise<void> {
  if (r.replayed === true || typeof r.consent_request_id !== "string") return;
  if (r.self_booked === true) await deliverSelfBookedCopies(20);
  else await noticeRequestCreated(orgId, r.consent_request_id, token);
}

function requestOut(r: J): RequestOut {
  return { ...mapRequestOutcome(r), expiresAt: (r.expires_at as string) ?? null };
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
  return ok(requestOut(r));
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
  return ok(requestOut(r));
}

/**
 * "Pay now" for the player's OWN self-booked item (109900). The database
 * decides (player_invoice_payable): active player, the invoice's every item
 * is one of the player's self-booked requests, open, balance due. Checkout
 * is the club's usual Stripe session (card / TWINT, issuing entity routing),
 * mode "payment": nothing is saved for later, nothing is charged without the
 * player confirming in Checkout. The receipt goes to the family's billing
 * address, never to the child.
 */
export async function payMyInvoice(invoiceId: string): Promise<C.PlayerResult<{ url: string }>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  if (!uuid.safeParse(invoiceId).success) return failWith(t, "INVALID_INPUT");
  const { data, error } = await (await playerDb()).rpc("player_invoice_payable", { p_invoice: invoiceId });
  if (error) return failRpc(t, error);
  const inv = (data ?? {}) as J;
  const orgId = typeof inv.org_id === "string" ? inv.org_id : null;
  const currency = typeof inv.currency === "string" ? inv.currency : null;
  const balance = typeof inv.balance === "number" ? inv.balance : Number(inv.balance);
  // Defence in depth: the invoice must be in the caller's own club.
  if (!orgId || orgId !== me.orgId || !currency || !(balance > 0)) return failWith(t, "NOT_PAYABLE");
  if (!(await getStripeForOrg(orgId))) return failWith(t, "PAYMENT_UNAVAILABLE");
  const profile = await getInvoicePaymentProfile(orgId, invoiceId);
  if (profile.offlineReason || !profile.stripeReady) return failWith(t, "PAYMENT_UNAVAILABLE");
  const methods = methodsForInvoice(profile, currency).filter((m) => m.via === "stripe");
  if (!methods.length) return failWith(t, "PAYMENT_UNAVAILABLE");
  try {
    const url = await createInvoiceCheckout({
      profile,
      invoiceId,
      invoiceNumber: String(inv.number ?? ""),
      currency,
      amount: balance,
      methods,
      customerEmail: typeof inv.receipt_email === "string" ? inv.receipt_email : null,
      returnPath: "/player/book",
    });
    return ok({ url });
  } catch (err) {
    if (err instanceof CheckoutRefused) return failWith(t, err.code === "NOTHING_DUE" ? "NOTHING_DUE" : "NOT_PAYABLE", err.code);
    logError("player.payMyInvoice", err);
    return failWith(t, "PAYMENT_UNAVAILABLE");
  }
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
// Self-booking switch and monthly limit (guardian), assisted form (admin)
// ---------------------------------------------------------------------------
function revalidateSelfBooking(athleteId: string): void {
  revalidatePath(`/parent/children/${athleteId}/player`);
  revalidatePath(`/admin/athletes/${athleteId}`);
  revalidatePlayer();
}

/** "Allow <first name> to book and pay in the app" (any guardian; "most protective wins" in SQL). */
export async function setSelfBooking(input: { athleteId: string; allowed: boolean }): Promise<C.PlayerResult<C.GuardianSelfBookingView>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = selfBookingSetSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const { data, error } = await (await playerDb()).rpc("guardian_self_booking_set", { p_athlete: p.data.athleteId, p_allowed: p.data.allowed });
  if (error) return failRpc(t, error);
  revalidateSelfBooking(p.data.athleteId);
  return ok(mapGuardianSelfBooking((data ?? {}) as J));
}

/** Optional monthly limit (record currency); null removes it. Another guardian's limit can only be lowered. */
export async function setSelfBookingLimit(input: { athleteId: string; limit: number | null }): Promise<C.PlayerResult<C.GuardianSelfBookingView>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  const p = selfBookingLimitSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const { data, error } = await (await playerDb()).rpc("guardian_self_booking_limit", { p_athlete: p.data.athleteId, p_limit: p.data.limit });
  if (error) return failRpc(t, error);
  revalidateSelfBooking(p.data.athleteId);
  return ok(mapGuardianSelfBooking((data ?? {}) as J));
}

/** Admin, on a guardian's confirmation (assisted form): who, how, when, ticked. */
export async function adminSetSelfBooking(input: {
  athleteId: string; guardianProfileId: string; allowed: boolean;
  channel: "in_person" | "phone" | "email" | "paper_form"; confirmedOn: string; confirmed: boolean;
}): Promise<C.PlayerResult<C.GuardianSelfBookingView>> {
  const { me, t } = await playerSession();
  if (!me) return failWith(t, "NOT_AUTHENTICATED");
  if (input?.confirmed !== true) return failWith(t, "CONSENT_REQUIRED");
  const p = adminSelfBookingSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const { data, error } = await (await playerDb()).rpc("player_self_booking_admin_set", {
    p_athlete: p.data.athleteId, p_guardian: p.data.guardianProfileId, p_allowed: p.data.allowed,
    p_channel: p.data.channel, p_confirmed_on: p.data.confirmedOn, p_confirmed: true,
  });
  if (error) return failRpc(t, error);
  revalidateSelfBooking(p.data.athleteId);
  return ok(mapGuardianSelfBooking((data ?? {}) as J));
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
    return failWith(t, field === "quietStart" || field === "quietEnd" ? "INVALID_QUIET_HOURS" : field === "retentionMonths" ? "RETENTION_TOO_SHORT" : field === "selfBookingMinAge" ? "SELF_BOOKING_AGE_BELOW_FLOOR" : "INVALID_INPUT");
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
      self_booking_enabled: s.selfBookingEnabled,
      self_booking_min_age: s.selfBookingMinAge,
    },
  });
  if (error) return failRpc(t, error);
  await writeAudit(me, "player.settings.save", "app_settings", me.orgId);
  revalidatePath("/admin/settings", "layout");
  return ok(mapSettings((data ?? {}) as J));
}
