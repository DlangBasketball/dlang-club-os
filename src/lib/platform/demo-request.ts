"use server";

import { headers } from "next/headers";
import { getTranslations } from "@/lib/i18n/server";
import { logError } from "@/lib/log";
import { createAdminClient } from "@/lib/supabase/admin";
import { clientIpFrom, hashClientIp, looksLikeBot } from "@/lib/messaging/rate-limit";
import { demoErrorKey, demoRequestSchema, type DemoRequestInput } from "./demo-request-schema";

export type DemoRequestResult = { ok: true; message: string } | { ok: false; error: string };

/**
 * Stores a "Book a demo" request in platform_leads (migration 20250420108700).
 * Public and signed-out: the honeypot + fill-time trap drop bots silently, the
 * client IP is only kept as an HMAC, and platform_lead_submit() (service role
 * only) enforces the rate limits. Returns no data: nothing about the platform,
 * other leads or any club is exposed.
 */
export async function submitDemoRequest(input: DemoRequestInput): Promise<DemoRequestResult> {
  const t = await getTranslations();
  const p = demoRequestSchema.safeParse(input);
  if (!p.success) {
    const consent = p.error.issues.some((i) => i.path[0] === "consent");
    return { ok: false, error: t(consent ? "signupGate.demo.errors.consent" : "signupGate.demo.errors.invalid") };
  }
  const v = p.data;
  if (looksLikeBot(v.website, v.renderedAt ?? null, Date.now())) return { ok: true, message: t("signupGate.demo.thanks") };

  const hdrs = await headers();
  const ip = clientIpFrom((n) => hdrs.get(n));
  const secret = process.env.CONTACT_FORM_SECRET || process.env.CRON_SECRET || process.env.SUPABASE_SERVICE_ROLE_KEY || "";
  const ipHash = hashClientIp(ip, "platform-demo", secret);

  const { error } = await createAdminClient().rpc("platform_lead_submit", {
    p_name: v.name,
    p_email: v.email,
    p_organization: v.organization,
    p_consent: v.consent,
    p_phone: v.phone,
    p_role: v.role,
    p_sport: v.sport,
    p_country: v.country,
    p_athletes_band: v.athletesBand,
    p_message: v.message,
    p_locale: t.locale,
    p_source: "/signup",
    p_ip_hash: ipHash,
  });
  if (error) {
    const key = demoErrorKey(error.message);
    if (key === "signupGate.demo.errors.generic") logError("platform.demo_request", error);
    return { ok: false, error: t.dynamic(key) };
  }
  return { ok: true, message: t("signupGate.demo.thanks") };
}
