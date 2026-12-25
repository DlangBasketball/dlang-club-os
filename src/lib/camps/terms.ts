/**
 * Cancellation terms of a camp (programs.cancellation_terms, migration
 * 20250420110000): one text per language. Pure helpers, safe on client and server.
 */
export type TermsByLocale = Record<string, string>;

/** Keeps only usable texts; null when there is none. */
export function parseTerms(value: unknown): TermsByLocale | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const out = Object.fromEntries(Object.entries(value).filter((e): e is [string, string] => typeof e[1] === "string" && e[1].trim() !== ""));
  return Object.keys(out).length ? out : null;
}

/** Text for the reader: exact language, then its base language, then English, then the first one. */
export function pickTerms(terms: TermsByLocale | null | undefined, locale: string): { text: string; lang: string } | null {
  if (!terms) return null;
  const lang = [locale, locale.split("-")[0], "en"].find((l) => terms[l]) ?? Object.keys(terms)[0];
  return lang ? { text: terms[lang], lang } : null;
}

export type TermsGroup = { names: string[]; text: string; lang: string };

/** Camps with the same text are shown once, with all their names. */
export function groupTerms(items: { name: string; terms: TermsByLocale | null | undefined }[], locale: string): TermsGroup[] {
  const groups = new Map<string, TermsGroup>();
  for (const { name, terms } of items) {
    const picked = pickTerms(terms, locale);
    if (!picked) continue;
    const g = groups.get(picked.text) ?? { names: [], ...picked };
    if (!g.names.includes(name)) g.names.push(name);
    groups.set(picked.text, g);
  }
  return Array.from(groups.values());
}

type PackageOption = { label: string; includesLunch: boolean };

/** Name of a price package: the option's own label when all matching options share it, else null. */
export function packageLabel(options: PackageOption[], includesLunch: boolean): string | null {
  const labels = new Set(options.filter((o) => o.includesLunch === includesLunch).map((o) => o.label));
  return labels.size === 1 ? Array.from(labels)[0] : null;
}
