import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { brandingToCssVars } from "@/lib/tenant/theme";
import { DEFAULT_BRANDING } from "@/lib/tenant/defaults";

// Athletic template (2026-12): every heading uses the condensed athletic face
// by default; a tenant's own display font still takes over the headings.
const css = readFileSync(path.resolve(__dirname, "../../src/app/globals.css"), "utf8");

describe("heading font tokens", () => {
  it("defaults --font-heading to the condensed athletic face, not the serif", () => {
    expect(css).toMatch(/--font-heading:\s*var\(--font-athletic\);/);
    expect(css).toMatch(/--font-athletic:\s*var\(--font-condensed/);
  });

  it("keeps the built-in fonts on the defaults (no heading override)", () => {
    const v = brandingToCssVars(DEFAULT_BRANDING);
    expect(v["--font-heading"]).toBeUndefined();
    expect(v["--font-athletic"]).toBeUndefined();
  });

  it("points headings at a tenant's custom display font", () => {
    const v = brandingToCssVars({ ...DEFAULT_BRANDING, fonts: { ...DEFAULT_BRANDING.fonts, display: "Oswald" } });
    expect(v["--font-display"]).toMatch(/^"Oswald"/);
    expect(v["--font-heading"]).toBe("var(--font-display)");
    expect(v["--font-athletic"]).toBe("var(--font-display)");
  });

  it("a custom UI font alone leaves the headings athletic", () => {
    const v = brandingToCssVars({ ...DEFAULT_BRANDING, fonts: { ...DEFAULT_BRANDING.fonts, ui: "Inter" } });
    expect(v["--font-ui"]).toMatch(/^"Inter"/);
    expect(v["--font-heading"]).toBeUndefined();
  });
});
