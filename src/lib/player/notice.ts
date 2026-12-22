/**
 * Safeguard notice after an admin-assisted approval (migration
 * 20250420109870, security review round 2, S1). Pure helpers, unit-tested
 * in tests/unit/player-assisted-notice.test.ts.
 *
 * The outbox row (player_account_assisted_consents) is claimed with a lease
 * (notice_claimed_at) and marked sent (notice_sent_at) only when EVERY
 * guardian got the notice with their own pause link. Otherwise the claim is
 * kept and lapses, and the row is retried with back-off.
 */

export type AssistedChannel = "in_person" | "phone" | "email" | "paper_form";
const CHANNELS: readonly AssistedChannel[] = ["in_person", "phone", "email", "paper_form"];

export type NoticeRecipient = { profileId: string | null; email: string | null; token?: string | null };
export type NoticeResult = { notificationId: string | null; emailLogId: string | null; emailOk: boolean };

/**
 * Did every recipient get the notice with a pause link? A recipient with an
 * address needs a sent e-mail; one without an address (login only) needs the
 * in-app notice. Every recipient needs a token. One result per recipient.
 */
export function assistedNoticeComplete(recipients: NoticeRecipient[], results: NoticeResult[]): boolean {
  if (results.length !== recipients.length) return false;
  return recipients.every((r, i) => {
    const res = results[i];
    if (!r.token || !res) return false;
    return r.email ? res.emailOk : Boolean(res.notificationId);
  });
}

/**
 * Did every recipient get the self-booking copy (109910 outbox)? Same rule
 * without a token: an address needs a sent e-mail, a login without an
 * address needs the in-app notice. One result per recipient.
 */
export function copyComplete(recipients: Omit<NoticeRecipient, "token">[], results: NoticeResult[]): boolean {
  if (results.length !== recipients.length) return false;
  return recipients.every((r, i) => {
    const res = results[i];
    if (!res) return false;
    return r.email ? res.emailOk : Boolean(res.notificationId);
  });
}

/** Rows returned by player_self_booked_notices_due; rows without an id or lease are dropped. */
export type ClaimedCopy = { id: string; orgId: string; requestId: string; claimedAt: string };
export function parseClaimedCopies(data: unknown): ClaimedCopy[] {
  const rows = Array.isArray(data) ? (data as Record<string, unknown>[]) : [];
  return rows.flatMap((r) => {
    if (typeof r.id !== "string" || typeof r.claimed_at !== "string" || typeof r.org_id !== "string" || typeof r.request_id !== "string") return [];
    return [{ id: r.id, orgId: r.org_id, requestId: r.request_id, claimedAt: r.claimed_at }];
  });
}

export type ClaimedNotice = { id: string; orgId: string; athleteId: string; claimedAt: string; guardianName: string; channel: AssistedChannel };

/** Rows returned by player_assisted_notices_due; rows without an id or lease are dropped. */
export function parseClaimedNotices(data: unknown): ClaimedNotice[] {
  const rows = Array.isArray(data) ? (data as Record<string, unknown>[]) : [];
  return rows.flatMap((r) => {
    if (typeof r.id !== "string" || typeof r.claimed_at !== "string" || typeof r.org_id !== "string" || typeof r.athlete_id !== "string") return [];
    const channel = CHANNELS.includes(r.channel as AssistedChannel) ? (r.channel as AssistedChannel) : "in_person";
    return [{ id: r.id, orgId: r.org_id, athleteId: r.athlete_id, claimedAt: r.claimed_at, guardianName: typeof r.guardian_name === "string" ? r.guardian_name : "", channel }];
  });
}

/**
 * Send each claimed notice and settle it: sent only when complete. A send that
 * throws counts as incomplete. Returns the number of rows marked sent.
 */
export async function deliverClaimedNotices(
  rows: ClaimedNotice[],
  send: (n: ClaimedNotice) => Promise<boolean>,
  settle: (n: ClaimedNotice, sent: boolean) => Promise<boolean>,
): Promise<number> {
  let n = 0;
  for (const row of rows) {
    let ok = false;
    try {
      ok = await send(row);
    } catch {
      ok = false;
    }
    if (await settle(row, ok).catch(() => false)) n += 1;
  }
  return n;
}
