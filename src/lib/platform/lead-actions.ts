"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { getPlatformAdmin } from "./auth";
import { LEAD_STATUSES, type LeadStatus } from "./leads-types";
import { friendlyError } from "./validation";
import type { ActionResult } from "./actions";

/**
 * Leads inbox and signup switch (platform console). Each action re-checks the
 * platform admin server-side, then calls a SECURITY DEFINER RPC under the
 * caller's own session that checks is_platform_admin() again in the database
 * (migration 20250420109000). No service-role key. Every change is audited in
 * platform_audit_log by the database.
 */

const ERRORS: Record<string, string> = {
  FORBIDDEN: "You are not allowed to do that.",
  NOT_FOUND: "Lead not found.",
  INVALID_STATUS: "Invalid status.",
  INVALID_MODE: "Invalid action.",
  INVALID_VALUE: "Invalid value.",
};

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function operatorClient() {
  if (!(await getPlatformAdmin())) return null;
  return createClient();
}

export async function setLeadStatus(leadId: string, status: LeadStatus): Promise<ActionResult> {
  const db = await operatorClient();
  if (!db) return { ok: false, error: ERRORS.FORBIDDEN };
  if (!UUID_RE.test(leadId)) return { ok: false, error: ERRORS.NOT_FOUND };
  if (!(LEAD_STATUSES as readonly string[]).includes(status)) return { ok: false, error: ERRORS.INVALID_STATUS };
  const { error } = await db.rpc("platform_lead_set_status", { p_lead: leadId, p_status: status });
  if (error) return { ok: false, error: friendlyError(error.message, ERRORS) };
  revalidatePath("/platform/leads");
  return { ok: true, message: "Status updated" };
}

export async function eraseLead(leadId: string, mode: "delete" | "anonymise"): Promise<ActionResult> {
  const db = await operatorClient();
  if (!db) return { ok: false, error: ERRORS.FORBIDDEN };
  if (!UUID_RE.test(leadId)) return { ok: false, error: ERRORS.NOT_FOUND };
  if (mode !== "delete" && mode !== "anonymise") return { ok: false, error: ERRORS.INVALID_MODE };
  const { error } = await db.rpc("platform_lead_erase", { p_lead: leadId, p_mode: mode });
  if (error) return { ok: false, error: friendlyError(error.message, ERRORS) };
  revalidatePath("/platform/leads");
  return { ok: true, message: mode === "delete" ? "Lead deleted" : "Lead anonymised" };
}

export async function setPublicSignup(enabled: boolean): Promise<ActionResult> {
  const db = await operatorClient();
  if (!db) return { ok: false, error: ERRORS.FORBIDDEN };
  if (typeof enabled !== "boolean") return { ok: false, error: ERRORS.INVALID_VALUE };
  const { data, error } = await db.rpc("platform_set_public_signup", { p_enabled: enabled });
  if (error) return { ok: false, error: friendlyError(error.message, ERRORS) };
  revalidatePath("/platform/leads");
  revalidatePath("/signup");
  return { ok: true, message: data ? "Public signup is open" : "Public signup is closed" };
}
