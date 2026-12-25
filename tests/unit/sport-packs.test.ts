import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import {
  applySportPackTerminology,
  packLabel,
  packTermForms,
  parsePublicSportPack,
  sportPackCodeForSport,
} from "@/lib/sport-packs/core";
import { rowToTenant } from "@/lib/tenant/normalize";
import { localizeTerminology, normalizeTerminology } from "@/lib/tenant/terms";
import { DEFAULT_TERMINOLOGY } from "@/lib/tenant/defaults";
import { createTranslator, mergeCatalogs } from "@/lib/i18n/translator";
import type { PublicTenantRow } from "@/lib/tenant/types";
import en from "@/messages/en.json";
import fr from "@/messages/fr.json";
import de from "@/messages/de.json";
import it_ from "@/messages/it.json";
import es from "@/messages/es.json";

const sql = readFileSync(path.resolve(__dirname, "../../supabase/migrations/20250420108600_sport_packs.sql"), "utf8");
const CATALOGS = { en, fr, de, it: it_, es } as Record<string, unknown>;

function lookup(cat: unknown, key: string): unknown {
  let o: unknown = cat;
  for (const p of key.split(".")) o = o && typeof o === "object" ? (o as Record<string, unknown>)[p] : undefined;
  return o;
}

// get_public_sport_pack() output for the seeded basketball / football packs.
const BASKETBALL = { code: "basketball", version: 1, terms: { group: { word: "team", one: "Team", other: "Teams" }, competition: { word: "game", one: "Game", other: "Games" } } };
const FOOTBALL = {
  code: "football",
  version: 1,
  terms: {
    athlete: { word: "player", one: "Player", other: "Players" },
    program: { word: "team", one: "Team", other: "Teams" },
    group: { word: "team", one: "Team", other: "Teams" },
    competition: { word: "match", one: "Match", other: "Matches" },
  },
};

const dlangRow = (terminology: unknown, sport_pack?: unknown): PublicTenantRow => ({
  id: "00000000-0000-0000-0000-000000000001",
  slug: "dlang",
  name: "Synthetic Basketball Club",
  custom_domain: null,
  branding: {},
  terminology,
  sport: "basketball",
  country: "CH",
  default_locale: "fr",
  supported_locales: ["fr", "en", "de"],
  currency: "CHF",
  timezone: "Europe/Zurich",
  status: "active",
  sport_pack,
});

describe("basketball regression: DLang output stays identical", () => {
  for (const terminology of [{}, { athlete: { one: "Player", other: "Players" } }, { program: "Team", session: "Practice" }]) {
    it(`terminology ${JSON.stringify(terminology)}`, () => {
      const before = rowToTenant(dlangRow(terminology), "default");
      const after = rowToTenant(dlangRow(terminology, BASKETBALL), "default");
      expect(after.terminology).toEqual(before.terminology);
      expect(after.sportPack).toEqual({ code: "basketball", version: 1 });
      const { sportPack: _a, ...restAfter } = after;
      const { sportPack: _b, ...restBefore } = before;
      expect(restAfter).toEqual(restBefore);
      // Localised (what the shell renders) is identical too.
      for (const loc of ["fr", "de", "it", "en"] as const) {
        const t = createTranslator(loc, mergeCatalogs(en, CATALOGS[loc] as typeof en));
        expect(localizeTerminology(after.terminology, t)).toEqual(localizeTerminology(before.terminology, t));
      }
    });
  }

  it("the seeded basketball pack sets no platform term", () => {
    const block = sql.slice(sql.indexOf("-- basketball v1"), sql.indexOf("-- football v1"));
    const terms = block.slice(block.indexOf("insert into public.sport_pack_terms"));
    const keys = [...terms.matchAll(/\('([a-z]+)', '[a-z]+', '[^']+', '[^']+'\)/g)].map((m) => m[1]).sort();
    expect(keys).toEqual(["competition", "group"]);
  });

  it("basketball positions reuse the participant position labels", () => {
    const block = sql.slice(sql.indexOf("-- basketball v1"), sql.indexOf("-- football v1"));
    const keys = [...block.matchAll(/'participants\.positions\.([a-z_]+)'/g)].map((m) => m[1]);
    expect(keys).toEqual(["point_guard", "shooting_guard", "small_forward", "power_forward", "center"]);
  });
});

describe("pack terminology", () => {
  it("fills terms the club left at the default", () => {
    const out = applySportPackTerminology(DEFAULT_TERMINOLOGY, FOOTBALL.terms);
    expect(out.athlete).toEqual({ one: "Player", other: "Players" });
    expect(out.program).toEqual({ one: "Team", other: "Teams" });
    expect(out.coach).toEqual(DEFAULT_TERMINOLOGY.coach);
  });

  it("never overrides the club's own words", () => {
    const org = normalizeTerminology({ athlete: { one: "Baller", other: "Ballers" } });
    const out = applySportPackTerminology(org, FOOTBALL.terms);
    expect(out.athlete).toEqual({ one: "Baller", other: "Ballers" });
    expect(out.program).toEqual({ one: "Team", other: "Teams" });
  });

  it("no pack: input returned unchanged", () => {
    expect(applySportPackTerminology(DEFAULT_TERMINOLOGY, null)).toBe(DEFAULT_TERMINOLOGY);
  });

  it("pack words are localised by the shell (fr, de)", () => {
    const tenant = rowToTenant({ ...dlangRow({}, FOOTBALL), sport: "football" }, "subdomain");
    const tfr = createTranslator("fr", mergeCatalogs(en, fr as typeof en));
    expect(localizeTerminology(tenant.terminology, tfr).athlete.one).toBe("Joueur");
    const tde = createTranslator("de", mergeCatalogs(en, de as typeof en));
    const swim = applySportPackTerminology(DEFAULT_TERMINOLOGY, { athlete: { word: "swimmer", one: "Swimmer", other: "Swimmers" } });
    expect(localizeTerminology(swim, tde).athlete.one).toBe("Schwimmer");
  });

  it("extra terms (competition) resolve through termPresets", () => {
    const t = createTranslator("it", mergeCatalogs(en, it_ as typeof en));
    expect(packTermForms(t, FOOTBALL.terms.competition)).toEqual({ one: "Incontro", other: "Incontri" });
    expect(packTermForms(t, { word: "unknownword", one: "Bout", other: "Bouts" })).toEqual({ one: "Bout", other: "Bouts" });
  });

  it("parsePublicSportPack rejects junk and sanitises words", () => {
    expect(parsePublicSportPack(null)).toBeNull();
    expect(parsePublicSportPack({ code: "Bad Code", version: 1 })).toBeNull();
    expect(parsePublicSportPack({ code: "football", version: 0 })).toBeNull();
    const p = parsePublicSportPack({ code: "football", version: 2, terms: { athlete: { word: "player", one: "<b>Player</b>", other: "Players" }, bogus: { word: "x", one: "y", other: "z" } } });
    expect(p?.terms.athlete?.one).toBe("bPlayer/b");
    expect(Object.keys(p?.terms ?? {})).toEqual(["athlete"]);
  });
});

describe("pack labels", () => {
  const t = createTranslator("fr", mergeCatalogs(en, fr as typeof en));
  it("catalog first", () => {
    expect(packLabel(t, "sportPacks.events.free_100", { en: "100 m freestyle" })).toBe("100 m nage libre");
  });
  it("data-only pack: row labels for the locale, then English, then the key", () => {
    expect(packLabel(t, "sportPacks.positions.curling.skip", { en: "Skip", fr: "Skip (capitaine)" })).toBe("Skip (capitaine)");
    expect(packLabel(t, "sportPacks.positions.curling.lead", { en: "Lead" })).toBe("Lead");
    expect(packLabel(t, "sportPacks.positions.curling.second", {})).toBe("sportPacks.positions.curling.second");
  });
});

describe("seed data vs catalogs", () => {
  const keys = new Set([...sql.matchAll(/'((?:sportPacks|participants\.positions)\.[A-Za-z0-9_.]+)'/g)].map((m) => m[1]).filter((k) => k !== "sportPacks.scale")); // scale key prefix: checked below
  const words = new Set([...sql.matchAll(/\('[a-z]+', '([a-z][a-zA-Z0-9_]+)', '[^']+', '[^']+'\)/g)].map((m) => m[1]));

  it("has the expected volume", () => {
    expect(keys.size).toBeGreaterThan(200);
    expect(words.size).toBeGreaterThan(5);
  });

  for (const [loc, cat] of Object.entries(CATALOGS)) {
    it(`every label key exists in ${loc}`, () => {
      const missing = [...keys].filter((k) => typeof lookup(cat, k) !== "string");
      expect(missing).toEqual([]);
      for (let n = 1; n <= 5; n++) expect(typeof lookup(cat, `sportPacks.scale.${n}`)).toBe("string");
    });
    it(`every term word exists in ${loc} termPresets`, () => {
      const missing = [...words].filter((w) => typeof lookup(cat, `termPresets.${w}.one`) !== "string" || typeof lookup(cat, `termPresets.${w}.other`) !== "string");
      expect(missing).toEqual([]);
    });
  }

  it("English fallback labels in the seed equal the en catalog", () => {
    for (const m of sql.matchAll(/'((?:sportPacks|participants\.positions)\.[A-Za-z0-9_.]+)', jsonb_build_object\('en', '((?:[^']|'')*)'\)/g)) {
      expect(m[2].replace(/''/g, "'"), m[1]).toBe(lookup(en, m[1]));
    }
  });

  it("sport -> pack mapping mirrors public.sport_pack_code_for_sport", () => {
    const fn = sql.slice(sql.indexOf("function public.sport_pack_code_for_sport"), sql.indexOf("$$;", sql.indexOf("function public.sport_pack_code_for_sport")));
    const pairs = [...fn.matchAll(/when '([a-z_-]+)'\s+then '([a-z_]+)'/g)];
    expect(pairs.length).toBeGreaterThan(10);
    for (const [, sport, code] of pairs) expect(sportPackCodeForSport(sport), sport).toBe(code);
    expect(sportPackCodeForSport("ice_hockey")).toBeNull();
    expect(sportPackCodeForSport(null)).toBeNull();
  });
});
