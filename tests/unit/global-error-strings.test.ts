import { describe, expect, it } from "vitest";
import { GLOBAL_ERROR_STRINGS, globalErrorStrings } from "@/lib/i18n/global-error-strings";
import en from "@/messages/en.json";
import fr from "@/messages/fr.json";
import de from "@/messages/de.json";
import it_ from "@/messages/it.json";
import es from "@/messages/es.json";

const catalogs = { en, fr, de, it: it_, es } as const;

describe("global-error strings mirror the catalogs", () => {
  for (const [lang, c] of Object.entries(catalogs)) {
    it(lang, () => {
      const s = GLOBAL_ERROR_STRINGS[lang as keyof typeof GLOBAL_ERROR_STRINGS];
      expect(s.title).toBe(c.common.routeError.title);
      expect(s.body).toBe(c.common.routeError.body);
      expect(s.reference).toBe(c.common.routeError.reference);
      expect(s.retry).toBe(c.common.routeError.retry);
      expect(s.reload).toBe(c.systemPages.globalError.reload);
    });
  }
  it("falls back to English and strips regions", () => {
    expect(globalErrorStrings("fr-CH").retry).toBe(fr.common.routeError.retry);
    expect(globalErrorStrings("xx").retry).toBe(en.common.routeError.retry);
    expect(globalErrorStrings(null).retry).toBe(en.common.routeError.retry);
  });
});
