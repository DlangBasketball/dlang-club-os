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
import { dispatchNotification } from "@/lib/notifications/dispatch";
import { TEMPLATES, type NotifType } from "@/lib/notifications/templates";
import { clientIpFrom } from "@/lib/messaging/rate-limit";
import { playerAdminDb, type RpcError } from "./db";
import {
  PLAYER_APPROVAL_PATH_PREFIX,
  playerErrorCode,
  type PlayerNoticeType,
  type PlayerPortalErrorCode,
  type PlayerResult,
} from "./contract";
import { deviceHash, managedEmail } from "./validation";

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
// Guardian notices (templates by the parent stream; skipped until present)
// ---------------------------------------------------------------------------
type Recipient = { profile_id: string | null; email: string | null; locale: string | null; first_name: string | null };

export async function guardianRecipients(orgId: string, athleteId: string): Promise<Recipient[]> {
  const { data, error } = await playerAdminDb().rpc("player_guardian_recipients", { p_org: orgId, p_athlete: athleteId });
  if (error) {
    logError("playerPortal.recipients", error);
    return [];
  }
  return ((data ?? []) as Recipient[]).filter((r) => r.email && !r.email.toLowerCase().endsWith(".invalid"));
}

/**
 * Tell every guardian (and the family contact address) about a player
 * account or request. `type` must exist in TEMPLATES (stream C adds them);
 * until it does, the notice is logged and skipped (never thrown).
 */
export async function notifyGuardians(
  type: PlayerNoticeType,
  orgId: string,
  athleteId: string,
  vars: { portal_path?: string; expires_at?: string; title?: string; program_name?: string },
): Promise<number> {
  if (!(type in TEMPLATES)) {
    logError("playerPortal.notice.missingTemplate", type);
    return 0;
  }
  let sent = 0;
  for (const r of await guardianRecipients(orgId, athleteId)) {
    try {
      const res = await dispatchNotification({
        orgId,
        type: type as NotifType,
        recipientProfileId: r.profile_id,
        toEmail: r.email,
        locale: r.locale,
        vars: { athlete_name: r.first_name ?? "", athlete_id: athleteId, has_account: Boolean(r.profile_id), ...vars },
      });
      if (res.emailOk || res.notificationId) sent += 1;
    } catch (e) {
      logError("playerPortal.notice", e);
    }
  }
  return sent;
}

/** New e-mailed approval token for a pending account (hash stored); returns the link path. */
export async function issueApprovalLink(orgId: string, athleteId: string): Promise<{ path: string; expiresAt: string | null } | null> {
  const { token, hash } = newConsentToken();
  const { data, error } = await playerAdminDb().rpc("player_account_set_token", { p_athlete: athleteId, p_org: orgId, p_token_hash: hash });
  if (error) {
    logError("playerPortal.token", error);
    return null;
  }
  return { path: `${PLAYER_APPROVAL_PATH_PREFIX}${token}`, expiresAt: ((data ?? {}) as { expires_at?: string }).expires_at ?? null };
}

export function hashApprovalToken(token: string): string {
  return hashConsentToken(token);
}
