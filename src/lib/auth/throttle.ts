import "server-only";
import { createHash } from "node:crypto";
import { headers } from "next/headers";
import { clientIpFrom } from "@/lib/messaging/rate-limit";
import { createRateLimiter } from "@/lib/website/rate-limit";

/**
 * Throttles of the sign-in endpoints that run through the app server
 * (password sign-in, reset e-mails, sign-in links, MFA codes, invite links).
 * Per instance and in memory, on top of Supabase Auth's own rate limits. The
 * keys are an IP bucket and a hash of the e-mail / account, so one address
 * cannot be hammered from many IPs and one IP cannot spray many addresses.
 * A throttled request gets the same generic answer as any failure.
 */
export type AuthThrottleKind = "password" | "resetEmail" | "linkEmail" | "mfa" | "invite" | "pairing";

const LIMITS: Record<AuthThrottleKind, { perIp: number; perSubject: number; windowMs: number }> = {
  // Per-IP limits are generous on purpose: a gym, school or club Wi-Fi puts a
  // whole team behind one address on a training night. Password guessing is
  // stopped by the per-account limits (and Supabase Auth's own limits).
  password: { perIp: 120, perSubject: 8, windowMs: 10 * 60_000 },
  resetEmail: { perIp: 40, perSubject: 3, windowMs: 30 * 60_000 },
  linkEmail: { perIp: 40, perSubject: 3, windowMs: 30 * 60_000 },
  mfa: { perIp: 120, perSubject: 6, windowMs: 5 * 60_000 },
  invite: { perIp: 30, perSubject: 10, windowMs: 10 * 60_000 },
  // Player pairing codes (signed out, 6 characters). The database also locks a
  // device after 5 wrong codes; this caps one network that rotates devices.
  pairing: { perIp: 40, perSubject: 10, windowMs: 15 * 60_000 },
};

const limiters = Object.fromEntries(
  (Object.keys(LIMITS) as AuthThrottleKind[]).map((k) => [
    k,
    {
      ip: createRateLimiter({ limit: LIMITS[k].perIp, windowMs: LIMITS[k].windowMs }),
      subject: createRateLimiter({ limit: LIMITS[k].perSubject, windowMs: LIMITS[k].windowMs }),
    },
  ]),
) as Record<AuthThrottleKind, { ip: ReturnType<typeof createRateLimiter>; subject: ReturnType<typeof createRateLimiter> }>;

/** Stable, non-reversible key of an e-mail address or account id. */
export function subjectKey(subject: string): string {
  return createHash("sha256").update(subject.trim().toLowerCase(), "utf8").digest("hex").slice(0, 32);
}

/** True when the request may go ahead (both buckets are counted). */
export async function allowAuthAttempt(kind: AuthThrottleKind, subject: string): Promise<boolean> {
  const h = await headers();
  const ip = clientIpFrom((n) => h.get(n)) ?? "unknown";
  const l = limiters[kind];
  const byIp = l.ip.check(`${kind}:${ip}`).ok;
  const bySubject = l.subject.check(`${kind}:${subjectKey(subject)}`).ok;
  return byIp && bySubject;
}

/** Test hook: clear every bucket. */
export function resetAuthThrottle(): void {
  for (const l of Object.values(limiters)) {
    l.ip.reset();
    l.subject.reset();
  }
}
