import { describe, expect, it } from "vitest";
import { isSafeNextPath, safeRedirectPath } from "@/lib/auth/safe-next";
import { safeNext } from "@/lib/public-entry/shared";

const SAFE = ["/", "/admin/dashboard", "/parent/invoices?id=1#x", "/register/summer-camp?x=1", "/a/b%2Fc", "/login?redirect=%2Fparent"];

// SEC-22: shapes that a browser or URL parser turns into another origin.
const UNSAFE = [
  "@evil.com", "//evil.com", "/\\evil.com", "\\\\evil.com", "https://evil.com", "evil.com", "/ x", ".evil.com",
  "/\t/evil.com", "/\n/evil.com", "/\r/evil.com", "/\t\t/evil.com", "\t//evil.com", "/%09/evil.com".replace("%09", "\t"),
  "/\\/evil.com", "/\\\\evil.com", "/x\\y", "/%2F/evil.com", "/%2f%2fevil.com", "/%5Cevil.com", "/%5c/evil.com",
  "///evil.com", "/javascript:alert(1)", "/\u0000/evil.com", "/\u00a0/evil.com", "/\u2028/evil.com", "/\ufeff/evil.com",
  "", "/" + "a".repeat(600),
];

describe("isSafeNextPath", () => {
  it("allows same-site paths", () => {
    for (const p of SAFE) expect(isSafeNextPath(p), p).toBe(true);
  });
  it("rejects open-redirect shapes (tabs, newlines, backslashes, encoded slashes, //, /\\)", () => {
    for (const p of UNSAFE) expect(isSafeNextPath(p), JSON.stringify(p)).toBe(false);
  });
  it("rejects null / undefined", () => {
    expect(isSafeNextPath(null)).toBe(false);
    expect(isSafeNextPath(undefined)).toBe(false);
  });
  it("every accepted path resolves to the same origin", () => {
    for (const p of SAFE) expect(new URL(p, "https://app.example.test").origin).toBe("https://app.example.test");
  });
});

describe("safeRedirectPath (login ?redirect=)", () => {
  it("keeps a safe path and falls back otherwise", () => {
    expect(safeRedirectPath("/parent")).toBe("/parent");
    expect(safeRedirectPath("/\t/evil.com")).toBe("/");
    expect(safeRedirectPath("/\n/evil.com", "/home")).toBe("/home");
    expect(safeRedirectPath(null)).toBe("/");
  });
  it("matches what URLSearchParams yields for the reported payloads", () => {
    for (const raw of ["/%09/example.com", "/%0a/example.com", "/%0d/example.com", "//example.com", "/%5C/example.com", "/%5C%5Cexample.com", "%2F%2Fexample.com"]) {
      const v = new URLSearchParams(`redirect=${raw}`).get("redirect");
      expect(safeRedirectPath(v), raw).toBe("/");
    }
  });
});

describe("safeNext shares the same rules", () => {
  it("agrees with isSafeNextPath", () => {
    for (const p of SAFE) expect(safeNext(p)).toBe(p);
    for (const p of UNSAFE) expect(safeNext(p)).toBeNull();
  });
});
