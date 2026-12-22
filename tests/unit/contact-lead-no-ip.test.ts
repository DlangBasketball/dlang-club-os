import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { LEAD_LIMITS, hashClientIp, leadRateDecision } from "@/lib/messaging/rate-limit";
import { SITE_FORM_LIMITS, SITE_FORM_NO_IP_BUCKET, siteFormLimiterKey } from "@/lib/site/forms";
import { createRateLimiter } from "@/lib/website/rate-limit";

// SF-1: a club contact request without an IP hash must count against a shared,
// small bucket (never against nothing).
const root = path.resolve(__dirname, "../..");
const read = (p: string) => readFileSync(path.join(root, p), "utf8");
const sql = read("supabase/migrations/20250420109100_contact_lead_no_ip_bucket.sql");
const leadsAction = read("src/lib/actions/leads.ts");
const siteAction = read("src/lib/actions/site-forms.ts");
const ORG = "00000000-0000-0000-0000-000000000001";

describe("contact leads: shared no-IP bucket (server check)", () => {
  it("no-IP requests use the no-IP limits", () => {
    expect(leadRateDecision({ ipLast10Min: LEAD_LIMITS.noIp10Min - 1, ipLastDay: 0, orgLastHour: 0, noIp: true })).toEqual({ allowed: true });
    expect(leadRateDecision({ ipLast10Min: LEAD_LIMITS.noIp10Min, ipLastDay: 0, orgLastHour: 0, noIp: true })).toEqual({ allowed: false, reason: "ip_burst" });
    expect(leadRateDecision({ ipLast10Min: 0, ipLastDay: LEAD_LIMITS.noIpDay, orgLastHour: 0, noIp: true })).toEqual({ allowed: false, reason: "ip_daily" });
  });

  it("the club hourly cap still applies to no-IP requests", () => {
    expect(leadRateDecision({ ipLast10Min: 0, ipLastDay: 0, orgLastHour: LEAD_LIMITS.perOrgHour, noIp: true })).toEqual({ allowed: false, reason: "club_hourly" });
  });

  it("no hash without an IP or without a secret (so the shared bucket applies)", () => {
    expect(hashClientIp(null, ORG, "synthetic-secret")).toBeNull();
    expect(hashClientIp("203.0.113.7", ORG, null)).toBeNull();
    expect(hashClientIp("203.0.113.7", ORG, "")).toBeNull();
  });

  it("the server action counts the null-hash rows when there is no hash", () => {
    expect(leadsAction).toMatch(/q\.is\("ip_hash", null\)/);
    expect(leadsAction).toMatch(/noIp: !ipHash/);
    expect(leadsAction).not.toMatch(/Promise\.resolve\(\{ count: 0 \}\)/);
  });
});

describe("contact_lead_submit (migration 20250420109100)", () => {
  it("limits match LEAD_LIMITS", () => {
    expect(sql).toContain(
      `'per_ip_10min', ${LEAD_LIMITS.perIp10Min}, 'per_ip_day', ${LEAD_LIMITS.perIpDay}, 'per_org_hour', ${LEAD_LIMITS.perOrgHour}`,
    );
    expect(sql).toContain(`'no_ip_10min', ${LEAD_LIMITS.noIp10Min}, 'no_ip_day', ${LEAD_LIMITS.noIpDay}`);
  });

  it("takes a per-club advisory lock and checks the shared bucket", () => {
    expect(sql).toMatch(/pg_advisory_xact_lock\(hashtext\('contact_lead_submit:' \|\| p_org::text\)\)/);
    expect(sql).toMatch(/ip_hash is null and created_at > now\(\) - interval '10 minutes'/);
    expect(sql).toMatch(/v_hash\s+text := nullif\(btrim\(coalesce\(p_ip_hash, ''\)\), ''\)/);
  });

  it("keeps the signature and the service-role-only grant", () => {
    expect(sql).toContain("create or replace function public.contact_lead_submit(");
    expect(sql).toMatch(/revoke all on function public\.contact_lead_submit\(uuid, text, text, text, text, text, boolean, text, text, text, uuid\) from public, anon, authenticated/);
    expect(sql).toMatch(/grant execute on function public\.contact_lead_submit\(uuid, text, text, text, text, text, boolean, text, text, text, uuid\) to service_role/);
  });
});

describe("site forms: in-memory limiter key", () => {
  it("requests without an IP share one bucket per club", () => {
    const a = siteFormLimiterKey(ORG, null);
    const b = siteFormLimiterKey(ORG, "  ");
    const c = siteFormLimiterKey(ORG, undefined);
    expect(a).toEqual({ key: `${ORG}:${SITE_FORM_NO_IP_BUCKET}`, noIp: true });
    expect(b).toEqual(a);
    expect(c).toEqual(a);
  });

  it("a real IP gets its own key that never equals the shared bucket", () => {
    const k = siteFormLimiterKey(ORG, "203.0.113.7");
    expect(k).toEqual({ key: `${ORG}:ip:203.0.113.7`, noIp: false });
    expect(siteFormLimiterKey(ORG, SITE_FORM_NO_IP_BUCKET).key).not.toBe(siteFormLimiterKey(ORG, null).key);
  });

  it("buckets are per club", () => {
    expect(siteFormLimiterKey(ORG, null).key).not.toBe(siteFormLimiterKey("10000000-0000-0000-0000-000000000002", null).key);
  });

  it("the shared bucket is smaller and fills up", () => {
    expect(SITE_FORM_LIMITS.noIp10Min).toBeLessThan(SITE_FORM_LIMITS.perIp10Min);
    const limiter = createRateLimiter({ limit: SITE_FORM_LIMITS.noIp10Min, windowMs: 10 * 60_000 });
    const { key } = siteFormLimiterKey(ORG, null);
    const now = 1_700_000_000_000;
    for (let i = 0; i < SITE_FORM_LIMITS.noIp10Min; i++) expect(limiter.check(key, now).ok).toBe(true);
    expect(limiter.check(key, now).ok).toBe(false);
  });

  it("the action uses the key helper and passes the IP hash to contact_lead_submit", () => {
    expect(siteAction).toMatch(/siteFormLimiterKey\(site\.orgId, ip\)/);
    expect(siteAction).toMatch(/bucket\.noIp \? noIpLimiter : limiter/);
    expect(siteAction).toMatch(/p_ip_hash: ipHash/);
    expect(siteAction).not.toMatch(/p_ip_hash: null/);
  });
});
