/**
 * One payable Stripe Checkout session per invoice (PAY-10). Pure decisions;
 * the Stripe calls and the invoice_checkout_sessions writes live in
 * src/lib/stripe-connect.ts (createInvoiceCheckout).
 *
 *   * reuse an OPEN session for the same invoice / instalment / amount /
 *     currency / account that still has REUSE_MARGIN_MS before it expires;
 *   * every other open session of the invoice is expired at Stripe before a
 *     new one is created (an old amount can no longer be paid);
 *   * a session that COMPLETED recently for at least the amount now due
 *     blocks a new one (the webhook may not have booked it yet);
 *   * nothing is created when nothing is due;
 *   * Stripe create calls carry an idempotency key per invoice + instalment +
 *     amount + currency + 30-minute window, so concurrent clicks get the
 *     same session;
 *   * a create that Stripe REPLAYS (same key) is checked at Stripe: if that
 *     session was expired meanwhile (e.g. its row could not be stored), the
 *     next attempt uses a fresh key (attempt suffix), so a retry never hands
 *     out an expired URL. Attempts are numbered, not random, so concurrent
 *     clicks still converge on one session.
 */
export const SESSION_TTL_MS = 60 * 60 * 1000; // Stripe allows 30 min - 24 h
export const REUSE_MARGIN_MS = 10 * 60 * 1000;
export const RECENT_COMPLETE_MS = 3 * 24 * 60 * 60 * 1000;
const KEY_WINDOW_MS = 30 * 60 * 1000;

export type StoredSession = {
  stripe_session_id: string;
  installment_id: string | null;
  stripe_account_id: string | null;
  amount_minor: number;
  currency: string;
  url: string;
  status: "open" | "complete" | "expired" | string;
  expires_at: string;
};

export type CheckoutRequest = {
  invoiceId: string;
  installmentId: string | null;
  accountId: string | null;
  amountMinor: number;
  currency: string;
  now: number;
};

export type ReusePlan =
  | { kind: "nothing_due" }
  | { kind: "reuse"; session: StoredSession; expire: StoredSession[] }
  | { kind: "create"; expire: StoredSession[] };

const same = (s: StoredSession, r: CheckoutRequest) =>
  (s.installment_id ?? null) === (r.installmentId ?? null)
  && (s.stripe_account_id ?? null) === (r.accountId ?? null)
  && Number(s.amount_minor) === r.amountMinor
  && s.currency.toUpperCase() === r.currency.toUpperCase();

/** What to do with the invoice's stored OPEN sessions (newest first preferred). */
export function planCheckout(open: StoredSession[], r: CheckoutRequest): ReusePlan {
  if (!Number.isFinite(r.amountMinor) || r.amountMinor <= 0) return { kind: "nothing_due" };
  const live = open.filter((s) => s.status === "open");
  const candidates = live
    .filter((s) => same(s, r) && Date.parse(s.expires_at) - r.now > REUSE_MARGIN_MS && Boolean(s.url))
    .sort((a, b) => Date.parse(b.expires_at) - Date.parse(a.expires_at));
  const reuse = candidates[0] ?? null;
  const expire = live.filter((s) => s !== reuse);
  return reuse ? { kind: "reuse", session: reuse, expire } : { kind: "create", expire };
}

/** A Stripe session that already completed and may still be on its way to the ledger. */
export function blocksNewCheckout(
  s: { status: string | null; payment_status?: string | null; amount_total?: number | null; created?: number | null },
  amountMinor: number,
  now: number,
): boolean {
  // Delayed methods (SEPA / ACH) complete as "unpaid" and settle days later: block them too while recent.
  if (s.status !== "complete") return false;
  const createdMs = (s.created ?? 0) * 1000;
  if (!createdMs || now - createdMs > RECENT_COMPLETE_MS) return false;
  return (s.amount_total ?? 0) >= amountMinor;
}

/**
 * Idempotency key for checkout.sessions.create (Stripe keeps keys 24 h). The
 * request parameters must be identical for a replay, so `payer` (a short
 * hash of the payer email) is part of the key and expires_at is fixed per
 * window (checkoutExpiresAt).
 */
export function checkoutIdempotencyKey(
  r: Omit<CheckoutRequest, "accountId">, variant: "types" | "auto", payer = "", attempt = 0,
): string {
  const window = Math.floor(r.now / KEY_WINDOW_MS);
  const n = Number.isInteger(attempt) && attempt > 0 ? `-a${attempt}` : "";
  return `cs-${r.invoiceId}-${r.installmentId ?? "full"}-${r.amountMinor}-${r.currency.toUpperCase()}-${window}-${variant}${payer ? `-${payer}` : ""}${n}`;
}

/** Fresh keys tried per create before giving up (each one only after the previous key's session proved dead). */
export const MAX_CHECKOUT_ATTEMPTS = 5;

/** True when Stripe answered a create from its idempotency cache (the body is the ORIGINAL response, so its status may be stale). */
export function wasIdempotentReplay(s: { lastResponse?: { headers?: Record<string, string | string[] | undefined> } | null }): boolean {
  const h = s.lastResponse?.headers;
  if (!h) return false;
  const v = h["idempotent-replayed"] ?? h["Idempotent-Replayed"];
  return (Array.isArray(v) ? v[0] : v)?.toString().toLowerCase() === "true";
}

/** expires_at for Stripe (unix seconds): end of the current 30-minute key window + 1 h (60-90 min from now). */
export function checkoutExpiresAt(now: number): number {
  const windowEnd = (Math.floor(now / KEY_WINDOW_MS) + 1) * KEY_WINDOW_MS;
  return Math.floor((windowEnd + SESSION_TTL_MS) / 1000);
}

/** Short, non-reversible tag of the payer email for the idempotency key (FNV-1a, hex). */
export function payerTag(email: string | null | undefined): string {
  const s = (email ?? "").trim().toLowerCase();
  if (!s) return "";
  let h = 0x811c9dc5;
  for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 0x01000193) >>> 0; }
  return h.toString(16).padStart(8, "0");
}
