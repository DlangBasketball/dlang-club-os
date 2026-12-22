import "server-only";
import { logError } from "@/lib/log";
import { createAdminClient } from "@/lib/supabase/admin";
import { ATTACHMENT_BUCKET } from "@/lib/messaging/validation";
import { playerAdminDb } from "./db";
import { deleteManagedLogin, issueApprovalLink, notifyGuardians } from "./server";

/**
 * Player portal daily job (service role; /api/player/cron). Each RPC is
 * service-only and works per row with that row's own org id:
 *   1. pending accounts past their 14 days -> unlinked; managed (device)
 *      logins deleted;
 *   2. legacy links of under-age players in clubs that switched the portal
 *      on: 30-day confirmation window, then pending;
 *   3. new links -> guardian notice (approval link when pending);
 *   4. minors' threads past the club's retention -> purged (+ attachments).
 */
export type PlayerJobResult = { expired: number; managedDeleted: number; legacyWindow: number; legacyPending: number; notified: number; purged: number };

type J = Record<string, unknown>;

export async function runPlayerPortalJobs(): Promise<PlayerJobResult> {
  const db = playerAdminDb();
  const out: PlayerJobResult = { expired: 0, managedDeleted: 0, legacyWindow: 0, legacyPending: 0, notified: 0, purged: 0 };

  const { data: exp, error: eErr } = await db.rpc("player_account_expire");
  if (eErr) logError("player.jobs.expire", eErr);
  const e = (exp ?? {}) as J;
  const expired = Array.isArray(e.expired) ? (e.expired as J[]) : [];
  out.expired = expired.length;
  for (const x of expired) {
    if (x.managed === true && typeof x.profile_id === "string") {
      await deleteManagedLogin(x.profile_id);
      out.managedDeleted += 1;
    }
  }
  const windowRows = Array.isArray(e.legacy_window_started) ? (e.legacy_window_started as J[]) : [];
  out.legacyWindow = windowRows.length;
  out.legacyPending = Number(e.legacy_to_pending ?? 0);
  for (const w of windowRows) {
    const link = await issueApprovalLink(String(w.org_id), String(w.athlete_id));
    if (link) await notifyGuardians("player_account_approval", String(w.org_id), String(w.athlete_id), { portal_path: link.path, expires_at: link.expiresAt ?? undefined });
  }

  const { data: todo, error: nErr } = await db.rpc("player_accounts_to_notify", { p_limit: 200 });
  if (nErr) logError("player.jobs.notify", nErr);
  for (const r of (todo ?? []) as J[]) {
    const orgId = String(r.org_id);
    const athleteId = String(r.athlete_id);
    try {
      if (r.status === "pending") {
        const link = await issueApprovalLink(orgId, athleteId);
        if (link) out.notified += await notifyGuardians("player_account_approval", orgId, athleteId, { portal_path: link.path, expires_at: link.expiresAt ?? undefined });
      } else {
        out.notified += await notifyGuardians("player_account_notice", orgId, athleteId, { portal_path: `/parent/children/${athleteId}/player` });
      }
    } catch (err) {
      logError("player.jobs.notice", err);
    }
  }

  const { data: pur, error: pErr } = await db.rpc("msg_purge_minor_threads", { p_limit: 200 });
  if (pErr) logError("player.jobs.purge", pErr);
  const p = (pur ?? {}) as J;
  out.purged = Number(p.purged ?? 0);
  const paths = Array.isArray(p.attachment_paths) ? (p.attachment_paths as unknown[]).map(String) : [];
  for (let i = 0; i < paths.length; i += 100) {
    const { error } = await createAdminClient().storage.from(ATTACHMENT_BUCKET).remove(paths.slice(i, i + 100));
    if (error) logError("player.jobs.purgeFiles", error);
  }
  return out;
}
