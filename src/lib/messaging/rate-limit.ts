import { createHmac, timingSafeEqual } from "node:crypto";
import { isIP } from "node:net";

/**
 * Spam protection for the public "Questions? Contact us" form, captcha-free:
 *   - a honeypot field humans never see (bots fill it)
 *   - a minimum fill time (bots post instantly)
 *   - a rate limit per hashed client IP and per club; the same limits are
 *     enforced inside public.contact_lead_submit() (keep both in sync with
 *     public.contact_lead_limits()).
 * The client IP is never stored: only an HMAC of (club, IP) with a server
 * secret, so the hash cannot be reversed or linked across clubs.
 */

export const LEAD_LIMITS = { perIp10Min: 3, perIpDay: 10, perOrgHour: 100, noIp10Min: 3, noIpDay: 10 } as const;

/** Submissions faster than this (ms after the form rendered) count as bots. */
export const MIN_FILL_MS = 2500;

/**
 * Counts for one request. With an IP hash, `ipLast10Min` / `ipLastDay` count
 * that hash's leads; without one (`noIp: true`) they count the club's shared
 * no-IP bucket (leads stored with no hash), which has its own small limits.
 */
export type LeadCounts = { ipLast10Min: number; ipLastDay: number; orgLastHour: number; noIp?: boolean };
export type RateDecision = { allowed: true } | { allowed: false; reason: "ip_burst" | "ip_daily" | "club_hourly" };

export function leadRateDecision(c: LeadCounts, limits: typeof LEAD_LIMITS = LEAD_LIMITS): RateDecision {
  const burst = c.noIp ? limits.noIp10Min : limits.perIp10Min;
  const daily = c.noIp ? limits.noIpDay : limits.perIpDay;
  if (c.ipLast10Min >= burst) return { allowed: false, reason: "ip_burst" };
  if (c.ipLastDay >= daily) return { allowed: false, reason: "ip_daily" };
  if (c.orgLastHour >= limits.perOrgHour) return { allowed: false, reason: "club_hourly" };
  return { allowed: true };
}

/**
 * Client IP for rate limiting. Only headers set by the hosting platform are
 * trusted:
 *   - on Vercel (env VERCEL set): `x-vercel-forwarded-for`, then `x-real-ip`.
 *     Both are written by Vercel's edge; a client-sent `x-forwarded-for`
 *     first entry is NOT used there (it can be spoofed).
 *   - elsewhere (local dev, self-hosting behind one proxy): `x-real-ip`, then
 *     the first `x-forwarded-for` entry.
 * Anything that is not a valid IPv4/IPv6 address reads as "no IP" (the caller
 * then uses the shared no-IP bucket).
 */
export function clientIpFrom(
  get: (name: string) => string | null,
  opts: { onVercel?: boolean } = {},
): string | null {
  const onVercel = opts.onVercel ?? Boolean(process.env.VERCEL);
  const first = (v: string | null | undefined) => v?.split(",")[0]?.trim() || "";
  const candidates = onVercel
    ? [first(get("x-vercel-forwarded-for")), first(get("x-real-ip"))]
    : [first(get("x-real-ip")), first(get("x-forwarded-for"))];
  for (const c of candidates) {
    if (c && c.length <= 64 && isIP(c) !== 0) return c;
  }
  return null;
}

/**
 * HMAC-SHA256(secret, scope|ip) as hex. Null without an IP or without a
 * secret: no hash is stored then (fail closed; the database puts the request
 * in the shared no-IP bucket).
 */
export function hashClientIp(ip: string | null, orgId: string, secret: string | null | undefined): string | null {
  if (!ip || !secret) return null;
  return createHmac("sha256", secret).update(`${orgId}|${ip}`).digest("hex");
}

/** Lifetime of a signed form timestamp. */
export const MAX_FORM_AGE_MS = 1000 * 60 * 60 * 24;

function renderedMac(ts: number, scope: string, secret: string): string {
  return createHmac("sha256", secret).update(`rendered-at|${scope}|${ts}`).digest("base64url");
}

/**
 * Server-issued form timestamp: "<epoch ms>.<HMAC>". The page renders it, the
 * form posts it back unchanged, so a bot cannot pick its own render time.
 */
export function signRenderedAt(ts: number, scope: string, secret: string): string {
  return `${Math.trunc(ts)}.${renderedMac(Math.trunc(ts), scope, secret)}`;
}

/** Epoch ms of a valid token, else null (missing, malformed, forged, no secret). */
export function verifyRenderedAt(token: string | null | undefined, scope: string, secret: string | null | undefined): number | null {
  if (!secret || typeof token !== "string" || token.length > 128) return null;
  const m = /^(\d{1,16})\.([A-Za-z0-9_-]{20,64})$/.exec(token);
  if (!m) return null;
  const ts = Number(m[1]);
  if (!Number.isSafeInteger(ts)) return null;
  const expected = Buffer.from(renderedMac(ts, scope, secret));
  const given = Buffer.from(m[2]);
  if (expected.length !== given.length || !timingSafeEqual(expected, given)) return null;
  return ts;
}

/**
 * Honeypot + time trap. `honeypot` is the hidden field's value; `renderedAt`
 * is the epoch ms the form was rendered (a hidden field), `now` the server time.
 */
export function looksLikeBot(honeypot: string | null | undefined, renderedAt: number | null | undefined, now: number): boolean {
  if (honeypot && honeypot.trim() !== "") return true;
  if (typeof renderedAt !== "number" || !Number.isFinite(renderedAt)) return true;
  const elapsed = now - renderedAt;
  return elapsed < MIN_FILL_MS || elapsed > MAX_FORM_AGE_MS;
}
