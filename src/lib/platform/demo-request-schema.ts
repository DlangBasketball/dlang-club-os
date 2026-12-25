import { z } from "zod";

/** "Book a demo" form (shown on /signup while self-serve signup is closed). */
export const ATHLETE_BANDS = ["lt75", "75_180", "180_400", "gt400"] as const;

const optText = (max: number) =>
  z.preprocess((v) => (typeof v === "string" ? (v.trim() ? v.trim() : null) : v ?? null), z.string().max(max).nullable());

export const demoRequestSchema = z.object({
  name: z.string().trim().min(1).max(120),
  email: z.string().trim().toLowerCase().email().max(254),
  organization: z.string().trim().min(1).max(160),
  phone: z.preprocess(
    (v) => (typeof v === "string" ? (v.trim() ? v.trim() : null) : v ?? null),
    z.string().max(40).regex(/^[+0-9 ().\-/]{4,40}$/).nullable(),
  ),
  role: optText(80),
  sport: z.preprocess((v) => (v === "" ? null : v ?? null), z.string().regex(/^[a-z][a-z0-9_]{1,31}$/).nullable()),
  country: z.preprocess((v) => (v === "" ? null : v ?? null), z.string().regex(/^[A-Z]{2}$/).nullable()),
  athletesBand: z.preprocess((v) => (v === "" ? null : v ?? null), z.enum(ATHLETE_BANDS).nullable()),
  message: optText(3000),
  consent: z.literal(true),
  /** honeypot (must stay empty) */
  website: z.string().max(500).optional().default(""),
  /** server-signed render time "<epoch ms>.<HMAC>" (time trap; see demo-request-token.ts) */
  renderedToken: z.string().max(128).nullable().optional(),
});
export type DemoRequestInput = z.input<typeof demoRequestSchema>;

/** DB error -> catalog key under signupGate.demo.errors. */
export function demoErrorKey(message: string | null | undefined): string {
  const m = message ?? "";
  if (/RATE_LIMITED/.test(m)) return "signupGate.demo.errors.rateLimited";
  if (/CONSENT_REQUIRED|platform_leads_consent_chk/.test(m)) return "signupGate.demo.errors.consent";
  if (/platform_leads_.*_chk/.test(m)) return "signupGate.demo.errors.invalid";
  return "signupGate.demo.errors.generic";
}
