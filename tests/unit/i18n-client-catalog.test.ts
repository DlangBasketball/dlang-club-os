import { describe, expect, it } from "vitest";
import { execFileSync } from "node:child_process";
import path from "node:path";
import { pruneCatalog, getClientMessages } from "@/lib/i18n/client-catalog";
import { CLIENT_KEYS } from "@/lib/i18n/client-keys.generated";
import { getMessages } from "@/lib/i18n/messages";
import type { Messages } from "@/lib/i18n/translator";
import type { LocaleContext } from "@/lib/i18n/config";
import { createElement as h } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { I18nProvider, useT } from "@/lib/i18n/client";

// PERF-05: client providers get a pruned catalog derived from the source.
describe("client catalog pruning", () => {
  it("keeps exact keys and whole prefixed subtrees, drops the rest", () => {
    const m = { a: { x: "1", y: "2" }, b: { c: { d: "3", e: "4" }, f: "5" }, g: "6" } as unknown as Messages;
    const out = pruneCatalog(m, { prefixes: ["b.c."], keys: ["a.y", "g"] });
    expect(out).toEqual({ a: { y: "2" }, b: { c: { d: "3", e: "4" } }, g: "6" });
  });

  it("root scope is a small fraction of the catalog and keeps the strings it lists", () => {
    const full = JSON.stringify(getMessages("fr-CH")).length;
    const root = getClientMessages("root", "fr-CH");
    expect(JSON.stringify(root).length).toBeLessThan(full / 5);
    for (const key of CLIENT_KEYS.root.keys.slice(0, 50)) {
      const v = key.split(".").reduce<unknown>((n, p) => (n as Record<string, unknown>)?.[p], root);
      expect(typeof v, key).toBe("string");
    }
  });

  it("generated allow-list is up to date with the source", () => {
    const script = path.resolve(__dirname, "../../scripts/i18n-client-keys.mjs");
    expect(() => execFileSync(process.execPath, ["--no-warnings", script, "--check"], { stdio: "pipe" })).not.toThrow();
  }, 60_000);
});

// PERF-wave1: parent sections send only their own keys; the client provider
// merges them over the parent shell catalog.
describe("client catalog sections", () => {
  it("parent home is a section with a small shell underneath", () => {
    const scopes = CLIENT_KEYS as Record<string, { prefixes: readonly string[]; keys: readonly string[] }>;
    expect(scopes["parent/home"]).toBeDefined();
    const shell = JSON.stringify(getClientMessages("parent", "fr-CH")).length;
    const home = JSON.stringify(getClientMessages("parent/home" as never, "fr-CH")).length;
    // The whole parent catalog was ~170 KB before sections.
    expect(shell + home).toBeLessThan(60_000);
  });

  it("a section lists nothing its shell already covers", () => {
    const scopes = CLIENT_KEYS as Record<string, { prefixes: readonly string[]; keys: readonly string[] }>;
    for (const [id, allow] of Object.entries(scopes)) {
      if (!id.includes("/")) continue;
      const shell = scopes[id.split("/")[0]];
      const covered = (k: string) => shell.keys.includes(k) || shell.prefixes.some((p) => k.startsWith(p));
      for (const k of allow.keys) expect(covered(k), `${id}: ${k}`).toBe(false);
      for (const p of allow.prefixes) expect(shell.prefixes.some((q) => p.startsWith(q)), `${id}: ${p}`).toBe(false);
    }
  });

  it("an inheriting provider merges over the enclosing catalog (same locale only)", () => {
    const ctx = { ...getLocaleCtx("fr-CH") };
    const outer = { a: { x: "X" } } as unknown as Messages;
    const inner = { b: { y: "Y" } } as unknown as Messages;
    function Probe() {
      const t = useT() as unknown as (k: string) => string;
      return h("span", null, `${t("a.x")}|${t("b.y")}`);
    }
    const tree = (inherit: boolean, innerCtx = ctx) =>
      renderToStaticMarkup(h(I18nProvider, { ctx, messages: outer, children: h(I18nProvider, { ctx: innerCtx, messages: inner, inherit, children: h(Probe) }) }));
    expect(tree(true)).toBe("<span>X|Y</span>");
    expect(tree(false)).toBe("<span>a.x|Y</span>");
    expect(tree(true, { ...ctx, catalogLocale: "de-CH" })).toBe("<span>a.x|Y</span>");
  });
});

function getLocaleCtx(catalogLocale: string): LocaleContext {
  return { locale: "fr", catalogLocale, dir: "ltr", intlLocale: "fr-CH", currency: "CHF", timeZone: "Europe/Zurich", country: "CH", languages: ["fr"], orgId: null } as unknown as LocaleContext;
}

import { isOptimizableImageUrl } from "@/lib/media/optimizable-image";

// PERF-08: only Supabase Storage raster images go through next/image.
describe("isOptimizableImageUrl", () => {
  it("accepts storage objects on *.supabase.co", () => {
    expect(isOptimizableImageUrl("https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/club-media/org/logo.png")).toBe(true);
  });
  it("rejects SVGs, other hosts, non-storage paths and junk", () => {
    expect(isOptimizableImageUrl("https://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/club-media/logo.svg")).toBe(false);
    expect(isOptimizableImageUrl("https://cdn.example.org/storage/v1/object/public/a/logo.png")).toBe(false);
    expect(isOptimizableImageUrl("https://abcdefghijklmnopqrst.supabase.co/rest/v1/x.png")).toBe(false);
    expect(isOptimizableImageUrl("http://abcdefghijklmnopqrst.supabase.co/storage/v1/object/public/a/l.png")).toBe(false);
    expect(isOptimizableImageUrl("not a url")).toBe(false);
    expect(isOptimizableImageUrl(null)).toBe(false);
  });
});
