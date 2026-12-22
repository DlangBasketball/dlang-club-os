import "server-only";
import { cache } from "react";
import { createAdminClient } from "@/lib/supabase/admin";
import { platformBillingEnabled } from "./billing-config";
import {
  applyAppFlag,
  fromEntitlementsRow,
  resolveOrgAccess,
  type BillingSource,
  type OrgBillingState,
  type OrgEntitlementsRow,
} from "./access";
import type { SubscriptionStatus } from "./types";

/**
 * THE billing gate for a club (roadmap N22). Every check (admin banner,
 * read-only guard in server actions, suspension screen) goes through
 * getOrgEntitlements(), which reads public.org_entitlements(org) — the same
 * function the database write guard uses — so app and database agree.
 *
 * The org id always comes from the server (session profile, the org owning a
 * public slug); never from the client. Reads use the service role (the RPC
 * accepts service callers), memoised per request.
 *
 * Fallback: until migration 20250420109600 is applied (deploy order), the RPC
 * is missing; the pure mirror resolveOrgAccess() is used with enforcement off,
 * so nothing is gated before the database is ready.
 */

type Rpc = (fn: string, args: Record<string, unknown>) => PromiseLike<{ data: unknown; error: { code?: string; message: string } | null }>;

async function loadState(orgId: string): Promise<OrgBillingState> {
  const db = createAdminClient() as unknown as { rpc: Rpc; from: (t: string) => unknown };
  const { data, error } = await db.rpc("org_entitlements", { p_org: orgId });
  if (!error) {
    const row = (Array.isArray(data) ? data[0] : data) as OrgEntitlementsRow | undefined;
    if (row) return fromEntitlementsRow(row);
  } else if (!["PGRST202", "42883"].includes(error.code ?? "")) {
    // Unknown failure: fail OPEN for access (never lock a club out on an
    // outage), the database guard still refuses writes it must refuse.
    console.error("[billing] org_entitlements failed:", error.message);
  }
  const admin = createAdminClient();
  const [{ data: sub }, { data: org }] = await Promise.all([
    admin.from("subscriptions" as never).select("*").eq("org_id", orgId).maybeSingle(),
    admin.from("organizations").select("id, suspended_at").eq("id", orgId).maybeSingle(),
  ]);
  const s = sub as {
    plan_code: string;
    status: SubscriptionStatus;
    billing_source?: BillingSource | null;
    trial_ends_at: string | null;
    current_period_end: string | null;
    past_due_since?: string | null;
    updated_at?: string | null;
  } | null;
  return resolveOrgAccess({
    orgId,
    suspendedAt: (org as { suspended_at: string | null } | null)?.suspended_at ?? null,
    sub: s,
    enforced: false,
  });
}

/** Billing state of a club, with the deployment flag applied. Memoised per request. */
export const getOrgEntitlements = cache(async (orgId: string): Promise<OrgBillingState> => {
  if (!platformBillingEnabled()) {
    // Flag off: no RPC, no gating, nothing changes for anyone.
    return applyAppFlag(
      resolveOrgAccess({ orgId, suspendedAt: null, sub: null, enforced: false }),
      false,
    );
  }
  return applyAppFlag(await loadState(orgId), true);
});

export class OrgReadOnlyError extends Error {
  constructor(public readonly orgId: string) {
    super("ORG_READ_ONLY");
    this.name = "OrgReadOnlyError";
  }
}

/** True when the club may create invoices, events and registrations now. */
export async function orgCanWrite(orgId: string | null | undefined): Promise<boolean> {
  if (!orgId) return true; // the action's own auth / tenant checks refuse the call
  return (await getOrgEntitlements(orgId)).canWrite;
}

/** Throws OrgReadOnlyError while the club is read-only or billing-suspended. */
export async function assertOrgWritable(orgId: string | null | undefined): Promise<void> {
  if (!(await orgCanWrite(orgId))) throw new OrgReadOnlyError(orgId!);
}

/** True for the database write guard's error (trigger billing_write_guard). */
export function isReadOnlyDbError(err: { message?: string } | null | undefined): boolean {
  return Boolean(err?.message && err.message.includes("ORG_READ_ONLY"));
}
