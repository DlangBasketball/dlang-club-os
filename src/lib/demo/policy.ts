/**
 * Demo sandbox clubs (roadmap N21): pure rules shared by the server guards
 * and the tests. A demo club (organizations.is_demo, platform operator only)
 * never sends real e-mail / push / SMS, never touches Stripe live mode, gets
 * no payment reminders and is left out of platform revenue / usage metrics.
 */

/** Live-mode Stripe secret or restricted key. */
export function isLiveStripeKey(key: string | null | undefined): boolean {
  return /^(sk|rk)_live_/.test((key ?? "").trim());
}

/** Test-mode Stripe secret or restricted key. */
export function isTestStripeKey(key: string | null | undefined): boolean {
  return /^(sk|rk)_test_/.test((key ?? "").trim());
}

/**
 * The Stripe key a club may use. A normal club uses the platform key as is.
 * A demo club only ever gets a TEST key: STRIPE_DEMO_SECRET_KEY when it is a
 * test key, else the platform key when that one is a test key, else nothing
 * (online payments look "not configured" in the demo). Never a live key.
 */
export function stripeKeyFor(input: { isDemo: boolean; mainKey: string | null | undefined; demoKey?: string | null }): string | null {
  const main = input.mainKey?.trim() || null;
  if (!input.isDemo) return main;
  const demo = input.demoKey?.trim() || null;
  if (isTestStripeKey(demo)) return demo;
  if (isTestStripeKey(main)) return main;
  return null;
}

/** Status written to email_logs for a message a demo club did not send. */
export const SUPPRESSED_DEMO = "suppressed (demo)";

/** Rows of a platform report without the demo clubs. */
export function withoutDemo<T>(rows: T[], demoIds: ReadonlySet<string>, orgOf: (row: T) => string | null | undefined): T[] {
  if (!demoIds.size) return rows;
  return rows.filter((r) => {
    const id = orgOf(r);
    return !(id && demoIds.has(id));
  });
}

/**
 * Org ids reserved for the seeded demo clubs (scripts/demo/seed-demo-clubs.sql):
 * 0de3<slot 1-9>000-0000-4000-a000-000000000000. Mirrors
 * public.is_reserved_demo_org_id(); only these orgs are ever reset.
 */
export function isReservedDemoOrgId(id: string): boolean {
  return /^0de3[1-9]000-0000-4000-a000-000000000000$/.test(id);
}
