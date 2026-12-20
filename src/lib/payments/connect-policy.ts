/**
 * Stripe Connect policy (PAY-20). Pure, no server-only imports, so it is unit
 * testable. DLANG never holds club money: charges go to the club's own
 * connected account. The legacy "platform account" mode is allowed only when
 * STRIPE_CONNECT_REQUIRED is explicitly "false" AND the platform key is a
 * Stripe TEST key (local development); never with a live key.
 */
export function connectRequired(flag: string | null | undefined): boolean {
  return (flag ?? "").trim().toLowerCase() !== "false";
}

export function platformFallbackAllowed(flag: string | null | undefined, secretKey: string | null | undefined): boolean {
  if (connectRequired(flag)) return false;
  return /^(sk|rk)_test_/.test((secretKey ?? "").trim());
}
