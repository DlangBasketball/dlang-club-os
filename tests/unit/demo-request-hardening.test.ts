import { readFileSync } from "node:fs";
import path from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { env } from "@/lib/env";
import {
  MAX_FORM_AGE_MS,
  MIN_FILL_MS,
  clientIpFrom,
  hashClientIp,
  looksLikeBot,
  signRenderedAt,
  verifyRenderedAt,
} from "@/lib/messaging/rate-limit";
import { demoRequestSchema } from "@/lib/platform/demo-request-schema";

const sql = readFileSync(path.resolve(__dirname, "../../supabase/migrations/20250420109000_signup_leads_hardening.sql"), "utf8");
const headersOf = (h: Record<string, string>) => (n: string) => h[n] ?? null;

afterEach(() => {
  vi.unstubAllEnvs();
});

describe("signed render time (fill-time trap)", () => {
  const secret = "synthetic-test-secret";
  const scope = "platform-demo";

  it("round-trips a genuine token", () => {
    const tok = signRenderedAt(1_700_000_000_000, scope, secret);
    expect(tok).toMatch(/^1700000000000\.[A-Za-z0-9_-]{43}$/);
    expect(verifyRenderedAt(tok, scope, secret)).toBe(1_700_000_000_000);
  });

  it("rejects a changed time, a forged or truncated MAC, another scope or secret", () => {
    const tok = signRenderedAt(1_700_000_000_000, scope, secret);
    const [, mac] = tok.split(".");
    expect(verifyRenderedAt(`1600000000000.${mac}`, scope, secret)).toBeNull();
    expect(verifyRenderedAt(`1700000000000.${"A".repeat(43)}`, scope, secret)).toBeNull();
    expect(verifyRenderedAt(tok.slice(0, -2), scope, secret)).toBeNull();
    expect(verifyRenderedAt(tok, "contact", secret)).toBeNull();
    expect(verifyRenderedAt(tok, scope, "other-secret")).toBeNull();
  });

  it("rejects a bare timestamp, garbage and anything without a secret", () => {
    expect(verifyRenderedAt("1700000000000", scope, secret)).toBeNull();
    expect(verifyRenderedAt(String(Date.now() - 10_000), scope, secret)).toBeNull();
    expect(verifyRenderedAt("", scope, secret)).toBeNull();
    expect(verifyRenderedAt(null, scope, secret)).toBeNull();
    expect(verifyRenderedAt("x".repeat(500), scope, secret)).toBeNull();
    const tok = signRenderedAt(1_700_000_000_000, scope, secret);
    expect(verifyRenderedAt(tok, scope, undefined)).toBeNull();
    expect(verifyRenderedAt(tok, scope, "")).toBeNull();
  });

  it("drives the bot check: too fast, forged or expired = bot", () => {
    const now = 1_700_000_100_000;
    const fresh = signRenderedAt(now - 500, scope, secret);
    const human = signRenderedAt(now - MIN_FILL_MS - 1_000, scope, secret);
    const stale = signRenderedAt(now - MAX_FORM_AGE_MS - 1_000, scope, secret);
    expect(looksLikeBot("", verifyRenderedAt(fresh, scope, secret), now)).toBe(true);
    expect(looksLikeBot("", verifyRenderedAt(human, scope, secret), now)).toBe(false);
    expect(looksLikeBot("", verifyRenderedAt(stale, scope, secret), now)).toBe(true);
    // A bot that posts its own "old" timestamp gets null -> bot.
    expect(looksLikeBot("", verifyRenderedAt(String(now - 60_000), scope, secret), now)).toBe(true);
  });

  it("the demo schema carries the token as an opaque string", () => {
    const base = { name: "Synthetic Person", email: "p@example.test", organization: "Synthetic FC", consent: true as const };
    expect(demoRequestSchema.parse({ ...base, renderedToken: "1.abc" }).renderedToken).toBe("1.abc");
    expect(demoRequestSchema.safeParse({ ...base, renderedToken: "x".repeat(200) }).success).toBe(false);
  });
});

describe("client IP from trusted headers", () => {
  it("on Vercel: x-vercel-forwarded-for, never a spoofed x-forwarded-for", () => {
    const get = headersOf({ "x-vercel-forwarded-for": "203.0.113.9", "x-forwarded-for": "198.51.100.66, 203.0.113.9", "x-real-ip": "203.0.113.9" });
    expect(clientIpFrom(get, { onVercel: true })).toBe("203.0.113.9");
    expect(clientIpFrom(headersOf({ "x-forwarded-for": "198.51.100.66" }), { onVercel: true })).toBeNull();
  });

  it("on Vercel: falls back to x-real-ip", () => {
    expect(clientIpFrom(headersOf({ "x-real-ip": "2001:db8::7", "x-forwarded-for": "198.51.100.66" }), { onVercel: true })).toBe("2001:db8::7");
  });

  it("takes the first entry of a list", () => {
    expect(clientIpFrom(headersOf({ "x-vercel-forwarded-for": "203.0.113.9, 10.0.0.1" }), { onVercel: true })).toBe("203.0.113.9");
  });

  it("off Vercel: x-real-ip, then the first x-forwarded-for", () => {
    expect(clientIpFrom(headersOf({ "x-real-ip": "192.0.2.4", "x-forwarded-for": "198.51.100.1" }), { onVercel: false })).toBe("192.0.2.4");
    expect(clientIpFrom(headersOf({ "x-forwarded-for": "198.51.100.1, 10.0.0.1" }), { onVercel: false })).toBe("198.51.100.1");
  });

  it("detects Vercel from the VERCEL env variable", () => {
    vi.stubEnv("VERCEL", "1");
    expect(clientIpFrom(headersOf({ "x-forwarded-for": "198.51.100.66" }))).toBeNull();
    expect(clientIpFrom(headersOf({ "x-vercel-forwarded-for": "203.0.113.9" }))).toBe("203.0.113.9");
  });

  it("anything that is not an IP address reads as no IP", () => {
    for (const bad of ["unknown", "<script>", "203.0.113", "1.2.3.4.5", "x".repeat(80), " "]) {
      expect(clientIpFrom(headersOf({ "x-vercel-forwarded-for": bad }), { onVercel: true }), bad).toBeNull();
    }
    expect(clientIpFrom(() => null, { onVercel: true })).toBeNull();
    expect(clientIpFrom(() => null, { onVercel: false })).toBeNull();
  });
});

describe("IP hash key", () => {
  it("no secret: no hash (fail closed), never a constant key", () => {
    expect(hashClientIp("203.0.113.7", "platform-demo", undefined)).toBeNull();
    expect(hashClientIp("203.0.113.7", "platform-demo", "")).toBeNull();
    expect(hashClientIp("203.0.113.7", "platform-demo", "k")).toMatch(/^[0-9a-f]{64}$/);
  });

  it("production needs CONTACT_FORM_SECRET; no fallback to other secrets", () => {
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("CONTACT_FORM_SECRET", "");
    vi.stubEnv("CRON_SECRET", "cron-value");
    vi.stubEnv("SUPABASE_SERVICE_ROLE_KEY", "service-value");
    expect(env.contactFormSecret()).toBeUndefined();
    vi.stubEnv("CONTACT_FORM_SECRET", "form-value");
    expect(env.contactFormSecret()).toBe("form-value");
  });

  it("outside production CRON_SECRET may stand in, never the service-role key", () => {
    vi.stubEnv("NODE_ENV", "development");
    vi.stubEnv("CONTACT_FORM_SECRET", "");
    vi.stubEnv("CRON_SECRET", "");
    vi.stubEnv("SUPABASE_SERVICE_ROLE_KEY", "service-value");
    expect(env.contactFormSecret()).toBeUndefined();
    vi.stubEnv("CRON_SECRET", "cron-value");
    expect(env.contactFormSecret()).toBe("cron-value");
  });

  it("PLATFORM_SALES_EMAIL: unset or invalid = no notification", () => {
    vi.stubEnv("PLATFORM_SALES_EMAIL", "");
    expect(env.platformSalesEmail()).toBeUndefined();
    vi.stubEnv("PLATFORM_SALES_EMAIL", "not-an-address");
    expect(env.platformSalesEmail()).toBeUndefined();
    vi.stubEnv("PLATFORM_SALES_EMAIL", "sales@example.test");
    expect(env.platformSalesEmail()).toBe("sales@example.test");
  });
});

describe("migration 20250420109000", () => {
  it("serialises submissions and never skips the IP check", () => {
    expect(sql).toMatch(/perform pg_advisory_xact_lock\(hashtext\('platform_lead_submit'\)\);/);
    expect(sql).toMatch(/No IP \(header missing, or no hashing secret\): one shared, small bucket/);
    expect(sql).toMatch(/'no_ip_10min', 2, 'no_ip_day', 5/);
  });
  it("closes direct client writes to platform_leads", () => {
    expect(sql).toMatch(/revoke update, insert, delete on public\.platform_leads from authenticated, anon;/);
  });
});
