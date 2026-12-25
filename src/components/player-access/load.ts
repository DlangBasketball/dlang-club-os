import "server-only";
import { cache } from "react";
import { getSessionUser } from "@/lib/auth/get-user";
import * as data from "@/lib/player/data";
import type * as C from "@/lib/player/contract";
import { PLAYER_PORTAL_DEFAULTS } from "@/lib/player/contract";

/**
 * Parent / admin side of the player portal (spec 2026-12-player-portal,
 * stream C): thin, failure-tolerant wrappers over the stream A loaders in
 * `@/lib/player/data`. A loader failure becomes `{ error }` so every page has
 * an error state instead of a crash. The org is always the session's.
 */
export type Loaded<T> = { ok: true; data: T; error: null } | { ok: false; data: null; error: string };

async function safe<T>(fn: () => Promise<T>): Promise<Loaded<T>> {
  try {
    return { ok: true, data: await fn(), error: null };
  } catch (e) {
    return { ok: false, data: null, error: e instanceof Error ? e.message : "error" };
  }
}

/**
 * Portal live for the signed-in user's club: the `player_portal` feature AND
 * the club switch `player_portal_enabled` (same rule as public.player_portal_on).
 * Off: the parent app is unchanged. Cached per request by React.
 */
export const playerPortalOn = cache(async (): Promise<boolean> => {
  const me = await getSessionUser();
  if (!me?.orgId) return false;
  try {
    return await data.isPlayerPortalOn();
  } catch {
    return false;
  }
});

/** One row per child of the signed-in guardian (empty when the flag is off). */
export async function loadGuardianAccounts(): Promise<Loaded<C.GuardianPlayerAccount[]>> {
  return safe(() => data.listGuardianPlayerAccounts());
}

export async function loadDevices(athleteId: string): Promise<Loaded<C.PlayerDevice[]>> {
  return safe(() => data.listPlayerDevices(athleteId));
}

/** "Book and pay in the app" switch of one child (guardian or club admin; 109900). */
export async function loadSelfBooking(athleteId: string): Promise<Loaded<C.GuardianSelfBookingView | null>> {
  return safe(() => data.getGuardianSelfBooking(athleteId));
}

export async function loadGuardianRequests(): Promise<Loaded<C.GuardianRequest[]>> {
  return safe(() => data.listGuardianRequests());
}

/** Signed-in only; null for an unknown / other-club token (no leak). */
export async function loadTokenView(token: string): Promise<Loaded<C.PlayerAccountTokenView | null>> {
  return safe(() => data.getPlayerAccountByToken(token));
}

/** Signed out allowed: revoke-link preview (null: unknown, used-up or approve token). */
export async function loadRevokeView(token: string): Promise<Loaded<C.PlayerRevokeTokenView | null>> {
  return safe(() => data.getPlayerRevokeByToken(token));
}

export async function loadSettings(): Promise<Loaded<C.PlayerPortalSettings | null>> {
  return safe(() => data.getPlayerPortalSettings());
}

export { PLAYER_PORTAL_DEFAULTS };
