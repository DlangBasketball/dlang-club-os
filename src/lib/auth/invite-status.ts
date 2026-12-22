/**
 * What the admin invitations list shows for each invite (N11). Pure, unit-tested.
 *
 *   accepted / revoked     final states of the row
 *   expired                pending past its date (or status 'expired')
 *   opened                 the link was opened, not accepted yet
 *   failed                 the last e-mail could not be sent
 *   sent                   e-mailed, not opened yet
 */
export type InviteDisplayStatus = "accepted" | "revoked" | "expired" | "opened" | "failed" | "sent";

export const INVITE_TTL_DAYS = 7;

export type InviteRowLike = {
  status: string;
  expires_at: string;
  opened_at?: string | null;
  send_status?: string | null;
};

export function inviteDisplayStatus(row: InviteRowLike, now: Date = new Date()): InviteDisplayStatus {
  if (row.status === "accepted") return "accepted";
  if (row.status === "revoked") return "revoked";
  if (row.status === "expired" || new Date(row.expires_at).getTime() <= now.getTime()) return "expired";
  if (row.opened_at) return "opened";
  if (row.send_status === "failed") return "failed";
  return "sent";
}

/** Resend is offered for open and expired invites; revoke for open ones. */
export function inviteActions(s: InviteDisplayStatus): { resend: boolean; revoke: boolean } {
  return { resend: s === "sent" || s === "opened" || s === "failed" || s === "expired", revoke: s === "sent" || s === "opened" || s === "failed" };
}

/** Badge tone per display status (ui Badge tones). */
export function inviteTone(s: InviteDisplayStatus): "success" | "neutral" | "warning" | "danger" | "info" {
  switch (s) {
    case "accepted":
      return "success";
    case "opened":
      return "info";
    case "failed":
      return "danger";
    case "expired":
      return "warning";
    default:
      return "neutral";
  }
}

/** Shape check of a link token from the URL (32 random bytes, base64url). */
export function isStaffInviteToken(token: unknown): token is string {
  return typeof token === "string" && /^[A-Za-z0-9_-]{43}$/.test(token);
}
