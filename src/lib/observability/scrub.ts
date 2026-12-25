import { redact } from "@/lib/log";

/**
 * Scrubbing for anything that leaves the deployment for an external error
 * tracker (Sentry EU). Stricter than the log redactor in src/lib/log.ts:
 *
 * - everything `redact()` masks (emails, IBANs, API keys, JWTs, phones);
 * - auth material: `Bearer ...`, Supabase auth cookies (`sb-...-auth-token`),
 *   URL parameters such as `token`, `code`, `access_token`, `signature`;
 * - Postgres error details that echo row values (`Key (...)=(...)`,
 *   `Failing row contains (...)`), which can hold children's names and dates;
 * - object keys that describe a person (name, child, guardian, address,
 *   birth date, health, notes, cookies, sessions, IP) are dropped to
 *   "[redacted]" whatever the value.
 *
 * Opaque ids (UUIDs) are kept: they are needed to find the record and do not
 * identify a person outside the app.
 */
const EXTRA_PATTERNS: [RegExp, string][] = [
  [/\bBearer\s+[A-Za-z0-9._~+/=-]{8,}/gi, "Bearer [token]"],
  [/\bsb-[a-z0-9-]+-auth-token(?:\.\d+)?=[^;\s]+/gi, "sb-auth-token=[token]"],
  [/([?&](?:token|code|access_token|refresh_token|id_token|key|secret|signature|sig|password|email)=)[^&#\s"']+/gi, "$1[redacted]"],
  [/(\bKey \([^)]*\)=\()[^)]*\)/g, "$1[redacted])"],
  [/(\bFailing row contains \()[\s\S]*?\)(?=\.|\s|$)/g, "$1[redacted])"],
];

const PERSON_KEYS =
  /pass|token|secret|key|authorization|auth|cookie|session|iban|ssn|dob|birth|medical|allerg|condition|health|email|phone|name|first|last|child|athlete|guardian|parent|address|street|zip|postcode|note|comment|message|ip_?addr|^ip$/i;

/** Keys that are known to be safe ids or technical tags, never person data. */
const SAFE_KEYS = new Set(["orgId", "requestId", "ref", "context", "route", "method", "router", "region", "errorType"]);

const UUID = /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi;

function scrubString(s: string): string {
  // UUIDs are kept as they are (the phone pattern would otherwise eat digit runs in them).
  const ids: string[] = [];
  let out = s.replace(UUID, (m) => `\u0000${ids.push(m) - 1}\u0000`);
  for (const [re, rep] of EXTRA_PATTERNS) out = out.replace(re, rep);
  out = String(redact(out));
  return out.replace(/\u0000(\d+)\u0000/g, (_, i: string) => ids[Number(i)] ?? "");
}

/** Deep-scrub any value for an external error tracker. */
export function scrubForTracker(value: unknown, depth = 0): unknown {
  if (depth > 6) return "[truncated]";
  if (typeof value === "string") return scrubString(value);
  if (Array.isArray(value)) return value.slice(0, 50).map((v) => scrubForTracker(v, depth + 1));
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
      out[k] = !SAFE_KEYS.has(k) && PERSON_KEYS.test(k) ? "[redacted]" : scrubForTracker(v, depth + 1);
    }
    return out;
  }
  return value;
}

/** Scrub a flat tag map (Sentry tags must stay strings). */
export function scrubTags(tags: Record<string, string>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(tags)) {
    out[k] = !SAFE_KEYS.has(k) && PERSON_KEYS.test(k) ? "[redacted]" : scrubString(String(v)).slice(0, 200);
  }
  return out;
}

export function scrubText(s: string): string {
  return scrubString(s);
}

export { isEuSentryHost } from "./sentry-region";
