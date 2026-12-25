"use server";

import { headers } from "next/headers";
import { after } from "next/server";
import { env } from "@/lib/env";
import { getTranslations } from "@/lib/i18n/server";
import { logError } from "@/lib/log";
import { createAdminClient } from "@/lib/supabase/admin";
import { clientIpFrom, hashClientIp, looksLikeBot } from "@/lib/messaging/rate-limit";
import { demoErrorKey, demoRequestSchema, type DemoRequestInput } from "./demo-request-schema";
import { DEMO_FORM_SCOPE, readDemoFormToken } from "./demo-request-token";
import { notifySalesOfLead } from "./lead-notify";

export type DemoRequestResult = { ok: true; message: string } | { ok: false; error: string };

/**
 * Stores a "Book a demo" request in platform_leads (migrations 20250420108700
 * and 20250420109000). Public and signed-out:
 *   - the honeypot and the fill-time trap drop bots silently; the render time
 *     is a server-signed token (HMAC), so a bot cannot fake it;
 *   - the client IP comes from the platform's trusted header and is kept only
 *     as an HMAC (CONTACT_FORM_SECRET); without an IP or a secret the database
 *     uses one shared, small no-IP bucket;
 *   - platform_lead_submit() (service role only) enforces the rate limits
 *     under an advisory lock.
 * Without CONTACT_FORM_SECRET (production) the form refuses: fail closed.
 * Returns no data: nothing about the platform, other leads or any club.
 */
export async function submitDemoRequest(input: DemoRequestInput): Promise<DemoRequestResult> {
  const t = await getTranslations();
  const p = demoRequestSchema.safeParse(input);
  if (!p.success) {
    const consent = p.error.issues.some((i) => i.path[0] === "consent");
    return { ok: false, error: t(consent ? "signupGate.demo.errors.consent" : "signupGate.demo.errors.invalid") };
  }
  const v = p.data;

  const secret = env.contactFormSecret();
  if (!secret) {
    logError("platform.demo_request", "CONTACT_FORM_SECRET is not configured");
    return { ok: false, error: t("signupGate.demo.errors.generic") };
  }
  if (looksLikeBot(v.website, readDemoFormToken(v.renderedToken), Date.now())) {
    return { ok: true, message: t("signupGate.demo.thanks") };
  }

  const hdrs = await headers();
  const ip = clientIpFrom((n) => hdrs.get(n));
  const ipHash = hashClientIp(ip, DEMO_FORM_SCOPE, secret);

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
    // Only the database error code is logged, never the lead's details.
    if (key === "signupGate.demo.errors.generic") logError("platform.demo_request", error.code ?? "rpc-error");
    return { ok: false, error: t.dynamic(key) };
  }
  after(() =>
    notifySalesOfLead({ organization: v.organization, sport: v.sport, country: v.country, athletesBand: v.athletesBand }),
  );
  return { ok: true, message: t("signupGate.demo.thanks") };
}
