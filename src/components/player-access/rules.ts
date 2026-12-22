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
  selfBookingEnabled: boolean;
  selfBookingMinAge: number;
};
export type SettingsIssue = "belowFloor" | "aboveCeiling" | "quietHours" | "retention" | "selfAgeBelowFloor" | "selfAgeAboveCeiling";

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
  if (!Number.isInteger(d.selfBookingMinAge) || d.selfBookingMinAge < Math.max(0, floor)) out.push("selfAgeBelowFloor");
  if (d.selfBookingMinAge > 18) out.push("selfAgeAboveCeiling");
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
/**
 * The parent child-page "book and pay in the app" card (109900): what to show
 * from the guardian view (pure, unit tested).
 *   hidden  18+ (books as an adult) or nothing loaded
 *   locked  switched off by ANOTHER guardian: this guardian cannot switch it on
 */
export function selfBookingCard(v: { adult: boolean; allowed: boolean; canTurnOn: boolean; canTurnOff: boolean; lockedByOther: boolean; clubEnabled: boolean; reason: string; offLinked?: boolean } | null):
  { show: boolean; checked: boolean; disabled: boolean; note: "adult" | "clubOff" | "belowFloor" | "noGuardian" | "lockedByOther" | "offByMe" | "linked" | "defaultOn" | "defaultOff" | "on" | null } {
  if (!v || v.adult) return { show: false, checked: false, disabled: true, note: v?.adult ? "adult" : null };
  if (!v.clubEnabled) return { show: true, checked: false, disabled: true, note: "clubOff" };
  if (v.reason === "below_floor") return { show: true, checked: false, disabled: true, note: "belowFloor" };
  if (v.lockedByOther) return { show: true, checked: false, disabled: true, note: "lockedByOther" };
  // 109910: no family member of 24 h+ (not staff) yet: requests go to a parent.
  if (v.reason === "no_guardian") return { show: true, checked: false, disabled: true, note: "noGuardian" };
  const disabled = v.allowed ? !v.canTurnOff : !v.canTurnOn;
  const note = v.reason === "guardian_off" ? (v.offLinked ? "linked" : "offByMe") : v.reason === "default_on" ? "defaultOn" : v.reason === "default_off" ? "defaultOff" : v.allowed ? "on" : null;
  return { show: true, checked: v.allowed, disabled, note };
}

/**
 * Assisted form (admin): which guardians can be named. Never staff, never a
 * guardian who joined less than 24 hours ago; to switch it back ON after a
 * guardian switched it off, only that guardian ("most protective wins").
 */
export function selfBookingGuardians<G extends { profileId: string; name: string; tooNew: boolean; isStaff: boolean }>(
  guardians: G[], turnOn: boolean, offById: string | null,
): (G & { selectable: boolean })[] {
  return guardians.map((g) => ({ ...g, selectable: !g.isStaff && !g.tooNew && (!turnOn || !offById || g.profileId === offById) }));
}

/** Parse a monthly-limit input ("" = none). Money in major units, 2 decimals, 0..100000. */
export function parseLimit(raw: string): { ok: true; value: number | null } | { ok: false } {
  const s = raw.trim().replace(",", ".");
  if (s === "") return { ok: true, value: null };
  if (!/^\d{1,6}(\.\d{1,2})?$/.test(s)) return { ok: false };
  const n = Number(s);
  return n >= 0 && n <= 100000 ? { ok: true, value: n } : { ok: false };
}

export function requestPayPath(r: Pick<GuardianRequest, "status" | "items">): string | null {
  if (r.status !== "accepted") return null;
  const ids = [...new Set(r.items.map((i) => i.invoiceId).filter((x): x is string => typeof x === "string" && x.length > 0))];
  return ids.length === 1 ? `/parent/invoices/${ids[0]}` : ids.length > 1 ? "/parent/invoices" : null;
}
