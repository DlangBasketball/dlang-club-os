import "server-only";
import { dispatchNotification, type DispatchResult } from "./dispatch";

/**
 * Player portal notices (spec 2026-12-player-portal §3.2/§3.3), for the
 * stream A server code to call after the database has decided. Every message
 * goes through dispatchNotification -> sendEmail({ orgId }), so the demo-club
 * guard, the e-mail log and the recipient's language all apply.
 *
 * Privacy:
 *   - subjects carry the club name only (no child name);
 *   - the body names the child by FIRST NAME only;
 *   - e-mail links carry the raw one-time token ("/consent/player/<token>"),
 *     whose hash alone is stored; never an athlete / profile id;
 *   - the in-app link (stored in notifications) never contains the token.
 */
export type GuardianRecipient = {
  profileId: string | null;
  email: string | null;
  name?: string | null;
  /** Raw one-time link token for THIS recipient (the hash is stored by the caller). */
  token?: string | null;
  /** false: no login (family contact e-mail only). */
  hasAccount?: boolean;
};

export const playerConsentPath = (token: string) => `/consent/player/${encodeURIComponent(token)}`;

async function each(rows: GuardianRecipient[], fn: (r: GuardianRecipient) => Promise<DispatchResult>): Promise<DispatchResult[]> {
  const out: DispatchResult[] = [];
  for (const r of rows) if (r.profileId || r.email) out.push(await fn(r));
  return out;
}

/** Under the approval age: "Approve [first name]'s player account" to every guardian. */
export function notifyPlayerAccountApproval(a: { orgId: string; athleteId: string; childFirstName: string; expiresAt: string | null; recipients: GuardianRecipient[] }) {
  return each(a.recipients, (r) => dispatchNotification({
    orgId: a.orgId, type: "player_account_approval", recipientProfileId: r.profileId, toEmail: r.email,
    vars: {
      parent_name: r.name ?? undefined, athlete_name: a.childFirstName, expires_at: a.expiresAt ?? undefined,
      portal_path: `/parent/children/${a.athleteId}/player`,
      token_path: r.token ? playerConsentPath(r.token) : undefined, has_account: r.hasAccount,
    },
  }));
}

/** From the approval age to 17: "[first name] now has a player login" with one-click revoke. */
export function notifyPlayerAccountNotice(a: { orgId: string; athleteId: string; childFirstName: string; recipients: GuardianRecipient[] }) {
  return each(a.recipients, (r) => dispatchNotification({
    orgId: a.orgId, type: "player_account_notice", recipientProfileId: r.profileId, toEmail: r.email,
    vars: {
      parent_name: r.name ?? undefined, athlete_name: a.childFirstName,
      portal_path: `/parent/children/${a.athleteId}/player`,
      token_path: r.token ? playerConsentPath(r.token) : undefined, has_account: r.hasAccount,
    },
  }));
}

/** To the OTHER guardians after a revoke (the revoking one sees it on screen). */
export function notifyPlayerAccountRevoked(a: { orgId: string; athleteId: string; childFirstName: string; recipients: GuardianRecipient[] }) {
  return each(a.recipients, (r) => dispatchNotification({
    orgId: a.orgId, type: "player_account_revoked", recipientProfileId: r.profileId, toEmail: r.email,
    vars: { parent_name: r.name ?? undefined, athlete_name: a.childFirstName, portal_path: `/parent/children/${a.athleteId}/player`, has_account: r.hasAccount },
  }));
}

/**
 * Safeguard notice after an admin-assisted approval, to EVERY guardian: "<club>
 * activated <first name>'s player account on your behalf (confirmed by
 * <guardian> by <channel>)", with each recipient's own one-click pause (revoke)
 * link. Subject: club name only.
 */
export function notifyPlayerAccountAssisted(a: {
  orgId: string; athleteId: string; childFirstName: string; confirmedBy: string;
  channel: "in_person" | "phone" | "email" | "paper_form"; recipients: GuardianRecipient[];
}) {
  return each(a.recipients, (r) => dispatchNotification({
    orgId: a.orgId, type: "player_account_assisted", recipientProfileId: r.profileId, toEmail: r.email,
    vars: {
      parent_name: r.name ?? undefined, athlete_name: a.childFirstName, confirmed_by: a.confirmedBy, channel: a.channel,
      portal_path: `/parent/children/${a.athleteId}/player`,
      token_path: r.token ? playerConsentPath(r.token) : undefined, has_account: r.hasAccount,
    },
  }));
}

/** A camp / PT request from the player to every guardian (in-app + e-mail). */
export function notifyPlayerRequestReceived(a: {
  orgId: string; childFirstName: string; kind: "camp" | "training"; activity: string;
  /** Already formatted dates (club locale / time zone). */
  when?: string | null; expiresAt: string | null; recipients: GuardianRecipient[];
}) {
  return each(a.recipients, (r) => dispatchNotification({
    orgId: a.orgId, type: "player_request_received", recipientProfileId: r.profileId, toEmail: r.email,
    vars: {
      parent_name: r.name ?? undefined, athlete_name: a.childFirstName, request_kind: a.kind, program_name: a.activity,
      when: a.when ?? undefined, expires_at: a.expiresAt ?? undefined, portal_path: "/parent/requests",
      token_path: r.token ? `/consent/${encodeURIComponent(r.token)}` : undefined, has_account: r.hasAccount,
    },
  }));
}

/**
 * Copy of a self-booking (camp or 1-on-1) to EVERY guardian, in-app + e-mail
 * (founder decision 2026-12-22): "<first name> booked <item>, <amount>; pay
 * link / already paid; switch off self-booking". First name only; the
 * amount is the record's own (currency of the record). The pay link is the
 * family invoice in the parent app (never a token, never an id of the child).
 */
export function notifyPlayerSelfBooked(a: {
  orgId: string; athleteId: string; childFirstName: string; kind: "camp" | "training"; activity: string;
  when?: string | null; amount: number | null; currency: string | null; payState: "open" | "paid" | "free" | "later";
  invoiceId: string | null; recipients: GuardianRecipient[];
}) {
  return each(a.recipients, (r) => dispatchNotification({
    orgId: a.orgId, type: "player_self_booked", recipientProfileId: r.profileId, toEmail: r.email,
    vars: {
      parent_name: r.name ?? undefined, athlete_name: a.childFirstName, request_kind: a.kind, program_name: a.activity,
      when: a.when ?? undefined, amount_due: a.amount ?? undefined, currency: a.currency ?? undefined, pay_state: a.payState,
      payment_link: a.payState === "open" && a.invoiceId && r.hasAccount !== false ? `/parent/invoices/${a.invoiceId}` : undefined,
      portal_path: `/parent/children/${a.athleteId}/player`, has_account: r.hasAccount,
    },
  }));
}

/**
 * The guardian's decision to the player. Managed (phone-paired) logins have no
 * real e-mail: pass `email: null` and only the in-app notice is written.
 * Never an amount.
 */
export function notifyPlayerRequestDecided(a: { orgId: string; playerProfileId: string; email: string | null; decision: "approved" | "declined"; activity: string; note?: string | null }) {
  return dispatchNotification({
    orgId: a.orgId, type: "player_request_decided", recipientProfileId: a.playerProfileId, toEmail: a.email,
    vars: { decision: a.decision, program_name: a.activity, message: a.note?.trim() || undefined, portal_path: "/player/book" },
  });
}
