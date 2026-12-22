import "server-only";
import { cache } from "react";
import { getSessionUser } from "@/lib/auth/get-user";
import { hasFeature } from "@/lib/upgrades/server";
import { createAdminClient } from "@/lib/supabase/admin";
import * as data from "@/lib/player/data";
import type * as C from "@/lib/player/contract";
import { PLAYER_PORTAL_DEFAULTS } from "@/lib/player/contract";
import { isPlayerAccessMock, mockAccounts, mockDevices, mockRequests, mockSettings, mockTokenView } from "./mock";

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
  if (isPlayerAccessMock()) return true;
  const me = await getSessionUser();
  if (!me?.orgId) return false;
  try {
    if (!(await hasFeature(me.orgId, "player_portal"))) return false;
    // Second key (stream A, public.player_portal_on): the club's own switch,
    // default off. Service read filtered by the session's org only.
    const { data } = await createAdminClient().from("app_settings").select("settings").eq("org_id", me.orgId).maybeSingle();
    const settings = (data as { settings?: Record<string, unknown> | null } | null)?.settings ?? null;
    return String(settings?.player_portal_enabled ?? "").toLowerCase() === "true";
  } catch {
    return false;
  }
});

/** One row per child of the signed-in guardian (empty when the flag is off). */
export async function loadGuardianAccounts(): Promise<Loaded<C.GuardianPlayerAccount[]>> {
  if (isPlayerAccessMock()) return { ok: true, data: await mockAccounts(), error: null };
  return safe(() => data.listGuardianPlayerAccounts());
}

export async function loadDevices(athleteId: string): Promise<Loaded<C.PlayerDevice[]>> {
  if (isPlayerAccessMock()) return { ok: true, data: await mockDevices(athleteId), error: null };
  return safe(() => data.listPlayerDevices(athleteId));
}

export async function loadGuardianRequests(): Promise<Loaded<C.GuardianRequest[]>> {
  if (isPlayerAccessMock()) return { ok: true, data: await mockRequests(), error: null };
  return safe(() => data.listGuardianRequests());
}

/** Signed-in only; null for an unknown / other-club token (no leak). */
export async function loadTokenView(token: string): Promise<Loaded<C.PlayerAccountTokenView | null>> {
  if (isPlayerAccessMock()) return { ok: true, data: await mockTokenView(token), error: null };
  return safe(() => data.getPlayerAccountByToken(token));
}

export async function loadSettings(): Promise<Loaded<C.PlayerPortalSettings | null>> {
  if (isPlayerAccessMock()) return { ok: true, data: await mockSettings(), error: null };
  return safe(() => data.getPlayerPortalSettings());
}

export { PLAYER_PORTAL_DEFAULTS };
