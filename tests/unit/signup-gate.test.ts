import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { signupEnvEnabled } from "@/lib/platform/signup-gate";
import { demoErrorKey, demoRequestSchema } from "@/lib/platform/demo-request-schema";
import { PROVISION_ERRORS, friendlyError, tenantSignupSchema } from "@/lib/platform/validation";

const gateSql = readFileSync(path.resolve(__dirname, "../../supabase/migrations/20250420108700_signup_gate.sql"), "utf8");

describe("signup gate: env flag", () => {
  it("is closed unless explicitly 'true'", () => {
    for (const v of [undefined, "", "false", "0", "no", "1", "yes", "TRUEISH"]) expect(signupEnvEnabled(v), String(v)).toBe(false);
    for (const v of ["true", "TRUE", " true "]) expect(signupEnvEnabled(v), v).toBe(true);
  });

  it("the database setting defaults to closed and provision_tenant checks it", () => {
    expect(gateSql).toMatch(/values \('public_signup_enabled', 'false'::jsonb/);
    expect(gateSql).toMatch(/if not public\.public_signup_enabled\(\) and not public\.is_platform_admin\(\) then\s+raise exception 'SIGNUP_CLOSED'/);
    expect(PROVISION_ERRORS.SIGNUP_CLOSED).toBeTruthy();
    expect(friendlyError("SIGNUP_CLOSED")).toBe(PROVISION_ERRORS.SIGNUP_CLOSED);
  });

  it("platform_lead_submit is service-role only", () => {
    expect(gateSql).toMatch(/revoke all on function public\.platform_lead_submit\([^)]*\) from public, anon, authenticated;/);
    expect(gateSql).toMatch(/grant execute on function public\.platform_lead_submit\([^)]*\) to service_role;/);
  });
});

describe("signup schema accepts sport packs", () => {
  const base = { name: "Synthetic Club", slug: "synthetic-club", sport: "volleyball", country: "CH", currency: "CHF" };
  it("defaults to none (the database derives the pack from the sport)", () => {
    expect(tenantSignupSchema.parse(base).sportPacks).toEqual([]);
  });
  it("takes valid codes, rejects bad ones and more than 10", () => {
    expect(tenantSignupSchema.parse({ ...base, sportPacks: ["volleyball", "multi_sport"] }).sportPacks).toEqual(["volleyball", "multi_sport"]);
    expect(tenantSignupSchema.safeParse({ ...base, sportPacks: ["Bad Code"] }).success).toBe(false);
    expect(tenantSignupSchema.safeParse({ ...base, sportPacks: Array.from({ length: 11 }, (_, i) => `pack_${i}`) }).success).toBe(false);
  });
});

describe("book a demo form", () => {
  const ok = { name: "Synthetic Person", email: "Person@Example.test", organization: "Synthetic FC", phone: "", role: "", sport: "handball", country: "CH", athletesBand: "75_180", message: "", consent: true as const };
  it("validates and normalises", () => {
    const p = demoRequestSchema.parse(ok);
    expect(p.email).toBe("person@example.test");
    expect(p.phone).toBeNull();
    expect(p.role).toBeNull();
    expect(p.message).toBeNull();
  });
  it("requires consent, a valid email and an organization", () => {
    expect(demoRequestSchema.safeParse({ ...ok, consent: false }).success).toBe(false);
    expect(demoRequestSchema.safeParse({ ...ok, email: "nope" }).success).toBe(false);
    expect(demoRequestSchema.safeParse({ ...ok, organization: " " }).success).toBe(false);
    expect(demoRequestSchema.safeParse({ ...ok, athletesBand: "huge" }).success).toBe(false);
    expect(demoRequestSchema.safeParse({ ...ok, country: "ch" }).success).toBe(false);
  });
  it("maps database errors to catalog keys", () => {
    expect(demoErrorKey("RATE_LIMITED")).toBe("signupGate.demo.errors.rateLimited");
    expect(demoErrorKey("CONSENT_REQUIRED")).toBe("signupGate.demo.errors.consent");
    expect(demoErrorKey('new row violates check constraint "platform_leads_email_chk"')).toBe("signupGate.demo.errors.invalid");
    expect(demoErrorKey("boom")).toBe("signupGate.demo.errors.generic");
  });
});
