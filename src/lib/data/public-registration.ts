import { cache } from "react";
import { createAdminClient } from "@/lib/supabase/admin";
import { getTenant } from "@/lib/tenant/server";
import { hostPinnedOrgId } from "@/lib/tenant/public-scope";
import { campOpenFromEditions, type EditionStatus } from "@/lib/camps/logic";
import { campsAdminDb } from "@/lib/camps/db";
import { consentRequired } from "@/lib/consents/media";

export type PublicProgram = {
  id: string;
  orgId: string;
  slug: string;
  name: string;
  kind: string;
  description: string | null;
  priceChf: number;
  location: string | null;
  startsOn: string | null;
  endsOn: string | null;
};

export type PublicConsent = { key: string; title: string; version: number; required: boolean };

export type PublicRegistrationData = {
  program: PublicProgram;
  consents: PublicConsent[];
  siblingDiscountPct: number;
};

/**
 * Loads everything the public registration page needs. Uses the service-role
 * client (server-only) and only ever returns a program that is public + active,
 * so RLS doesn't need to be widened for anonymous visitors.
 */
export const getPublicProgram = cache(loadPublicProgram);

async function loadPublicProgram(slug: string): Promise<PublicRegistrationData | null> {
  const supabase = createAdminClient();

  // WEB-27: on a club host only that club's programmes are found (slugs are unique per club, not platform-wide).
  const pinned = hostPinnedOrgId(await getTenant());
  let q = supabase
    .from("programs")
    .select("id,org_id,slug,name,kind,description,price_chf,location,starts_on,ends_on,is_public,is_active,registration_opens_at,registration_closes_at")
    .eq("slug", slug)
    .eq("is_public", true)
    .eq("is_active", true);
  if (pinned) q = q.eq("org_id", pinned);
  const { data: program } = await q.maybeSingle();
  if (!program) return null;
  // Outside the programme's registration window the page is not offered.
  // WEB-09: a camp with weeks stays open while any week is open, whatever the programme's own close date says.
  const now = Date.now();
  let campOpen: boolean | null = null;
  if (program.kind === "camp") {
    const { data: eds } = await campsAdminDb()
      .from("camp_editions")
      .select("status,starts_on,ends_on,registration_opens_at,registration_closes_at")
      .eq("org_id", program.org_id)
      .eq("program_id", program.id)
      .eq("status", "published")
      .is("archived_at", null);
    campOpen = campOpenFromEditions(
      ((eds ?? []) as { status: string; starts_on: string; ends_on: string; registration_opens_at: string | null; registration_closes_at: string | null }[]).map((e) => ({
        status: e.status as EditionStatus, startsOn: e.starts_on, endsOn: e.ends_on,
        registrationOpensAt: e.registration_opens_at, registrationClosesAt: e.registration_closes_at,
      })),
      new Date(now),
    );
  }
  if (campOpen === false) return null;
  const w = program as { registration_opens_at?: string | null; registration_closes_at?: string | null };
  if (campOpen === null && ((w.registration_opens_at && now < Date.parse(w.registration_opens_at)) || (w.registration_closes_at && now >= Date.parse(w.registration_closes_at)))) return null;

  const [{ data: forms }, { data: settings }] = await Promise.all([
    supabase
      .from("consent_forms")
      .select("key,title,version,is_required")
      .eq("org_id", program.org_id)
      .eq("is_active", true)
      .order("version", { ascending: false }),
    supabase.from("app_settings").select("settings").eq("org_id", program.org_id).maybeSingle(),
  ]);

  // keep latest version per key
  const byKey = new Map<string, PublicConsent>();
  for (const f of forms ?? []) {
    if (!byKey.has(f.key)) byKey.set(f.key, { key: f.key, title: f.title, version: f.version, required: consentRequired(f.key, f.is_required) });
  }

  const raw = (settings?.settings ?? {}) as Record<string, unknown>;
  const pct = Number(raw.sibling_discount_pct ?? 10);

  return {
    program: {
      id: program.id,
      orgId: program.org_id,
      slug: program.slug ?? slug,
      name: program.name,
      kind: program.kind,
      description: program.description,
      priceChf: Number(program.price_chf ?? 0),
      location: program.location,
      startsOn: program.starts_on,
      endsOn: program.ends_on,
    },
    consents: Array.from(byKey.values()),
    siblingDiscountPct: Number.isFinite(pct) ? pct : 10,
  };
}
