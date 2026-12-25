/**
 * Same-origin redirect targets only (login `?redirect=`, auth callback
 * `?next=`, role switch, join).
 *
 * Accepted: a relative path that starts with exactly one "/" ("/x", "/x?y#z").
 * Rejected: "//host", "/\\host", any backslash, any whitespace or control
 * character (browsers strip tab/CR/LF, so "/\t/host" becomes "//host"),
 * an encoded "/" or "\\" right after the leading slash ("/%2F/host",
 * "/%5Chost"), a scheme-like first segment ("/javascript:..."), and anything
 * longer than 512 characters. As a last guard the path is resolved against a
 * sentinel origin and must stay on it.
 */
const SENTINEL = "http://same-origin.invalid";

export function isSafeNextPath(next: string | null | undefined): next is string {
  if (typeof next !== "string" || next.length === 0 || next.length > 512) return false;
  if (!/^\/(?![\/\\])/.test(next)) return false;
  if (next.includes("\\")) return false;
  // eslint-disable-next-line no-control-regex
  if (/[\s\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028\u2029\ufeff]/.test(next)) return false;
  if (/^\/%(2f|5c)/i.test(next)) return false;
  if (/^\/[a-z][a-z0-9+.-]*:/i.test(next)) return false;
  try {
    return new URL(next, SENTINEL).origin === SENTINEL;
  } catch {
    return false;
  }
}

/** The path if it is a safe same-origin target, else the fallback. */
export function safeRedirectPath(next: string | null | undefined, fallback = "/"): string {
  return isSafeNextPath(next) ? next : fallback;
}
