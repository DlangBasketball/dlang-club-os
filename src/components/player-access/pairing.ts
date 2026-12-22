/**
 * Pure helpers for the "Set up my child's phone" screen (client-safe, unit
 * tested in tests/unit/player-access.test.ts).
 */

/** 8 characters, no look-alikes (0/O, 1/I/L). Must match the server's generator. */
export const PAIR_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
export const PAIR_CODE_TTL_MS = 10 * 60 * 1000;

/** "ABCD2345" -> "ABCD-2345" (easier to read out and type). */
export function formatPairCode(code: string): string {
  const c = code.replace(/[^A-Za-z0-9]/g, "").toUpperCase();
  return c.length === 8 ? `${c.slice(0, 4)}-${c.slice(4)}` : c;
}

/** Milliseconds left until `expiresAt` (never negative). */
export function remainingMs(expiresAt: string, now: number = Date.now()): number {
  const end = Date.parse(expiresAt);
  return Number.isFinite(end) ? Math.max(0, end - now) : 0;
}

/** Countdown text "m:ss" (locale-neutral digits; announced via aria-live). */
export function formatCountdown(ms: number): string {
  const total = Math.ceil(Math.max(0, ms) / 1000);
  const m = Math.floor(total / 60);
  const s = total % 60;
  return `${m}:${String(s).padStart(2, "0")}`;
}

/** QR payload: the child's phone opens the pairing page with the code filled in. */
export function pairUrl(origin: string, code: string): string {
  return `${origin.replace(/\/+$/, "")}/player/pair?code=${encodeURIComponent(code.replace(/[^A-Za-z0-9]/g, "").toUpperCase())}`;
}

/** A link token from an e-mail: opaque, URL-safe, long enough; never an id. */
export function isPlayerLinkToken(token: string): boolean {
  return /^[A-Za-z0-9_-]{16,200}$/.test(token);
}
