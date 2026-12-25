/**
 * OPS-27 (CLAUDE.md section 8, nFADP / GDPR): photo and media consent is
 * separate, freely given and OPTIONAL. It never blocks a registration, a
 * camp booking or onboarding, whatever a consent form row says. The
 * database enforces the same rule (trigger consent_forms_media_optional,
 * migration 20250420108200); the pattern below mirrors its regular
 * expression (tests/unit/payments-auth-wave2.test.ts checks they match).
 */
export const MEDIA_CONSENT_KEY_PATTERN = "^(media|photo|photos|image|images|picture|pictures)([_-]?(consent|release|rights))?$";
const MEDIA_RE = new RegExp(MEDIA_CONSENT_KEY_PATTERN, "i");

export function isMediaConsentKey(key: string | null | undefined): boolean {
  return MEDIA_RE.test((key ?? "").trim());
}

/** Effective "required" flag of a consent form: media / photo consent is never required. */
export function consentRequired(key: string | null | undefined, isRequired: boolean | null | undefined): boolean {
  return Boolean(isRequired) && !isMediaConsentKey(key);
}
