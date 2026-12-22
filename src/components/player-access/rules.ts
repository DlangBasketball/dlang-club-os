import type { GuardianPlayerAccount, GuardianRequest } from "@/lib/player/contract";

/** Days a new 12-17 login stays highlighted on the parent home ("[name] now has a player login"). */
export const NOTICE_DAYS = 14;

/**
 * A login that went live without an approval (from the approval age to 17)
 * and is recent: the parent home shows the notice with the way to revoke.
 */
export function isRecentNotice(a: GuardianPlayerAccount, now: number = Date.now()): boolean {
  if (a.status !== "active" || a.approvalRequired) return false;
  if (!a.approvedAt) return true;
  const at = Date.parse(a.approvedAt);
  return Number.isFinite(at) && now - at < NOTICE_DAYS * 86_400_000;
}

/** Which actions the child page offers for one account (pure, unit tested). */
export function accountActions(a: GuardianPlayerAccount): { pair: boolean; invite: boolean; approve: boolean; revoke: boolean; restore: boolean; devices: boolean } {
  switch (a.status) {
    case "none":
      return { pair: true, invite: true, approve: false, revoke: false, restore: false, devices: false };
    case "pending":
      return { pair: false, invite: false, approve: true, revoke: true, restore: false, devices: false };
    case "active":
      return { pair: a.method === "device", invite: false, approve: false, revoke: true, restore: false, devices: true };
    case "revoked":
      // Most protective wins: only the revoking guardian (or an admin) may restore.
      return { pair: false, invite: false, approve: false, revoke: false, restore: a.canReapprove, devices: false };
  }
}

/** Pending requests first (oldest hold first), then the rest newest first. */
export function sortRequests(list: GuardianRequest[]): { open: GuardianRequest[]; past: GuardianRequest[] } {
  const open = list.filter((r) => r.status === "pending").sort((a, b) => (a.expiresAt ?? a.createdAt).localeCompare(b.expiresAt ?? b.createdAt));
  const past = list.filter((r) => r.status !== "pending").sort((a, b) => b.createdAt.localeCompare(a.createdAt));
  return { open, past };
}

/** Total due for a request in its record currency (null when no item has a price or currencies differ). */
export function requestTotal(r: GuardianRequest): { amount: number; currency: string } | null {
  const priced = r.items.filter((i) => typeof i.amount === "number" && i.currency);
  if (!priced.length) return null;
  const currency = priced[0].currency as string;
  if (priced.some((i) => i.currency !== currency)) return null;
  return { amount: priced.reduce((s, i) => s + (i.amount as number), 0), currency };
}

export type SettingsDraft = {
  portalEnabled: boolean;
  approvalAge: number;
  requestsEnabled: boolean;
  messagingEnabled: boolean;
  repliesInChannels: boolean;
  quietStart: string;
  quietEnd: string;
  retentionMonths: number;
};
export type SettingsIssue = "belowFloor" | "aboveCeiling" | "quietHours" | "retention";

const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;

/**
 * Client-side check of the admin settings (the database clamps again, so this
 * is only for a fast, explained error). Approval age: floor (US 13, EU
 * member-state age) to 18. Quiet hours "HH:MM", start != end. Retention >= 12.
 */
export function settingsIssues(d: SettingsDraft, floor: number): SettingsIssue[] {
  const out: SettingsIssue[] = [];
  if (!Number.isInteger(d.approvalAge) || d.approvalAge < Math.max(0, floor)) out.push("belowFloor");
  if (d.approvalAge > 18) out.push("aboveCeiling");
  if (!HHMM.test(d.quietStart) || !HHMM.test(d.quietEnd) || d.quietStart === d.quietEnd) out.push("quietHours");
  if (!Number.isInteger(d.retentionMonths) || d.retentionMonths < 12 || d.retentionMonths > 120) out.push("retention");
  return out;
}

/**
 * Short device label from a session's user agent ("iPhone · Safari"). The
 * product names are not translated. Sessions created server-side (password
 * sign-in through a server action, device pairing) carry the server's agent
 * ("node", "undici", ...): no label, the caller shows the generic "Phone".
 */
export function deviceLabel(ua: string | null | undefined): string | null {
  const s = (ua ?? "").trim();
  if (!s || !/^Mozilla\//.test(s)) return null;
  const os = /iPhone/.test(s) ? "iPhone" : /iPad/.test(s) ? "iPad" : /Android/.test(s) ? "Android"
    : /Mac OS X|Macintosh/.test(s) ? "Mac" : /Windows/.test(s) ? "Windows" : /CrOS/.test(s) ? "ChromeOS" : /Linux/.test(s) ? "Linux" : null;
  const br = /Edg\//.test(s) ? "Edge" : /SamsungBrowser\//.test(s) ? "Samsung Internet" : /Firefox\/|FxiOS\//.test(s) ? "Firefox"
    : /Chrome\/|CriOS\//.test(s) ? "Chrome" : /Safari\//.test(s) ? "Safari" : null;
  return [os, br].filter(Boolean).join(" · ") || null;
}

/**
 * Where an approved request is paid: its one family invoice, or the invoice
 * list when the approval issued several. Server data, so the link survives the
 * refresh that moves the request into the history.
 */
export function requestPayPath(r: Pick<GuardianRequest, "status" | "items">): string | null {
  if (r.status !== "accepted") return null;
  const ids = [...new Set(r.items.map((i) => i.invoiceId).filter((x): x is string => typeof x === "string" && x.length > 0))];
  return ids.length === 1 ? `/parent/invoices/${ids[0]}` : ids.length > 1 ? "/parent/invoices" : null;
}
