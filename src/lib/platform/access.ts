import type { SubscriptionStatus } from "./types";

/**
 * Billing access level of a club (pure, no I/O). Mirrors
 * public.org_billing_access() in migration 20250420109600; the database
 * function is THE source (read through public.org_entitlements), this mirror
 * serves tests and the fallback while the migration is not applied yet.
 *
 *   full       trial running, active, internal, or enforcement off
 *   grace      payment overdue for less than `graceDays`: full access + banner
 *   read_only  trial ended, canceled, or overdue for graceDays..suspendDays:
 *              data viewable and exportable, no new invoices, events or
 *              registrations
 *   suspended  overdue for suspendDays or more (or an operator suspension):
 *              admin area locked to billing and export; parents and coaches
 *              keep read access to their own data. Nothing is deleted.
 */

export type AccessLevel = "full" | "grace" | "read_only" | "suspended";
export type BillingSource = "stripe" | "manual" | "internal";
export type AccessReason =
  | "platform_suspended"
  | "no_subscription"
  | "internal"
  | "active"
  | "trial"
  | "trial_ended"
  | "past_due"
  | "canceled"
  | "incomplete_expired"
  | "paused";

export type OrgBillingState = {
  orgId: string;
  planCode: string | null;
  status: SubscriptionStatus | null;
  billingSource: BillingSource | null;
  trialEndsAt: string | null;
  trialDaysLeft: number | null;
  pastDueSince: string | null;
  graceEndsAt: string | null;
  suspendsAt: string | null;
  /** Enforcement switched on (DB setting and, in the app, PLATFORM_BILLING_ENABLED). */
  enforced: boolean;
  access: AccessLevel;
  reason: AccessReason;
  canWrite: boolean;
};

export type AccessInput = {
  orgId: string;
  suspendedAt: string | null;
  sub: {
    plan_code: string;
    status: SubscriptionStatus;
    billing_source?: BillingSource | null;
    trial_ends_at: string | null;
    current_period_end: string | null;
    past_due_since?: string | null;
    updated_at?: string | null;
  } | null;
  enforced: boolean;
  graceDays?: number;
  suspendDays?: number;
};

export const DEFAULT_GRACE_DAYS = 14;
export const DEFAULT_SUSPEND_DAYS = 60;
const DAY = 86_400_000;

export function resolveOrgAccess(input: AccessInput, now: Date = new Date()): OrgBillingState {
  const { sub } = input;
  const graceDays = input.graceDays ?? DEFAULT_GRACE_DAYS;
  const suspendDays = input.suspendDays ?? DEFAULT_SUSPEND_DAYS;
  const t = now.getTime();

  let since: number | null = null;
  if (sub && (sub.status === "past_due" || sub.status === "unpaid")) {
    const periodEnd = sub.current_period_end ? Math.min(new Date(sub.current_period_end).getTime(), t) : null;
    since = sub.past_due_since
      ? new Date(sub.past_due_since).getTime()
      : (periodEnd ?? (sub.updated_at ? new Date(sub.updated_at).getTime() : t));
  }

  let access: AccessLevel;
  let reason: AccessReason;
  if (input.suspendedAt) {
    access = "suspended";
    reason = "platform_suspended";
  } else if (!sub) {
    access = "full";
    reason = "no_subscription";
  } else if (sub.billing_source === "internal") {
    access = "full";
    reason = "internal";
  } else if (sub.status === "active") {
    access = "full";
    reason = "active";
  } else if (sub.status === "trialing" || sub.status === "incomplete") {
    const running = !sub.trial_ends_at || new Date(sub.trial_ends_at).getTime() > t;
    access = running ? "full" : "read_only";
    reason = running ? "trial" : "trial_ended";
  } else if (sub.status === "past_due" || sub.status === "unpaid") {
    const s = since ?? t;
    access = t < s + graceDays * DAY ? "grace" : t < s + suspendDays * DAY ? "read_only" : "suspended";
    reason = "past_due";
  } else {
    access = "read_only";
    reason = sub.status as AccessReason;
  }
  if (!input.enforced && reason !== "platform_suspended") access = "full";

  const trialEndsAt = sub?.status === "trialing" ? sub.trial_ends_at : null;
  const trialDaysLeft = trialEndsAt ? Math.max(0, Math.ceil((new Date(trialEndsAt).getTime() - t) / DAY)) : null;
  const iso = (ms: number | null) => (ms === null ? null : new Date(ms).toISOString());

  return {
    orgId: input.orgId,
    planCode: sub?.plan_code ?? null,
    status: sub?.status ?? null,
    billingSource: sub ? (sub.billing_source ?? "stripe") : null,
    trialEndsAt,
    trialDaysLeft,
    pastDueSince: iso(since),
    graceEndsAt: iso(since === null ? null : since + graceDays * DAY),
    suspendsAt: iso(since === null ? null : since + suspendDays * DAY),
    enforced: input.enforced,
    access,
    reason,
    canWrite: access === "full" || access === "grace",
  };
}

/** Row of public.org_entitlements() -> OrgBillingState. */
export type OrgEntitlementsRow = {
  org_id: string;
  plan_code: string | null;
  status: SubscriptionStatus | null;
  billing_source: BillingSource | null;
  trial_ends_at: string | null;
  trial_days_left: number | null;
  past_due_since: string | null;
  grace_ends_at: string | null;
  suspends_at: string | null;
  enforced: boolean;
  access: AccessLevel;
  reason: AccessReason;
  can_write: boolean;
  live: boolean;
};

export function fromEntitlementsRow(r: OrgEntitlementsRow): OrgBillingState {
  return {
    orgId: r.org_id,
    planCode: r.plan_code,
    status: r.status,
    billingSource: r.billing_source,
    trialEndsAt: r.trial_ends_at,
    trialDaysLeft: r.trial_days_left,
    pastDueSince: r.past_due_since,
    graceEndsAt: r.grace_ends_at,
    suspendsAt: r.suspends_at,
    enforced: r.enforced,
    access: r.access,
    reason: r.reason,
    canWrite: r.can_write,
  };
}

/**
 * The app-side switch: with PLATFORM_BILLING_ENABLED off the deployment
 * behaves exactly as before (no banners, no gating), whatever the database
 * says; an operator suspension still applies (it predates billing).
 */
export function applyAppFlag(state: OrgBillingState, appEnabled: boolean): OrgBillingState {
  if (appEnabled || state.reason === "platform_suspended") return state;
  return { ...state, enforced: false, access: "full", canWrite: true };
}

export type BannerKind = "trial" | "past_due" | "read_only" | "suspended" | null;

/** Which banner the admin shell shows (null = none). */
export function bannerFor(state: OrgBillingState): BannerKind {
  if (!state.enforced || state.reason === "platform_suspended") return null;
  if (state.access === "suspended") return "suspended";
  if (state.access === "read_only") return "read_only";
  if (state.access === "grace") return "past_due";
  if (state.reason === "trial") return "trial";
  return null;
}
