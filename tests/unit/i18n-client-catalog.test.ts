import { describe, expect, it } from "vitest";
import { execFileSync } from "node:child_process";
import path from "node:path";
import { pruneCatalog, getClientMessages } from "@/lib/i18n/client-catalog";
import { CLIENT_KEYS } from "@/lib/i18n/client-keys.generated";
import { getMessages } from "@/lib/i18n/messages";
import type { Messages } from "@/lib/i18n/translator";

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
