import "server-only";
import { randomBytes, randomUUID } from "node:crypto";
import { cookies, headers } from "next/headers";
import { getSessionUser, type SessionUser } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";
import type { Translator } from "@/lib/i18n/translator";
import { logError } from "@/lib/log";
import { env } from "@/lib/env";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";
import { hashConsentToken, newConsentToken } from "@/lib/public-entry/token";
import {
  notifyPlayerAccountApproval,
  notifyPlayerAccountAssisted,
  notifyPlayerAccountNotice,
  notifyPlayerAccountRevoked,
  notifyPlayerRequestDecided,
  notifyPlayerRequestReceived,
  notifyPlayerSelfBooked,
  type GuardianRecipient,
} from "@/lib/notifications/player-access";
import { formatDateRange, formatDateTime } from "@/lib/format";
import { intlLocaleFor } from "@/lib/i18n/config";
import { clientIpFrom } from "@/lib/messaging/rate-limit";
import { playerAdminDb, type RpcError } from "./db";
import { playerErrorCode, type PlayerPortalErrorCode, type PlayerResult } from "./contract";
import { assistedNoticeComplete, copyComplete } from "./notice";
import { deviceHash, isManagedEmail, managedEmail } from "./validation";

/**
 * Player portal server helpers: session, error mapping, the managed device
 * login (service role, server only, org-filtered by the RPCs) and the
 * guardian notices. The org is always the signed-in user's (or, for pairing,
 * the org the code belongs to — resolved in SQL).
 */

export type Me = SessionUser & { orgId: string };

export async function playerSession(): Promise<{ me: Me | null; t: Translator }> {
  const [me, t] = await Promise.all([getSessionUser(), getTranslations()]);
  if (!me?.orgId) return { me: null, t };
  return { me: me as Me, t };
}

export function failWith<T = undefined>(t: Translator, code: PlayerPortalErrorCode, raw?: unknown): PlayerResult<T> {
  if (raw && code === "UNKNOWN") logError("playerPortal", raw);
  return { ok: false, code, error: t.dynamic(`playerPortal.errors.${code}`, undefined, t("playerPortal.errors.UNKNOWN")) };
}

/** Map an RPC error (Postgres message carries the code) to a translated result. */
export function failRpc<T = undefined>(t: Translator, error: RpcError | string | null | undefined): PlayerResult<T> {
  const msg = typeof error === "string" ? error : error?.message ?? "";
  const code = /permission denied/i.test(msg) ? "NOT_AUTHORIZED" : playerErrorCode(msg);
  return failWith<T>(t, code, msg);
}

// ---------------------------------------------------------------------------
// Pairing: device key + managed login + one-time session on this device
// ---------------------------------------------------------------------------
const DEVICE_COOKIE = "pp_dev";

/** HMAC of this device's key (a random httpOnly cookie, else the client IP). */
export async function currentDeviceHash(): Promise<string> {
  const jar = await cookies();
  let key = jar.get(DEVICE_COOKIE)?.value;
  if (!key || !/^[A-Za-z0-9_-]{22,64}$/.test(key)) {
    key = randomBytes(18).toString("base64url");
    try {
      jar.set(DEVICE_COOKIE, key, { httpOnly: true, sameSite: "lax", secure: process.env.NODE_ENV === "production", maxAge: 60 * 60 * 24 * 365, path: "/" });
    } catch {
      // Read-only cookie store (RSC): fall back to the IP for this request.
      const h = await headers();
      key = `ip:${clientIpFrom((n) => h.get(n), { onVercel: Boolean(process.env.VERCEL) }) ?? "unknown"}`;
    }
  }
  return deviceHash(env.contactFormSecret() ?? "player-pair-device", key);
}

/**
 * Create a managed auth user for a device pairing: no deliverable e-mail
 * (RFC 2606 `.invalid`), random password nobody knows, flagged
 * app_metadata.managed_by_guardian. Returns the new user id.
 */
export async function createManagedLogin(orgId: string, displayName: string): Promise<{ id: string; email: string } | null> {
  const admin = createAdminClient();
  const email = managedEmail(randomUUID());
  const { data, error } = await admin.auth.admin.createUser({
    email,
    email_confirm: true,
    password: randomBytes(32).toString("base64url"),
    app_metadata: { managed_by_guardian: true, player_org_id: orgId },
    user_metadata: { full_name: displayName.slice(0, 120) },
  });
  if (error || !data.user) {
    logError("playerPortal.managedLogin", error);
    return null;
  }
  return { id: data.user.id, email };
}

export async function deleteManagedLogin(userId: string): Promise<void> {
  try {
    await createAdminClient().auth.admin.deleteUser(userId);
  } catch (e) {
    logError("playerPortal.deleteManagedLogin", e);
  }
}

/** E-mail of a login (service role). */
export async function loginEmail(userId: string): Promise<string | null> {
  const { data } = await createAdminClient().auth.admin.getUserById(userId);
  return data.user?.email ?? null;
}

/**
 * Sign THIS device in as the managed login: a one-time magic-link token is
 * generated server-side (never e-mailed: the address is not deliverable) and
 * verified at once with the cookie-bound client, which sets the session.
 */
export async function signInDevice(email: string): Promise<boolean> {
  const admin = createAdminClient();
  const { data, error } = await admin.auth.admin.generateLink({ type: "magiclink", email });
  const tokenHash = data?.properties?.hashed_token;
  if (error || !tokenHash) {
    logError("playerPortal.generateLink", error);
    return false;
  }
  const supabase = await createClient();
  const { error: vErr } = await supabase.auth.verifyOtp({ type: "magiclink", token_hash: tokenHash });
  if (vErr) {
    logError("playerPortal.verifyOtp", vErr);
    return false;
  }
  return true;
}

// ---------------------------------------------------------------------------
// Guardian / player notices (senders: src/lib/notifications/player-access.ts).
// One raw link token per recipient, only its hash is stored. Called after the
// database decided; a failure is logged, never thrown.
// ---------------------------------------------------------------------------
type RecipientRow = { profile_id: string | null; email: string | null; locale: string | null; first_name: string | null };

async function guardianRows(orgId: string, athleteId: string): Promise<RecipientRow[]> {
  const { data, error } = await playerAdminDb().rpc("player_guardian_recipients", { p_org: orgId, p_athlete: athleteId });
  if (error) {
    logError("playerPortal.recipients", error);
    return [];
  }
  return dedupeRecipients((data ?? []) as RecipientRow[]);
}

/** One row per guardian (profile or address); undeliverable `.invalid` addresses dropped. */
function dedupeRecipients(rows: RecipientRow[]): RecipientRow[] {
  const seen = new Set<string>();
  return rows.filter((r) => {
    const email = r.email && !r.email.toLowerCase().endsWith(".invalid") ? r.email.toLowerCase() : null;
    const key = r.profile_id ?? email ?? "";
    if (!key || seen.has(key) || (email && seen.has(email))) return false;
    seen.add(key);
    if (email) seen.add(email);
    r.email = email;
    return true;
  });
}

/** Recipients of an account notice, each with its own one-time token of `kind` (none when null). */
async function accountRecipients(
  orgId: string,
  athleteId: string,
  kind: "approve" | "revoke" | null,
  exclude?: string | null,
): Promise<{ childFirstName: string; recipients: GuardianRecipient[]; expiresAt: string | null }> {
  const rows = (await guardianRows(orgId, athleteId)).filter((r) => !exclude || r.profile_id !== exclude);
  const recipients: GuardianRecipient[] = [];
  let expiresAt: string | null = null;
  for (const r of rows) {
    let token: string | null = null;
    if (kind) {
      const t = newConsentToken();
      const { data, error } = await playerAdminDb().rpc("player_account_issue_token", {
        p_athlete: athleteId, p_org: orgId, p_kind: kind, p_token_hash: t.hash, p_recipient: r.profile_id,
      });
      if (error) logError("playerPortal.token", error);
      else {
        token = t.token;
        expiresAt = ((data ?? {}) as { expires_at?: string }).expires_at ?? expiresAt;
      }
    }
    recipients.push({ profileId: r.profile_id, email: r.email, token, hasAccount: Boolean(r.profile_id) });
  }
  return { childFirstName: rows[0]?.first_name ?? "", recipients, expiresAt };
}

/** New login: approval request (pending) or "now has a login" with revoke link (active). */
export async function noticeAccountCreated(orgId: string, athleteId: string, status: "pending" | "active"): Promise<number> {
  try {
    if (status === "pending") {
      const a = await accountRecipients(orgId, athleteId, "approve");
      return (await notifyPlayerAccountApproval({ orgId, athleteId, childFirstName: a.childFirstName, expiresAt: a.expiresAt, recipients: a.recipients })).length;
    }
    const a = await accountRecipients(orgId, athleteId, "revoke");
    return (await notifyPlayerAccountNotice({ orgId, athleteId, childFirstName: a.childFirstName, recipients: a.recipients })).length;
  } catch (e) {
    logError("playerPortal.notice.created", e);
    return 0;
  }
}

/** After an approval: the other guardians get the "now has a login" notice with their own revoke link. */
export async function noticeAccountApproved(orgId: string, athleteId: string, approver: string): Promise<void> {
  try {
    const a = await accountRecipients(orgId, athleteId, "revoke", approver);
    await notifyPlayerAccountNotice({ orgId, athleteId, childFirstName: a.childFirstName, recipients: a.recipients });
  } catch (e) {
    logError("playerPortal.notice.approved", e);
  }
}

/**
 * After an admin-assisted approval: EVERY guardian (the confirming one too)
 * gets the safeguard notice with their own one-click pause (revoke) link.
 *
 * All or nothing (security review round 2, S1): the recipients are read and
 * every pause token is issued BEFORE anything is sent; a failure there sends
 * nothing (the notice is never sent without its pause link). Returns true only
 * when every recipient got it: an e-mail that went out, or the in-app notice
 * for a guardian without a deliverable address. The caller marks the outbox
 * row sent only then; otherwise the row is retried.
 */
export async function noticeAccountAssisted(
  orgId: string, athleteId: string, confirmedBy: string, channel: "in_person" | "phone" | "email" | "paper_form",
): Promise<boolean> {
  try {
    const { data, error } = await playerAdminDb().rpc("player_guardian_recipients", { p_org: orgId, p_athlete: athleteId });
    if (error) {
      logError("playerPortal.notice.assisted.recipients", error);
      return false;
    }
    const rows = dedupeRecipients((data ?? []) as RecipientRow[]);
    // Nobody to tell (no guardian with a login or address): nothing to retry.
    if (rows.length === 0) return true;
    const recipients: GuardianRecipient[] = [];
    for (const r of rows) {
      const t = newConsentToken();
      const { error: tErr } = await playerAdminDb().rpc("player_account_issue_token", {
        p_athlete: athleteId, p_org: orgId, p_kind: "revoke", p_token_hash: t.hash, p_recipient: r.profile_id,
      });
      if (tErr) {
        logError("playerPortal.notice.assisted.token", tErr);
        return false;
      }
      recipients.push({ profileId: r.profile_id, email: r.email, token: t.token, hasAccount: Boolean(r.profile_id) });
    }
    const results = await notifyPlayerAccountAssisted({ orgId, athleteId, childFirstName: rows[0]?.first_name ?? "", confirmedBy, channel, recipients });
    return assistedNoticeComplete(recipients, results);
  } catch (e) {
    logError("playerPortal.notice.assisted", e);
    return false;
  }
}

/** After a revoke: the OTHER guardians (the revoking one saw it on screen). */
export async function noticeAccountRevoked(orgId: string, athleteId: string, revokedBy: string | null): Promise<void> {
  try {
    const a = await accountRecipients(orgId, athleteId, null, revokedBy);
    await notifyPlayerAccountRevoked({ orgId, athleteId, childFirstName: a.childFirstName, recipients: a.recipients });
  } catch (e) {
    logError("playerPortal.notice.revoked", e);
  }
}

type RequestRow = {
  id: string; org_id: string; athlete_id: string; booker_profile_id: string | null; guardian_email: string | null;
  expires_at: string | null; registration_ids: string[] | null; booking_ids: string[] | null; decline_note?: string | null;
};
type Q = { select: (c: string) => Q; eq: (c: string, v: string) => Q; maybeSingle: () => Promise<{ data: unknown }> };
type AnyDb = { from: (t: string) => Q };

/** Activity name + club-formatted dates of a player request (service role, org-filtered). */
async function requestFacts(orgId: string, requestId: string): Promise<{ r: RequestRow; kind: "camp" | "training"; activity: string; when: string | null } | null> {
  const db = createAdminClient() as unknown as AnyDb;
  const { data: r } = await db.from("guardian_consent_requests")
    .select("id,org_id,athlete_id,booker_profile_id,guardian_email,expires_at,registration_ids,booking_ids,decline_note")
    .eq("id", requestId).eq("org_id", orgId).maybeSingle();
  if (!r) return null;
  const req = r as RequestRow;
  const { data: org } = await db.from("organizations").select("default_locale,country,timezone").eq("id", orgId).maybeSingle();
  const o = (org ?? {}) as { default_locale?: string | null; country?: string | null; timezone?: string | null };
  const fmt = { locale: intlLocaleFor(o.default_locale ?? "en", o.country), timeZone: o.timezone ?? undefined };
  if (req.registration_ids?.length) {
    const { data: g } = await db.from("registrations").select("program_id,camp_edition_id").eq("id", req.registration_ids[0]).eq("org_id", orgId).maybeSingle();
    const reg = (g ?? {}) as { program_id?: string; camp_edition_id?: string | null };
    const [{ data: p }, { data: e }] = await Promise.all([
      db.from("programs").select("name").eq("id", reg.program_id ?? "").eq("org_id", orgId).maybeSingle(),
      reg.camp_edition_id ? db.from("camp_editions").select("name,starts_on,ends_on").eq("id", reg.camp_edition_id).eq("org_id", orgId).maybeSingle() : Promise.resolve({ data: null }),
    ]);
    const ed = e as { name?: string | null; starts_on?: string; ends_on?: string } | null;
    const activity = [(p as { name?: string } | null)?.name, ed?.name].filter(Boolean).join(" — ");
    const when = ed?.starts_on && ed?.ends_on ? formatDateRange(`${ed.starts_on}T12:00:00Z`, `${ed.ends_on}T12:00:00Z`, fmt) : null;
    return { r: req, kind: "camp", activity, when };
  }
  if (req.booking_ids?.length) {
    const { data: b } = await db.from("training_bookings").select("service_id,slot_start").eq("id", req.booking_ids[0]).eq("org_id", orgId).maybeSingle();
    const bk = (b ?? {}) as { service_id?: string; slot_start?: string };
    const { data: sv } = await db.from("training_services").select("name").eq("id", bk.service_id ?? "").eq("org_id", orgId).maybeSingle();
    return { r: req, kind: "training", activity: (sv as { name?: string } | null)?.name ?? "", when: bk.slot_start ? formatDateTime(bk.slot_start, fmt) : null };
  }
  return { r: req, kind: "camp", activity: "", when: null };
}

/**
 * A player's request, to every guardian. The request's own consent token
 * (hash on the request) goes only to the address the request was sent to;
 * the other guardians open it in the app (/parent/requests).
 */
export async function noticeRequestCreated(orgId: string, requestId: string, rawToken: string): Promise<void> {
  try {
    const f = await requestFacts(orgId, requestId);
    if (!f) return;
    const target = f.r.guardian_email?.toLowerCase() ?? null;
    const rows = await guardianRows(orgId, f.r.athlete_id);
    await notifyPlayerRequestReceived({
      orgId, childFirstName: rows[0]?.first_name ?? "", kind: f.kind, activity: f.activity, when: f.when, expiresAt: f.r.expires_at,
      recipients: rows.map((r) => ({ profileId: r.profile_id, email: r.email, hasAccount: Boolean(r.profile_id), token: target && r.email === target ? rawToken : null })),
    });
  } catch (e) {
    logError("playerPortal.notice.request", e);
  }
}

/**
 * A self-booked camp / 1-on-1 (109900), to every guardian: first name, item,
 * amount (record currency), pay link or "already paid", how to switch it off.
 * Facts AND recipients come from the service-role RPC player_self_booked_notice
 * (org-filtered; 109910): family members (never the player's own login), the
 * family contact e-mail only next to at least one member; null for an 18+
 * player (no copy). Called by the outbox sender (deliverSelfBookedCopies).
 * Returns "sent" when every recipient got it, "none" when there is nobody to
 * tell, false when it must be retried.
 */
export async function noticeSelfBooked(orgId: string, requestId: string): Promise<"sent" | "none" | false> {
  try {
    const [f, { data, error }] = await Promise.all([
      requestFacts(orgId, requestId),
      playerAdminDb().rpc("player_self_booked_notice", { p_org: orgId, p_request: requestId }),
    ]);
    if (error) {
      logError("playerPortal.notice.selfBooked", error);
      return false;
    }
    const n = (data ?? null) as {
      athlete_id?: string; first_name?: string; recipients?: RecipientRow[];
      items?: { amount?: number | null; currency?: string | null; invoice_id?: string | null; paid?: boolean }[];
    } | null;
    // Not self-booked / not this club / 18+: nothing to send.
    if (!n?.athlete_id) return "none";
    if (!f) return false;
    const rows = dedupeRecipients((n.recipients ?? []).map((r) => ({ ...r, first_name: n.first_name ?? null })));
    if (rows.length === 0) return "none";
    const item = n.items?.[0] ?? {};
    const amount = typeof item.amount === "number" ? item.amount : item.amount != null ? Number(item.amount) : null;
    // No invoice yet (1-on-1): the club invoices the family after the coach confirms.
    const payState: "open" | "paid" | "free" | "later" = !amount ? "free" : item.paid ? "paid" : item.invoice_id ? "open" : "later";
    const recipients = rows.map((r) => ({ profileId: r.profile_id, email: r.email, hasAccount: Boolean(r.profile_id) }));
    const results = await notifyPlayerSelfBooked({
      orgId, athleteId: n.athlete_id, childFirstName: n.first_name ?? "", kind: f.kind, activity: f.activity, when: f.when,
      amount, currency: item.currency ?? null, payState,
      invoiceId: item.invoice_id ?? null,
      recipients,
    });
    return copyComplete(recipients, results) ? "sent" : false;
  } catch (e) {
    logError("playerPortal.notice.selfBooked", e);
    return false;
  }
}

/** The guardian's decision, to the player (in-app; e-mail only for a real address). Never an amount. */
export async function noticeRequestDecided(orgId: string, requestId: string, decision: "approved" | "declined"): Promise<void> {
  try {
    const f = await requestFacts(orgId, requestId);
    if (!f?.r.booker_profile_id) return;
    const email = await loginEmail(f.r.booker_profile_id);
    await notifyPlayerRequestDecided({
      orgId, playerProfileId: f.r.booker_profile_id, email: email && !isManagedEmail(email) ? email : null,
      decision, activity: f.activity, note: decision === "declined" ? f.r.decline_note ?? null : null,
    });
  } catch (e) {
    logError("playerPortal.notice.decided", e);
  }
}

export function hashApprovalToken(token: string): string {
  return hashConsentToken(token);
}
