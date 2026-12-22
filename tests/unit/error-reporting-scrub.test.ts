import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { scrubForTracker, scrubTags, scrubText } from "@/lib/observability/scrub";
import { isEuSentryHost } from "@/lib/observability/sentry-region";
import {
  buildSentryEvent, captureException, dsnStatus, errorReportingConfigured, errorReportingStatus,
} from "@/lib/observability/error-reporting";
import { checkEnv } from "@/lib/observability/env-check";

// Synthetic data only. Tokens are assembled at runtime so secret scanners do
// not flag the fixtures; none of them is, or ever was, a real credential.
const fake = (...parts: string[]) => parts.join("");
const JWT = fake("eyJ", "hbGciOiJIUzI1NiJ9", ".", "eyJzdWIiOiIxMjM0NTY3ODkwIn0", ".", "c2lnbmF0dXJlLXZhbHVlLXh5eg");
const EU_DSN = "https://abc123public@o4500000000000001.ingest.de.sentry.io/4500000000000002";
const US_DSN = "https://abc123public@o4500000000000001.ingest.us.sentry.io/4500000000000002";
const US_OLD_DSN = "https://abc123public@o4500000000000001.ingest.sentry.io/4500000000000002";

describe("scrubText", () => {
  it("masks emails, JWTs, bearer tokens and Supabase auth cookies", () => {
    const s = scrubText(`user test.parent@example.test sent Authorization: Bearer ${fake("abcDEF", "123456789xyz")} cookie sb-abcdefgh-auth-token=${JWT}; and ${JWT}`);
    expect(s).not.toContain("test.parent@example.test");
    expect(s).not.toContain(JWT);
    expect(s).not.toContain("abcDEF123456789xyz");
    expect(s).toContain("[email]");
    expect(s).toContain("Bearer [token]");
  });

  it("masks secrets in URL parameters (magic link, OAuth code, signed URLs)", () => {
    const s = scrubText("GET /auth/callback?code=abc123def456&next=%2Fparent and /storage/v1/object/sign/x.pdf?token=zzzyyyxxx111&download=1");
    expect(s).toContain("code=[redacted]");
    expect(s).toContain("token=[redacted]");
    expect(s).toContain("next=%2Fparent");
    expect(s).not.toContain("abc123def456");
    expect(s).not.toContain("zzzyyyxxx111");
  });

  it("masks row values echoed by Postgres errors (children's names, dates of birth)", () => {
    const a = scrubText('duplicate key value violates unique constraint "athletes_org_name_dob_key" Key (org_id, first_name, last_name, dob)=(9b1d, Mia, Testkind, 2015-03-04) already exists.');
    expect(a).not.toMatch(/Mia|Testkind|2015-03-04/);
    expect(a).toContain("Key (org_id, first_name, last_name, dob)=([redacted])");
    const b = scrubText("new row violates check constraint Failing row contains (1, Leo, Beispiel, 2016-01-01, peanuts).");
    expect(b).not.toMatch(/Leo|Beispiel|peanuts/);
  });

  it("masks IBANs and phone numbers", () => {
    const s = scrubText("CH9300762011623852957 / +41 79 000 00 00");
    expect(s).toBe("[iban] / [phone]");
  });
});

describe("scrubForTracker", () => {
  it("drops person keys whatever the value, keeps ids and technical fields", () => {
    const out = scrubForTracker({
      orgId: "00000000-0000-4000-8000-000000000001",
      requestId: "req-1",
      athleteName: "Mia Testkind",
      child: { firstName: "Mia", lastName: "Testkind", dob: "2015-03-04", medicalNotes: "asthma" },
      guardianEmail: "x@example.test",
      address: "Rue Exemple 1",
      cookie: "sb-x-auth-token=abc",
      ip: "192.0.2.1",
      count: 3,
      step: "commit",
    }) as Record<string, unknown>;
    expect(out.orgId).toBe("00000000-0000-4000-8000-000000000001");
    expect(out.requestId).toBe("req-1");
    expect(out.count).toBe(3);
    expect(out.step).toBe("commit");
    for (const k of ["athleteName", "child", "guardianEmail", "address", "cookie", "ip"]) expect(out[k]).toBe("[redacted]");
    expect(JSON.stringify(out)).not.toMatch(/Mia|Testkind|asthma|example\.test|192\.0\.2\.1/);
  });

  it("scrubs nested free text and bounds depth and array length", () => {
    const deep: Record<string, unknown> = {};
    let cur = deep;
    for (let i = 0; i < 10; i++) { cur.inner = {}; cur = cur.inner as Record<string, unknown>; }
    const out = scrubForTracker({ rows: Array.from({ length: 200 }, () => "a@b.test"), deep }) as { rows: string[] };
    expect(out.rows).toHaveLength(50);
    expect(out.rows[0]).toBe("[email]");
    expect(JSON.stringify(out)).toContain("[truncated]");
  });

  it("scrubTags keeps route tags and masks values", () => {
    expect(scrubTags({ route: "/register/[programSlug]", method: "POST", context: "x", user: "a@b.test", parentName: "X" }))
      .toEqual({ route: "/register/[programSlug]", method: "POST", context: "x", user: "[email]", parentName: "[redacted]" });
  });
});

describe("Sentry event", () => {
  it("contains no personal data or token from the error, the context or the tags", () => {
    const err = new Error(`checkout failed for parent.one@example.test child Key (first_name, last_name)=(Mia, Testkind) token ${JWT}`);
    const ev = buildSentryEvent(err, {
      context: "camps.checkout",
      orgId: "00000000-0000-4000-8000-000000000001",
      userId: "00000000-0000-4000-8000-000000000002",
      tags: { route: "/register/camps/basket", email: "parent.one@example.test" },
      extra: { childFirstName: "Mia", note: "allergic to nuts", invoiceCount: 2, url: "/auth/callback?code=abcdef123456" },
    }, "0".repeat(32));
    const json = JSON.stringify(ev);
    expect(json).not.toMatch(/parent\.one@example\.test|Mia|Testkind|allergic|abcdef123456/);
    expect(json).not.toContain(JWT);
    expect(ev.user).toEqual({ id: "00000000-0000-4000-8000-000000000002" });
    expect(ev.user).not.toHaveProperty("email");
    expect(ev.user).not.toHaveProperty("ip_address");
    expect((ev.extra as Record<string, unknown>).invoiceCount).toBe(2);
    expect(ev.tags.route).toBe("/register/camps/basket");
  });
});

describe("EU-only DSN", () => {
  const saved = process.env.SENTRY_DSN;
  let fetchSpy: ReturnType<typeof vi.fn>;
  beforeEach(() => {
    fetchSpy = vi.fn(async () => new Response(null, { status: 200 }));
    vi.stubGlobal("fetch", fetchSpy);
    vi.spyOn(console, "error").mockImplementation(() => {});
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.SENTRY_DSN; else process.env.SENTRY_DSN = saved;
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  it("accepts only the Frankfurt ingest host", () => {
    expect(isEuSentryHost("o1.ingest.de.sentry.io")).toBe(true);
    expect(isEuSentryHost("O1.INGEST.DE.SENTRY.IO")).toBe(true);
    expect(isEuSentryHost("o1.ingest.sentry.io")).toBe(false);
    expect(isEuSentryHost("o1.ingest.us.sentry.io")).toBe(false);
    expect(isEuSentryHost("ingest.de.sentry.io.evil.test")).toBe(false);
    expect(isEuSentryHost("glitchtip.example.test")).toBe(false);
  });

  it("dsnStatus and errorReportingStatus report the state /api/health shows", () => {
    expect(dsnStatus(undefined)).toBe("not_configured");
    expect(dsnStatus("not a url")).toBe("invalid");
    expect(dsnStatus("http://k@o1.ingest.de.sentry.io/1")).toBe("invalid");
    expect(dsnStatus(US_DSN)).toBe("rejected_non_eu");
    expect(dsnStatus(US_OLD_DSN)).toBe("rejected_non_eu");
    expect(dsnStatus(EU_DSN)).toBe("ok");

    delete process.env.SENTRY_DSN;
    expect(errorReportingStatus()).toBe("not_configured");
    expect(errorReportingConfigured()).toBe(false);
    process.env.SENTRY_DSN = US_DSN;
    expect(errorReportingStatus()).toBe("rejected_non_eu");
    expect(errorReportingConfigured()).toBe(false);
    process.env.SENTRY_DSN = EU_DSN;
    expect(errorReportingStatus()).toBe("ok");
    expect(errorReportingConfigured()).toBe(true);
  });

  it("never sends to a non-EU DSN, sends a scrubbed envelope to the EU DSN", async () => {
    process.env.SENTRY_DSN = US_DSN;
    captureException(new Error("boom a@b.test"), { context: "t" });
    await new Promise((r) => setTimeout(r, 0));
    expect(fetchSpy).not.toHaveBeenCalled();

    process.env.SENTRY_DSN = EU_DSN;
    captureException(new Error("boom a@b.test"), { context: "t" });
    await new Promise((r) => setTimeout(r, 0));
    expect(fetchSpy).toHaveBeenCalledTimes(1);
    const [url, init] = fetchSpy.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("https://o4500000000000001.ingest.de.sentry.io/api/4500000000000002/envelope/");
    expect(String(init.body)).not.toContain("a@b.test");
  });

  it("env check warns about a non-EU DSN", () => {
    const r = checkEnv({ SENTRY_DSN: US_DSN } as unknown as NodeJS.ProcessEnv);
    expect(r.warnings.join(" ")).toMatch(/not an EU/);
    const ok = checkEnv({ SENTRY_DSN: EU_DSN } as unknown as NodeJS.ProcessEnv);
    expect(ok.warnings.join(" ")).not.toMatch(/not an EU/);
  });
});
