/**
 * Staff MFA gate (roadmap N10, SEC-23). Pure: no I/O, unit-tested.
 *
 * When a club requires MFA for staff (organizations.require_mfa_for_staff),
 * an admin or finance user whose session is not AAL2 must first enrol a TOTP
 * factor (no verified factor yet) or pass the challenge (has one). Coaches and
 * parents are never forced. The database enforces the same rule in has_role()
 * (migration 20250420109300): at AAL1 their admin / finance powers are off.
 */

export type MfaGate = "ok" | "enrol" | "challenge";

/** Where an AAL1 staff member goes: the account security page (enrol) or the code prompt. */
export const MFA_ENROL_PATH = "/auth/security";
export const MFA_CHALLENGE_PATH = "/auth/mfa";

export type Aal = "aal1" | "aal2" | null | undefined;

export function decideMfaGate(input: {
  /** The club requires MFA for staff. */
  required: boolean;
  /** The person holds admin or finance in the club (whatever the active mode). */
  staff: boolean;
  /** Assurance level of the current session (JWT `aal`). */
  aal: Aal;
  /** The account has at least one verified factor. */
  hasVerifiedFactor: boolean;
}): MfaGate {
  if (!input.required || !input.staff) return "ok";
  if (input.aal === "aal2") return "ok";
  return input.hasVerifiedFactor ? "challenge" : "enrol";
}

/**
 * Optional second step for anyone with a factor (coach, parent, or staff of a
 * club without the requirement): after a password / link / OAuth sign-in at
 * AAL1, a person who enrolled a factor is asked for the code.
 */
export function needsChallenge(aal: Aal, hasVerifiedFactor: boolean): boolean {
  return hasVerifiedFactor && aal !== "aal2";
}

/** The page of a gate, keeping a safe same-origin `next`. */
export function mfaGatePath(gate: Exclude<MfaGate, "ok">, next?: string | null): string {
  const base = gate === "enrol" ? `${MFA_ENROL_PATH}?setup=required` : MFA_CHALLENGE_PATH;
  if (!next) return base;
  const sep = base.includes("?") ? "&" : "?";
  return `${base}${sep}next=${encodeURIComponent(next)}`;
}

/** The `aal` claim of an access token (signature already checked by Supabase getUser()). */
export function aalFromAccessToken(token: string | null | undefined): Aal {
  if (!token) return null;
  const part = token.split(".")[1];
  if (!part) return null;
  try {
    const json = JSON.parse(Buffer.from(part.replace(/-/g, "+").replace(/_/g, "/"), "base64").toString("utf8")) as { aal?: unknown };
    return json.aal === "aal2" ? "aal2" : json.aal === "aal1" ? "aal1" : null;
  } catch {
    return null;
  }
}

/** Roles that lose their powers while the gate is not passed. */
export const MFA_STAFF_ROLES = ["admin", "finance"] as const;
