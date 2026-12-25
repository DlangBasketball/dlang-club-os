import { describe, expect, it } from "vitest";
import { groupTerms, packageLabel, parseTerms, pickTerms } from "@/lib/camps/terms";

const both = { en: "Refund minus CHF 100.", fr: "Remboursement moins CHF 100." };

describe("cancellation terms", () => {
  it("drops unusable values", () => {
    expect(parseTerms(null)).toBeNull();
    expect(parseTerms("text")).toBeNull();
    expect(parseTerms([])).toBeNull();
    expect(parseTerms({ en: "  ", fr: 3 })).toBeNull();
    expect(parseTerms({ en: "A", fr: "" })).toEqual({ en: "A" });
  });
  it("picks exact language, base language, English, then the first text", () => {
    expect(pickTerms(both, "fr")).toEqual({ text: both.fr, lang: "fr" });
    expect(pickTerms(both, "fr-CH")?.lang).toBe("fr");
    expect(pickTerms(both, "de-CH")?.lang).toBe("en");
    expect(pickTerms({ fr: "Oui" }, "de")).toEqual({ text: "Oui", lang: "fr" });
    expect(pickTerms(null, "en")).toBeNull();
  });
  it("shows one text once with every camp it belongs to and skips camps without terms", () => {
    const g = groupTerms([{ name: "Easter", terms: both }, { name: "Xmas", terms: { en: "No refunds." } }, { name: "Summer", terms: both }, { name: "Old", terms: null }], "en");
    expect(g.map((x) => x.names)).toEqual([["Easter", "Summer"], ["Xmas"]]);
  });
});

describe("package labels", () => {
  const day = { label: "3 days – lunch included", includesLunch: true };
  const night = { label: "Overnight – 3 days / 2 nights", includesLunch: false };
  it("names an overnight stay by its own label, not 'without lunch'", () => {
    expect(packageLabel([day, night], false)).toBe(night.label);
    expect(packageLabel([day, night], true)).toBe(day.label);
  });
  it("falls back when several weeks use different labels or none matches", () => {
    expect(packageLabel([day, { ...day, label: "3 days" }], true)).toBeNull();
    expect(packageLabel([day], false)).toBeNull();
  });
});
