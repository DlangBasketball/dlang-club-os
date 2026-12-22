"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getSessionUser } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";
import { createClient } from "@/lib/supabase/server";
import { invalidateTenantCache, tenantMatchesOrg } from "@/lib/tenant/server";
import { MAX_ORG_SPORT_PACKS, isPackCode } from "@/lib/sport-packs/core";

/**
 * Sport pack selection for the signed-in admin's club. The org is resolved
 * inside the RPCs from the session (current_org_id()); the RPCs re-check the
 * admin role, so these actions add only input validation and the tenant/host
 * match.
 */
export type SportPackActionResult = { ok: true; message: string } | { ok: false; error: string };

const code = z.string().trim().toLowerCase().refine(isPackCode);
const saveSchema = z.object({
  codes: z.array(code).min(1).max(MAX_ORG_SPORT_PACKS),
  primary: code,
});

function errorKey(message: string | undefined): string {
  const m = message ?? "";
  if (/NOT_AUTHORIZED|ORG_SUSPENDED|permission denied|row-level security/.test(m)) return "sportPacks.settings.errors.forbidden";
  if (/UNKNOWN_SPORT_PACK|SPORT_PACK_INACTIVE/.test(m)) return "sportPacks.settings.errors.unknown";
  if (/INVALID_PRIMARY_PACK/.test(m)) return "sportPacks.settings.errors.primary";
  if (/INVALID_SPORT_PACKS/.test(m)) return "sportPacks.settings.errors.count";
  return "sportPacks.settings.errors.generic";
}

async function admin() {
  const me = await getSessionUser();
  if (!me?.orgId || !me.roles.includes("admin") || !(await tenantMatchesOrg(me.orgId))) return null;
  return me;
}

function refresh() {
  invalidateTenantCache();
  revalidatePath("/", "layout");
}

export async function saveOrgSportPacks(input: { codes: string[]; primary: string }): Promise<SportPackActionResult> {
  const t = await getTranslations();
  if (!(await admin())) return { ok: false, error: t("sportPacks.settings.errors.forbidden") };
  const p = saveSchema.safeParse(input);
  if (!p.success) return { ok: false, error: t("sportPacks.settings.errors.count") };
  const codes = Array.from(new Set(p.data.codes));
  if (!codes.includes(p.data.primary)) return { ok: false, error: t("sportPacks.settings.errors.primary") };
  const sb = await createClient();
  const { error } = await sb.rpc("set_org_sport_packs", { p_codes: codes, p_primary: p.data.primary });
  if (error) return { ok: false, error: t.dynamic(errorKey(error.message)) };
  refresh();
  return { ok: true, message: t("sportPacks.settings.saved") };
}

export async function upgradeOrgSportPack(packCode: string): Promise<SportPackActionResult> {
  const t = await getTranslations();
  if (!(await admin())) return { ok: false, error: t("sportPacks.settings.errors.forbidden") };
  const p = code.safeParse(packCode);
  if (!p.success) return { ok: false, error: t("sportPacks.settings.errors.unknown") };
  const sb = await createClient();
  const { error } = await sb.rpc("upgrade_org_sport_pack", { p_code: p.data });
  if (error) return { ok: false, error: t.dynamic(errorKey(error.message)) };
  refresh();
  return { ok: true, message: t("sportPacks.settings.upgraded") };
}
