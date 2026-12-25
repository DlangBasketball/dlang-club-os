"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { getPlatformAdmin } from "./auth";
import { LEAD_STATUSES, type LeadStatus } from "./leads-types";
import { friendlyError } from "./validation";
import type { ActionResult } from "./actions";
import { createAdminClient } from "@/lib/supabase/admin";
import { getStandaloneI18n } from "@/lib/i18n/messages";
import { tenantBaseUrl } from "@/lib/tenant/url";
import { PLATFORM_NAME } from "@/lib/brand";
import { buildDemoAccessDraft, demoSlugForSport, DRAFT_LOCALES, type DraftLocale } from "./demo-access";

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
  DEMO_MISSING: "No demo club found: run scripts/demo/seed-demo-clubs.sql on this project first.",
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

/**
 * "Send demo access": DRAFTS the e-mail for the operator to copy. Nothing is
 * sent and nothing is stored. Platform admin only; the lead is read under the
 * operator's session (RLS), the demo club and its admin login e-mail with the
 * service role after that check (demo clubs only: is_demo = true).
 */
export async function draftDemoAccess(leadId: string, locale: DraftLocale): Promise<{ ok: true; subject: string; body: string } | { ok: false; error: string }> {
  const db = await operatorClient();
  if (!db) return { ok: false, error: ERRORS.FORBIDDEN };
  if (!UUID_RE.test(leadId)) return { ok: false, error: ERRORS.NOT_FOUND };
  if (!(DRAFT_LOCALES as readonly string[]).includes(locale)) return { ok: false, error: ERRORS.INVALID_VALUE };
  const { data: lead } = await db.from("platform_leads").select("id, name, sport, anonymised_at").eq("id", leadId).maybeSingle();
  const l = lead as { id: string; name: string; sport: string | null; anonymised_at: string | null } | null;
  if (!l || l.anonymised_at) return { ok: false, error: ERRORS.NOT_FOUND };

  const svc = createAdminClient();
  const { data: org } = await svc.from("organizations").select("id, name, slug, custom_domain").eq("slug", demoSlugForSport(l.sport)).eq("is_demo", true).maybeSingle();
  const o = org as { id: string; name: string; slug: string; custom_domain: string | null } | null;
  if (!o) return { ok: false, error: ERRORS.DEMO_MISSING };
  const { data: login } = await svc.from("demo_logins").select("user_id").eq("org_id", o.id).eq("role", "admin").maybeSingle();
  const userId = (login as { user_id: string } | null)?.user_id ?? null;
  const loginEmail = userId ? (await svc.auth.admin.getUserById(userId)).data.user?.email ?? null : null;

  const { t } = getStandaloneI18n({ locale });
  const url = `${tenantBaseUrl({ slug: o.slug, customDomain: o.custom_domain })}/login`;
  return { ok: true, ...buildDemoAccessDraft({ t: (k, p) => t.dynamic(k, p), platform: PLATFORM_NAME, name: l.name, clubName: o.name, url, loginEmail }) };
}
