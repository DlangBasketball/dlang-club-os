"use server";

import { after } from "next/server";
import { revalidatePath } from "next/cache";
import { logError } from "@/lib/log";
import { newConsentToken } from "@/lib/public-entry/token";
import { INVITE_PATH_PREFIX } from "@/lib/auth/auth-paths";
import { dispatchNotification } from "@/lib/notifications/dispatch";
import type * as C from "./contract";
import { playerDb } from "./db";
import { deliverAssistedNotices } from "./jobs";
import { failRpc, failWith, playerSession } from "./server";
import { adminInviteSchema, adminSetupSchema, assistedApproveSchema } from "./admin";
import { hashPairingCode, newPairingCode } from "./validation";

/**
 * Admin-assisted set-up and approval of a player login (founder request
 * 2026-12-22). Session -> zod -> one SQL function that re-checks: admin of
 * the athlete's club, portal on, the named guardian belongs to the athlete,
 * COPPA (US under 13 refused), "most protective wins" on restore. No org,
 * role or user id is taken from the client.
 */

type J = Record<string, unknown>;

async function adminSession() {
  const s = await playerSession();
  if (s.me && !s.me.roles.includes("admin")) return { me: null, t: s.t, denied: true as const };
  return { ...s, denied: false as const };
}

function revalidateAthlete(athleteId: string): void {
  revalidatePath(`/admin/athletes/${athleteId}`);
  revalidatePath("/admin/settings/player-app", "layout");
}

/** (b) A pairing code / QR the admin shows or reads out: 10 minutes, single use. It gives no approval. */
export async function adminCreatePairingCode(input: { athleteId: string }): Promise<C.PlayerResult<C.PairingCode>> {
  const { me, t, denied } = await adminSession();
  if (!me) return failWith(t, denied ? "NOT_AUTHORIZED" : "NOT_AUTHENTICATED");
  const p = adminSetupSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const code = newPairingCode();
  const { data, error } = await (await playerDb()).rpc("player_pair_create_admin", { p_athlete: p.data.athleteId, p_code_hash: hashPairingCode(code) });
  if (error) return failRpc(t, error);
  const r = (data ?? {}) as J;
  return { ok: true, data: { code, expiresAt: String(r.expires_at), consentVersion: null } };
}

/** (a) An invite to the child's own e-mail. It gives no approval (under the approval age the account waits for a guardian). */
export async function adminInvitePlayer(input: { athleteId: string; email: string }): Promise<C.PlayerResult> {
  const { me, t, denied } = await adminSession();
  if (!me) return failWith(t, denied ? "NOT_AUTHORIZED" : "NOT_AUTHENTICATED");
  const p = adminInviteSchema.safeParse(input);
  if (!p.success) return failWith(t, "INVALID_INPUT");
  const { token, hash } = newConsentToken();
  const { data, error } = await (await playerDb()).rpc("player_invite_create_admin", { p_athlete: p.data.athleteId, p_email: p.data.email, p_token_hash: hash });
  if (error) return failRpc(t, error);
  const expiresAt = typeof (data as J | null)?.expires_at === "string" ? String((data as J).expires_at) : undefined;
  const orgId = me.orgId;
  after(async () => {
    try {
      const res = await dispatchNotification({
        orgId,
        type: "staff_invitation",
        recipientProfileId: null,
        toEmail: p.data.email,
        vars: { role: "player", is_test: false, booker_name: me.fullName ?? "", expires_at: expiresAt, portal_path: `${INVITE_PATH_PREFIX}${token}` },
      });
      if (!res.emailOk) logError("player.admin.invite.email", "not sent");
    } catch (e) {
      logError("player.admin.invite", e);
    }
  });
  revalidateAthlete(p.data.athleteId);
  return { ok: true, data: undefined };
}

/**
 * Confirm approval on behalf of a NAMED guardian (pending account, unconfirmed
 * window, or a restore after a revoke). Recorded as an assisted consent in the
 * guardian's name (recorded_by = this admin). Every guardian is then told,
 * with a one-click pause link. The notice is sent right after this response
 * (deliverAssistedNotices); the database outbox keeps the row unsent until
 * every guardian got it, and the 5-minute messaging cron retries it when its
 * lease lapses (see src/lib/player/notice.ts).
 */
export async function adminAssistedApprove(input: unknown): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus; kind: "approve" | "restore" | null }>> {
  const { me, t, denied } = await adminSession();
  if (!me) return failWith(t, denied ? "NOT_AUTHORIZED" : "NOT_AUTHENTICATED");
  const p = assistedApproveSchema.safeParse(input);
  if (!p.success) {
    const field = p.error.issues[0]?.path[0];
    return failWith(t, field === "confirmed" ? "CONSENT_REQUIRED" : "INVALID_INPUT");
  }
  const d = p.data;
  const { data, error } = await (await playerDb()).rpc("player_account_assisted_approve", {
    p_athlete: d.athleteId,
    p_guardian: d.guardianProfileId,
    p_channel: d.channel,
    p_confirmed_on: d.confirmedOn,
    p_note: d.note,
    p_confirmed: true,
  });
  if (error) return failRpc(t, error);
  const r = (data ?? {}) as J;
  if (r.replayed !== true) after(async () => { await deliverAssistedNotices(20); });
  revalidateAthlete(d.athleteId);
  const kind = r.kind === "restore" ? "restore" : r.kind === "approve" ? "approve" : null;
  return { ok: true, data: { status: r.status === "active" ? "active" : r.status === "revoked" ? "revoked" : "pending", kind } };
}
