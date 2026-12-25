import { describe, expect, it } from "vitest";
import { brandingToCssVars, contrastRatio } from "@/lib/tenant/theme";
import { DEFAULT_BRANDING, DEFAULT_LIGHT_COLORS } from "@/lib/tenant/defaults";

// UX-11: every text token must reach WCAG AA (4.5:1) on the page background,
// on cards (--surface) and on elevated cards (--surface-elevated).
const TEXT = ["--text", "--text-secondary", "--text-muted", "--text-subtle", "--brand-primary-text", "--brand-accent-text"];
const SURFACES = ["--bg", "--surface", "--surface-elevated"];

function check(colors: typeof DEFAULT_BRANDING.colors) {
  const v = brandingToCssVars({ ...DEFAULT_BRANDING, colors });
  for (const t of TEXT) for (const s of SURFACES) {
    expect(contrastRatio(v[t], v[s]), `${t} on ${s}`).toBeGreaterThanOrEqual(4.5);
  }
}

describe("tenant text tokens pass AA on every surface", () => {
  it("default dark (V5) palette", () => check(DEFAULT_BRANDING.colors));
  it("default light palette", () => check({ ...DEFAULT_LIGHT_COLORS }));
  it("a low-contrast custom brand is corrected", () =>
    check({ primary: "#E05A5A", primaryDark: "#B03A3A", accent: "#D4B060", background: "#101010", surface: "#2A2A2A", text: "#F0F0F0" }));
});

describe("user colour scheme (UX-18)", () => {
  it("DLang (dark palette) in light mode keeps the brand red and passes AA", async () => {
    const { brandingForScheme } = await import("@/lib/tenant/theme");
    const light = brandingForScheme(DEFAULT_BRANDING, "light");
    expect(light.colors.primary).toBe(DEFAULT_BRANDING.colors.primary);
    expect(light.colors.background).toBe(DEFAULT_LIGHT_COLORS.background);
    check(light.colors);
    expect(brandingForScheme(DEFAULT_BRANDING, "dark")).toBe(DEFAULT_BRANDING);
  });
});
