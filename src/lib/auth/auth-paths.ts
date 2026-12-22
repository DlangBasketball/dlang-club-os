import { isSafeNextPath } from "./safe-next";

/**
 * Pure helpers of the sign-in flows (N10): callback links, the reason a link
 * failed and where the visitor goes next. Unit-tested.
 */

export const UPDATE_PASSWORD_PATH = "/auth/update-password";
export const FORGOT_PASSWORD_PATH = "/auth/forgot-password";
export const INVITE_PATH_PREFIX = "/auth/invite/";

/** /auth/callback?token_hash=…&type=…&next=… (verifyOtp; works on any device). */
export function authCallbackPath(opts: { tokenHash: string; type: string; next?: string | null }): string {
  const q = new URLSearchParams({ token_hash: opts.tokenHash, type: opts.type });
  if (opts.next && isSafeNextPath(opts.next)) q.set("next", opts.next);
  return `/auth/callback?${q.toString()}`;
}

/** Why an e-mail / OAuth link failed, from GoTrue's error / error_code / error_description. */
export type LinkFailure = "expired" | "used" | "denied" | "invalid";

export function linkFailureReason(p: { error?: string | null; code?: string | null; description?: string | null; verifyError?: string | null }): LinkFailure {
  const code = (p.code ?? "").toLowerCase();
  const text = `${p.error ?? ""} ${p.description ?? ""} ${p.verifyError ?? ""}`.toLowerCase();
  if (code === "otp_expired" || code === "flow_state_expired" || /expired/.test(text)) return "expired";
  if (/already (been )?used|already confirmed|consumed/.test(text)) return "used";
  if ((p.error ?? "").toLowerCase() === "access_denied" && code !== "otp_expired") return code ? "invalid" : "denied";
  return "invalid";
}

/**
 * Where a failed link sends a visitor who is not signed in:
 *  - a password-reset link -> the forgot-password page (ask for a new one);
 *  - an invite link        -> the invite page itself (it offers to sign in);
 *  - anything else         -> /login with the reason and a one-tap resend.
 */
export function failedLinkDestination(reason: LinkFailure, next: string | null | undefined): string {
  const safe = next && isSafeNextPath(next) ? next : null;
  if (safe === UPDATE_PASSWORD_PATH || safe?.startsWith(`${UPDATE_PASSWORD_PATH}?`)) return `${FORGOT_PASSWORD_PATH}?error=${reason}`;
  if (safe?.startsWith(INVITE_PATH_PREFIX)) return safe;
  const keep = safe ? `&redirect=${encodeURIComponent(safe)}` : "";
  return `/login?error=link&reason=${reason}${keep}`;
}

/** Login page: the message key of ?error=link&reason=… (or of an OAuth error). */
export function loginErrorKey(error: string | null, reason: string | null): string | null {
  if (error === "link") {
    if (reason === "expired") return "authFlows.link.expired";
    if (reason === "used") return "authFlows.link.used";
    if (reason === "denied") return "authFlows.link.denied";
    return "authFlows.link.invalid";
  }
  if (error === "oauth") return "authFlows.oauth.failed";
  return null;
}
