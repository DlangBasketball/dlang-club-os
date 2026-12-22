import "server-only";
import { logError } from "@/lib/log";
import { createAdminClient } from "@/lib/supabase/admin";
import { ATTACHMENT_BUCKET } from "@/lib/messaging/validation";
import { playerAdminDb } from "./db";
import { deleteManagedLogin, noticeAccountAssisted, noticeAccountCreated, noticeSelfBooked } from "./server";
import { deliverClaimedNotices, parseClaimedCopies, parseClaimedNotices } from "./notice";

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

/**
 * New player logins -> guardians (approval request with per-guardian approve
 * links when pending; "now has a login" with per-guardian revoke links when
 * active). Also run by the 5-minute messaging cron, so guardians hear quickly.
 */
export async function notifyNewAccounts(limit = 200): Promise<number> {
  const { data, error } = await playerAdminDb().rpc("player_accounts_to_notify", { p_limit: limit });
  if (error) {
    logError("player.jobs.notify", error);
    return 0;
  }
  let n = 0;
  for (const r of (data ?? []) as J[]) {
    n += await noticeAccountCreated(String(r.org_id), String(r.athlete_id), r.status === "pending" ? "pending" : "active");
  }
  return n;
}

/**
 * Admin-assisted approvals -> every guardian (safeguard notice with a pause
 * link). Outbox: player_account_assisted_consents. A row is claimed with a
 * lease (notice_claimed_at) and marked sent (player_assisted_notice_settle)
 * only when every guardian got the notice with their own pause link;
 * otherwise the lease lapses and the row is retried with back-off (15 min,
 * then as long as it has waited; up to 14 days). Run right after the approval
 * and by the 5-minute messaging cron. Returns the number of rows marked sent.
 */
export async function deliverAssistedNotices(limit = 100): Promise<number> {
  const db = playerAdminDb();
  const { data, error } = await db.rpc("player_assisted_notices_due", { p_limit: limit });
  if (error) {
    logError("player.jobs.assisted", error);
    return 0;
  }
  return deliverClaimedNotices(
    parseClaimedNotices(data),
    (r) => noticeAccountAssisted(r.orgId, r.athleteId, r.guardianName, r.channel),
    async (r, sent) => {
      if (!sent) {
        logError("player.jobs.assisted.retry", `notice ${r.id} incomplete; retried when the lease lapses`);
        return false;
      }
      const { data: ok, error: sErr } = await db.rpc("player_assisted_notice_settle", { p_id: r.id, p_claimed_at: r.claimedAt, p_sent: true });
      if (sErr) logError("player.jobs.assisted.settle", sErr);
      return ok === true;
    },
  );
}

/**
 * Self-booking copies -> every guardian (109910 outbox:
 * player_self_booked_notices). Claimed with a lease, settled only when every
 * guardian got it ("none": nobody to tell, e.g. no family member left);
 * otherwise the lease lapses and the row is retried with back-off (up to 14
 * days). 18+ players get no guardian copy (never queued). Run right after a
 * self-booking and by the 5-minute messaging cron. Returns rows settled.
 */
export async function deliverSelfBookedCopies(limit = 100): Promise<number> {
  const db = playerAdminDb();
  const { data, error } = await db.rpc("player_self_booked_notices_due", { p_limit: limit });
  if (error) {
    logError("player.jobs.selfBooked", error);
    return 0;
  }
  let n = 0;
  for (const row of parseClaimedCopies(data)) {
    let out: "sent" | "none" | false = false;
    try {
      out = await noticeSelfBooked(row.orgId, row.requestId);
    } catch {
      out = false;
    }
    if (!out) {
      logError("player.jobs.selfBooked.retry", `copy ${row.id} incomplete; retried when the lease lapses`);
      continue;
    }
    const { data: ok, error: sErr } = await db.rpc("player_self_booked_notice_settle", {
      p_id: row.id, p_claimed_at: row.claimedAt, p_sent: true, p_reason: out === "none" ? "no_recipient" : "sent",
    });
    if (sErr) logError("player.jobs.selfBooked.settle", sErr);
    if (ok === true) n += 1;
  }
  return n;
}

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
  // Legacy links entering the 30-day window: the guardians get the approval request.
  for (const w of windowRows) await noticeAccountCreated(String(w.org_id), String(w.athlete_id), "pending");

  out.notified += await notifyNewAccounts();
  out.notified += await deliverAssistedNotices();
  out.notified += await deliverSelfBookedCopies();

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
