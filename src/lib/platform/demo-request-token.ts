import "server-only";
import { env } from "@/lib/env";
import { signRenderedAt, verifyRenderedAt } from "@/lib/messaging/rate-limit";

/** Scope of the signed render time of the "Book a demo" form. */
export const DEMO_FORM_SCOPE = "platform-demo";

/**
 * Signed render time for the demo form (the fill-time trap). Null when
 * CONTACT_FORM_SECRET is missing: the form still renders, but submissions are
 * refused until the secret is configured (fail closed).
 */
export function issueDemoFormToken(now: number = Date.now()): string | null {
  const secret = env.contactFormSecret();
  return secret ? signRenderedAt(now, DEMO_FORM_SCOPE, secret) : null;
}

/** Render time of a genuine token, else null. */
export function readDemoFormToken(token: string | null | undefined): number | null {
  return verifyRenderedAt(token, DEMO_FORM_SCOPE, env.contactFormSecret());
}
