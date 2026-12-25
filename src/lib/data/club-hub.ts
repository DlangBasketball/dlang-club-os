import "server-only";
import { cache } from "react";
import { createAdminClient } from "@/lib/supabase/admin";
import { campsAdminDb } from "@/lib/camps/db";
import { editionBookable, isRegistrationOpen, type EditionStatus } from "@/lib/camps/logic";

/**
 * Public club hub reads (no session). Service-role client, so every query is
 * pinned to the org resolved server-side from the request host and returns
 * only public, published, open-for-registration programme fields. No personal
 * data (no coaches, rosters, athletes or families).
 */

export type HubCamp = {
  slug: string;
  name: string;
  description: string | null;
  price: number;
  location: string | null;
  startsOn: string | null;
  endsOn: string | null;
};

export const HUB_CAMP_LIMIT = 24;

type Row = {
  id?: string;
  slug: string | null;
  name: string;
  description: string | null;
  price_chf: number | string | null;
  location: string | null;
  starts_on: string | null;
  ends_on: string | null;
  registration_opens_at?: string | null;
  registration_closes_at?: string | null;
};

/** A week of the camp as the hub sees it: bookable = price option + age group (OPS-13). */
export type HubWeek = {
  status: EditionStatus; startsOn: string; endsOn: string;
  registrationOpensAt: string | null; registrationClosesAt: string | null; bookable: boolean;
};

/**
 * Pure filter: open registration window and not yet finished (dates as YYYY-MM-DD).
 * WEB-09: when the camp has published weeks, it is open while ANY bookable
 * week is open and not finished; the programme's own window (often the first
 * week's close date) no longer hides the later weeks.
 */
export function isOpenCamp(r: Row, now: number, today: string, weeks?: HubWeek[] | null): boolean {
  if (!r.slug) return false;
  const published = (weeks ?? []).filter((w) => w.status === "published");
  if (published.length) {
    const at = new Date(now);
    return published.some((w) => w.bookable && w.endsOn >= today && isRegistrationOpen(w, at));
  }
  if (r.registration_opens_at && now < Date.parse(r.registration_opens_at)) return false;
  if (r.registration_closes_at && now >= Date.parse(r.registration_closes_at)) return false;
  const last = r.ends_on ?? r.starts_on;
  if (last && last < today) return false;
  return true;
}

export const getHubCamps = cache(async (orgId: string): Promise<HubCamp[]> => {
  try {
    const supabase = createAdminClient();
    const { data, error } = await supabase
      .from("programs")
      .select("id,slug,name,description,price_chf,location,starts_on,ends_on,registration_opens_at,registration_closes_at")
      .eq("org_id", orgId)
      .eq("kind", "camp")
      .eq("is_public", true)
      .eq("is_active", true)
      .not("slug", "is", null)
      .order("starts_on", { ascending: true, nullsFirst: false })
      .limit(HUB_CAMP_LIMIT * 2);
    if (error || !data) return [];
    const now = Date.now();
    const today = new Date(now).toISOString().slice(0, 10);
    const rows = data as unknown as (Row & { id: string })[];
    const weeks = await hubWeeks(orgId, rows.map((r) => r.id), today);
    return rows
      .filter((r) => isOpenCamp(r, now, today, weeks.get(r.id)))
      .slice(0, HUB_CAMP_LIMIT)
      .map((r) => ({
        slug: r.slug!,
        name: r.name,
        description: r.description,
        price: Number(r.price_chf ?? 0),
        location: r.location,
        startsOn: r.starts_on,
        endsOn: r.ends_on,
      }));
  } catch {
    return [];
  }
});

/** Published, unfinished weeks per camp with their bookability (org-pinned, no personal data). */
async function hubWeeks(orgId: string, ids: string[], today: string): Promise<Map<string, HubWeek[]>> {
  const out = new Map<string, HubWeek[]>();
  if (!ids.length) return out;
  const supabase = campsAdminDb();
  const [{ data: eds }, { data: opts }, { data: groups }] = await Promise.all([
    supabase.from("camp_editions").select("id,program_id,status,starts_on,ends_on,registration_opens_at,registration_closes_at")
      .eq("org_id", orgId).in("program_id", ids).eq("status", "published").is("archived_at", null).gte("ends_on", today),
    supabase.from("camp_price_options").select("program_id,edition_id").eq("org_id", orgId).in("program_id", ids).eq("is_active", true),
    supabase.from("camp_age_groups").select("program_id").eq("org_id", orgId).in("program_id", ids).eq("is_active", true),
  ]);
  type E = { id: string; program_id: string; status: string; starts_on: string; ends_on: string; registration_opens_at: string | null; registration_closes_at: string | null };
  for (const e of (eds ?? []) as unknown as E[]) {
    const options = ((opts ?? []) as { program_id: string; edition_id: string | null }[]).filter((o) => o.program_id === e.program_id).map((o) => ({ editionId: o.edition_id }));
    const ageGroups = ((groups ?? []) as { program_id: string }[]).filter((g) => g.program_id === e.program_id).map(() => ({ isActive: true }));
    const list = out.get(e.program_id) ?? [];
    list.push({
      status: e.status as EditionStatus, startsOn: e.starts_on, endsOn: e.ends_on,
      registrationOpensAt: e.registration_opens_at, registrationClosesAt: e.registration_closes_at,
      bookable: editionBookable(e.id, options, ageGroups),
    });
    out.set(e.program_id, list);
  }
  return out;
}
