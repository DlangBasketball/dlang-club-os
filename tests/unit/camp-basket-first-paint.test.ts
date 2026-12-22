import { describe, expect, it, vi } from "vitest";
import { createElement as h } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import type { LocaleContext } from "@/lib/i18n/config";
import { getMessages } from "@/lib/i18n/messages";
import { I18nProvider } from "@/lib/i18n/client";
import tailwindConfig from "../../tailwind.config";

// The basket's server actions and router are not exercised by a server render.
vi.mock("next/navigation", () => ({ useRouter: () => ({ push: () => {}, refresh: () => {} }) }));
vi.mock("@/lib/actions/camp-basket", () => ({
  checkoutCampBasketAdmin: vi.fn(), checkoutCampBasketParent: vi.fn(), checkoutCampBasketPublic: vi.fn(), quoteCampBasket: vi.fn(),
}));

const ctx = {
  locale: "en", catalogLocale: "en", dir: "ltr", intlLocale: "en-CH", currency: "CHF", timeZone: "Europe/Zurich",
  country: "CH", languages: ["en"], orgId: null,
} as unknown as LocaleContext;

describe("camp basket first paint (PERF wave 2)", () => {
  it("server-renders the loading state in the same box as the empty basket, plus the adder", async () => {
    const { CampBasket } = await import("@/components/camps/basket/camp-basket");
    const messages = getMessages("en");
    const html = renderToStaticMarkup(h(I18nProvider, {
      ctx, messages,
      children: h(CampBasket, { mode: "public", scope: "public:test", camps: [], consents: [], currency: "CHF", browseHref: "/register/camps" }),
    }));
    // loading text is announced; the empty-basket content reserves the space but is hidden
    expect(html).toMatch(/<p role="status"[^>]*>[^<]+<\/p>/);
    expect(html).toContain('aria-hidden="true" class="invisible space-y-2"');
    // the "add weeks" card (the page's largest text) is in the server HTML, not client-only
    const intro = (messages as unknown as { camps: { basket: { adder: { intro: string } } } }).camps.basket.adder.intro;
    expect(html).toContain(intro.replace(/'/g, "&#x27;"));
  });

  it("the page-entry fade never starts fully transparent (Chrome would hold LCP until after hydration)", () => {
    const kf = (tailwindConfig.theme?.extend as { keyframes: Record<string, { from: { opacity: string } }> }).keyframes["fade-up"];
    expect(Number(kf.from.opacity)).toBeGreaterThan(0);
    expect(Number(kf.from.opacity)).toBeLessThanOrEqual(0.05);
  });
});
