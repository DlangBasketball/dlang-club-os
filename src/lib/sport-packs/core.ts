import { DEFAULT_TERMINOLOGY } from "@/lib/tenant/defaults";
import { TERM_KEYS, type TermForms, type TermKey, type Terminology } from "@/lib/tenant/types";

/**
 * Sport packs (migration 20250420108600): versioned sport data in the
 * database. Pure helpers shared by the tenant shell, the data layer and tests
 * (no server imports, safe on the client).
 */

/** Terms a pack may set beyond the platform terminology keys. */
export const PACK_EXTRA_TERM_KEYS = ["group", "competition"] as const;
export type PackExtraTermKey = (typeof PACK_EXTRA_TERM_KEYS)[number];
export type PackTermKey = TermKey | PackExtraTermKey;

/** One pack term: catalog word (termPresets.<word>) + English forms. */
export type PackTermWord = { word: string; one: string; other: string };
export type PackTerms = Partial<Record<PackTermKey, PackTermWord>>;

/** Public-safe primary pack of an org (public.get_public_sport_pack). */
export type PublicSportPack = { code: string; version: number; terms: PackTerms };

const ALL_TERM_KEYS: readonly string[] = [...TERM_KEYS, ...PACK_EXTRA_TERM_KEYS];
const WORD_RE = /^[a-z][a-zA-Z0-9_]{1,39}$/;
const CODE_RE = /^[a-z][a-z0-9_]{1,31}$/;
const clean = (v: unknown): string | null => {
  if (typeof v !== "string") return null;
  const s = v.replace(/[<>{}]/g, "").trim().slice(0, 40);
  return s || null;
};

/** Validate the jsonb returned by get_public_sport_pack(); junk -> null. */
export function parsePublicSportPack(raw: unknown): PublicSportPack | null {
  if (!raw || typeof raw !== "object") return null;
  const o = raw as Record<string, unknown>;
  if (typeof o.code !== "string" || !CODE_RE.test(o.code)) return null;
  const version = Number(o.version);
  if (!Number.isInteger(version) || version < 1) return null;
  const terms: PackTerms = {};
  const src = (o.terms && typeof o.terms === "object" ? o.terms : {}) as Record<string, unknown>;
  for (const k of ALL_TERM_KEYS) {
    const t = src[k] as Record<string, unknown> | undefined;
    if (!t || typeof t !== "object") continue;
    const word = typeof t.word === "string" && WORD_RE.test(t.word) ? t.word : null;
    const one = clean(t.one);
    const other = clean(t.other);
    if (word && one && other) terms[k as PackTermKey] = { word, one, other };
  }
  return { code: o.code, version, terms };
}

const same = (a: TermForms, b: TermForms) => a.one === b.one && a.other === b.other;

/**
 * Effective terminology = platform defaults <- primary pack <- the club's own
 * words. A term the club renamed always wins; a term it left at the platform
 * default takes the pack's word. Packs that set no platform term (basketball)
 * return the input unchanged.
 */
export function applySportPackTerminology(org: Terminology, pack: PackTerms | null | undefined): Terminology {
  if (!pack) return org;
  let out: Terminology | null = null;
  for (const k of TERM_KEYS) {
    const w = pack[k];
    if (!w || !same(org[k], DEFAULT_TERMINOLOGY[k])) continue;
    out ??= { ...org };
    out[k] = { one: w.one, other: w.other };
  }
  return out ?? org;
}

type LabelTranslator = { has: (key: string) => boolean; dynamic: (key: string, values?: Record<string, string | number>, fallback?: string) => string; locale: string };

/**
 * Label of a pack row: the catalog entry when the catalog knows the key,
 * else the row's `labels` jsonb ({"fr": "...", "en": "..."}) for the UI
 * language, its base language, English, then the key itself. This is what
 * lets a pack added as data only (no deploy) still show readable labels.
 */
export function packLabel(t: LabelTranslator, labelKey: string, labels: unknown): string {
  if (labelKey && t.has(labelKey)) return t.dynamic(labelKey);
  const l = (labels && typeof labels === "object" ? labels : {}) as Record<string, unknown>;
  const loc = (t.locale || "en").toLowerCase();
  const pick = (k: string) => (typeof l[k] === "string" && (l[k] as string).trim() ? (l[k] as string) : null);
  return pick(loc) ?? pick(loc.split("-")[0]!) ?? pick("en") ?? labelKey;
}

/** Localised forms of a pack term word (termPresets.<word>), English fallback. */
export function packTermForms(t: LabelTranslator, w: PackTermWord): TermForms {
  const one = t.has(`termPresets.${w.word}.one`) ? t.dynamic(`termPresets.${w.word}.one`) : w.one;
  const other = t.has(`termPresets.${w.word}.other`) ? t.dynamic(`termPresets.${w.word}.other`) : w.other;
  return { one, other };
}

/** Legacy organizations.sport values -> pack code (mirror of public.sport_pack_code_for_sport). */
export function sportPackCodeForSport(sport: string | null | undefined): string | null {
  const s = (sport ?? "").trim().toLowerCase();
  const map: Record<string, string> = {
    basketball: "basketball", football: "football", soccer: "football", volleyball: "volleyball", handball: "handball",
    tennis: "tennis", swimming: "swimming", athletics: "athletics", track: "athletics", martial_arts: "martial_arts",
    "martial-arts": "martial_arts", gymnastics: "dance_gymnastics", dance: "dance_gymnastics", multi: "multi_sport",
    multi_sport: "multi_sport", school: "multi_sport",
  };
  return map[s] ?? null;
}

export const MAX_ORG_SPORT_PACKS = 10;
export const isPackCode = (v: string) => CODE_RE.test(v);
