import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { COUNTRY_TIMEZONE, defaultLanguagesForCountry } from "@/lib/i18n/config";

/**
 * SCALE-09: provision_tenant (SQL) derives the time zone and languages from
 * the country with public.country_default_timezone / country_default_languages.
 * Those tables must match the app's COUNTRY_TIMEZONE / defaultLanguagesForCountry.
 */
const sql = readFileSync(path.resolve(__dirname, "../../supabase/migrations/20250420108100_messaging_tenant_hardening.sql"), "utf8");

function body(fn: string): string {
  const start = sql.indexOf(`function public.${fn}(`);
  expect(start).toBeGreaterThan(-1);
  const end = sql.indexOf("$function$;", start);
  return sql.slice(start, end);
}

describe("country defaults: SQL mirrors src/lib/i18n/config.ts", () => {
  it("time zones", () => {
    const pairs = Object.fromEntries([...body("country_default_timezone").matchAll(/\('([A-Z]{2})', '([^']+)'\)/g)].map((m) => [m[1], m[2]]));
    expect(pairs).toEqual(COUNTRY_TIMEZONE);
    expect(body("country_default_timezone")).toContain("'Europe/Zurich');");
  });

  it("languages", () => {
    const b = body("country_default_languages");
    const pairs = [...b.matchAll(/\('([A-Z]{2})', array\[([^\]]+)\]\)/g)].map((m) => [m[1], m[2].split(",").map((s) => s.trim().replace(/'/g, ""))] as const);
    expect(pairs.length).toBeGreaterThan(5);
    for (const [cc, langs] of pairs) expect(langs, cc).toEqual(defaultLanguagesForCountry(cc));
    // Countries not listed fall back to English, like the app.
    for (const cc of Object.keys(COUNTRY_TIMEZONE)) {
      if (!pairs.some(([c]) => c === cc)) expect(defaultLanguagesForCountry(cc), cc).toEqual(["en"]);
    }
  });
});
