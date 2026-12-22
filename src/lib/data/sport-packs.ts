import "server-only";
import { cache } from "react";
import { getSessionUser } from "@/lib/auth/get-user";
import { createClient } from "@/lib/supabase/server";
import { getTranslations } from "@/lib/i18n/server";
import { TERM_KEYS, type TermForms } from "@/lib/tenant/types";
import {
  PACK_EXTRA_TERM_KEYS,
  packLabel,
  packTermForms,
  type PackTermKey,
} from "@/lib/sport-packs/core";

/*
 * Sport packs, server-side reads (migration 20250420108600).
 *
 *   listSportPackCatalogue()  latest active version of every pack (settings, signup)
 *   getOrgSportPacks()        the signed-in user's club selection (RLS: own org only)
 *   getSportPackDetail()      one pack version with every child list, labels resolved
 *   getOrgSportProfile()      the club's primary pack detail + its terms
 *
 * Reads go through the caller's session: the catalogue is readable by every
 * signed-in user, org_sport_packs only for the caller's own org. The org id
 * never comes from the client.
 */

export type SportPackSummary = {
  code: string;
  version: number;
  name: string;
  description: string | null;
  kind: "team" | "individual" | "multi";
  resultFormat: string;
  hasPositions: boolean;
  sortOrder: number;
};

export type OrgSportPack = {
  code: string;
  version: number;
  isPrimary: boolean;
  latestVersion: number | null;
  upgradeAvailable: boolean;
};

export type LabelledItem = { key: string; label: string };
export type SportPackDetail = SportPackSummary & {
  positions: LabelledItem[];
  stats: (LabelledItem & { valueType: string; aggregation: string; unit: string | null })[];
  sessionTypes: (LabelledItem & { isCompetition: boolean; defaultDurationMin: number | null })[];
  rubric: {
    scale: LabelledItem[];
    skills: (LabelledItem & { category: string; categoryLabel: string; skillTagCategory: string | null })[];
  };
  seasonPhases: (LabelledItem & { startMonth: number; endMonth: number })[];
  events: (LabelledItem & { measure: string; distanceM: number | null })[];
  levels: LabelledItem[];
  /** Pack terms in the UI language (platform term keys + group / competition). */
  terms: Partial<Record<PackTermKey, TermForms>>;
};

type PackRow = {
  id: string; code: string; version: number; name_key: string; description_key: string | null; labels: unknown;
  kind: SportPackSummary["kind"]; result_format: string; has_positions: boolean; sort_order: number; is_active: boolean;
  rubric_scale_min: number; rubric_scale_max: number; rubric_scale_key: string;
};
type ChildRow = { key: string; label_key: string; labels: unknown; sort_order: number };

type T = Awaited<ReturnType<typeof getTranslations>>;
function nameLabels(labels: unknown, field: "name" | "description"): Record<string, string> {
  const out: Record<string, string> = {};
  if (!labels || typeof labels !== "object") return out;
  for (const [loc, v] of Object.entries(labels as Record<string, unknown>)) {
    const s = v && typeof v === "object" ? (v as Record<string, unknown>)[field] : null;
    if (typeof s === "string") out[loc] = s;
  }
  return out;
}
function summary(t: T, r: PackRow): SportPackSummary {
  return {
    code: r.code,
    version: r.version,
    name: packLabel(t, r.name_key, nameLabels(r.labels, "name")),
    description: r.description_key ? packLabel(t, r.description_key, nameLabels(r.labels, "description")) : null,
    kind: r.kind,
    resultFormat: r.result_format,
    hasPositions: r.has_positions,
    sortOrder: r.sort_order,
  };
}
const PACK_COLS = "id,code,version,name_key,description_key,labels,kind,result_format,has_positions,sort_order,is_active,rubric_scale_min,rubric_scale_max,rubric_scale_key";

/** Latest active version of every pack, in catalogue order. */
export const listSportPackCatalogue = cache(async (): Promise<SportPackSummary[]> => {
  const [sb, t] = await Promise.all([createClient(), getTranslations()]);
  const { data, error } = await sb.from("sport_packs").select(PACK_COLS).eq("is_active", true).order("sort_order").order("version", { ascending: false });
  if (error || !data) return [];
  const latest = new Map<string, PackRow>();
  for (const r of data as unknown as PackRow[]) if (!latest.has(r.code)) latest.set(r.code, r);
  return Array.from(latest.values()).map((r) => summary(t, r));
});

/** The signed-in user's club selection; [] when signed out or without a club. */
export const getOrgSportPacks = cache(async (): Promise<OrgSportPack[]> => {
  const me = await getSessionUser();
  if (!me?.orgId) return [];
  const sb = await createClient();
  const [{ data: rows }, { data: packs }] = await Promise.all([
    sb.from("org_sport_packs").select("pack_code,pack_version,is_primary").eq("org_id", me.orgId),
    sb.from("sport_packs").select("code,version").eq("is_active", true),
  ]);
  const latest = new Map<string, number>();
  for (const p of (packs ?? []) as { code: string; version: number }[]) latest.set(p.code, Math.max(latest.get(p.code) ?? 0, p.version));
  return ((rows ?? []) as { pack_code: string; pack_version: number; is_primary: boolean }[])
    .map((r) => {
      const lv = latest.get(r.pack_code) ?? null;
      return { code: r.pack_code, version: r.pack_version, isPrimary: r.is_primary, latestVersion: lv, upgradeAvailable: lv !== null && lv > r.pack_version };
    })
    .sort((a, b) => Number(b.isPrimary) - Number(a.isPrimary) || a.code.localeCompare(b.code));
});

/** One pack version with every list, labels in the UI language. Null when unknown. */
export const getSportPackDetail = cache(async (code: string, version: number): Promise<SportPackDetail | null> => {
  const [sb, t] = await Promise.all([createClient(), getTranslations()]);
  const { data: p } = await sb.from("sport_packs").select(PACK_COLS).eq("code", code).eq("version", version).maybeSingle();
  if (!p) return null;
  const pack = p as unknown as PackRow;
  const base = "key,label_key,labels,sort_order";
  const q = <R,>(table: string, cols: string) =>
    sb.from(table as "sport_pack_positions").select(cols).eq("pack_id", pack.id).order("sort_order") as unknown as PromiseLike<{ data: R[] | null }>;
  const [pos, stats, sessions, skills, phases, events, levels, terms] = await Promise.all([
    q<ChildRow>("sport_pack_positions", base),
    q<ChildRow & { value_type: string; aggregation: string; unit: string | null }>("sport_pack_stats", `${base},value_type,aggregation,unit`),
    q<ChildRow & { is_competition: boolean; default_duration_min: number | null }>("sport_pack_session_types", `${base},is_competition,default_duration_min`),
    q<ChildRow & { category: string; skill_tag_category: string | null }>("sport_pack_rubric_skills", `${base},category,skill_tag_category`),
    q<ChildRow & { start_month: number; end_month: number }>("sport_pack_season_phases", `${base},start_month,end_month`),
    q<ChildRow & { measure: string; distance_m: number | null }>("sport_pack_events", `${base},measure,distance_m`),
    q<ChildRow>("sport_pack_levels", base),
    sb.from("sport_pack_terms").select("term_key,word_key,one_en,other_en").eq("pack_id", pack.id) as unknown as PromiseLike<{
      data: { term_key: string; word_key: string; one_en: string; other_en: string }[] | null;
    }>,
  ]);
  const item = (r: ChildRow): LabelledItem => ({ key: r.key, label: packLabel(t, r.label_key, r.labels) });
  const scale: LabelledItem[] = [];
  for (let n = pack.rubric_scale_min; n <= pack.rubric_scale_max; n++) {
    scale.push({ key: String(n), label: packLabel(t, `${pack.rubric_scale_key}.${n}`, { en: String(n) }) });
  }
  const termOut: Partial<Record<PackTermKey, TermForms>> = {};
  const known: readonly string[] = [...TERM_KEYS, ...PACK_EXTRA_TERM_KEYS];
  for (const r of terms.data ?? []) {
    if (!known.includes(r.term_key)) continue;
    termOut[r.term_key as PackTermKey] = packTermForms(t, { word: r.word_key, one: r.one_en, other: r.other_en });
  }
  return {
    ...summary(t, pack),
    positions: (pos.data ?? []).map(item),
    stats: (stats.data ?? []).map((r) => ({ ...item(r), valueType: r.value_type, aggregation: r.aggregation, unit: r.unit })),
    sessionTypes: (sessions.data ?? []).map((r) => ({ ...item(r), isCompetition: r.is_competition, defaultDurationMin: r.default_duration_min })),
    rubric: {
      scale,
      skills: (skills.data ?? []).map((r) => ({
        ...item(r),
        category: r.category,
        categoryLabel: packLabel(t, `sportPacks.skillCategories.${r.category}`, { en: r.category }),
        skillTagCategory: r.skill_tag_category,
      })),
    },
    seasonPhases: (phases.data ?? []).map((r) => ({ ...item(r), startMonth: r.start_month, endMonth: r.end_month })),
    events: (events.data ?? []).map((r) => ({ ...item(r), measure: r.measure, distanceM: r.distance_m })),
    levels: (levels.data ?? []).map(item),
    terms: termOut,
  };
});

/**
 * The club's primary pack (detail) and the words its pages should use for
 * group ("Team", "Squad", "Class") and competition ("Game", "Match", "Meet").
 * Null without a club or a primary pack: callers fall back to the generic labels.
 */
export async function getOrgSportProfile(): Promise<{ pack: SportPackDetail; packs: OrgSportPack[] } | null> {
  const packs = await getOrgSportPacks();
  const primary = packs.find((p) => p.isPrimary);
  if (!primary) return null;
  const pack = await getSportPackDetail(primary.code, primary.version);
  return pack ? { pack, packs } : null;
}

