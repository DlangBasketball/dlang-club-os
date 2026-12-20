/**
 * PAY-27 — "never charge anyone automatically". Off-session card charges
 * (autopay) need BOTH an explicit platform switch (env AUTOPAY_ENABLED=true,
 * default off) AND the club's own setting. With the platform switch off no
 * code path creates an off_session charge, the autopay UI is hidden and
 * families pay each instalment themselves. Pure; no server-only imports.
 */
export function autopayPlatformEnabled(flag: string | null | undefined = process.env.AUTOPAY_ENABLED): boolean {
  return (flag ?? "").trim().toLowerCase() === "true";
}

/** Effective club autopay: platform switch AND club setting. */
export function autopayAllowed(clubSetting: boolean, flag?: string | null): boolean {
  return clubSetting === true && autopayPlatformEnabled(flag === undefined ? process.env.AUTOPAY_ENABLED : flag);
}
