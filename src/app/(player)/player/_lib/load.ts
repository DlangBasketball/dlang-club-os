import "server-only";
import { cache } from "react";
import { playerData } from "./data";
import type { PlayerAccountState } from "@/lib/player/contract";
import { logError } from "@/lib/log";

export type LinkedAccount = Extract<PlayerAccountState, { linked: true }>;

/**
 * The signed-in user's player account, or null when it cannot be read. A
 * failure (loader not deployed yet, RPC missing) counts as "portal off", so
 * the classic player app keeps working exactly as before.
 */
export const loadAccount = cache(async (): Promise<PlayerAccountState | null> => {
  try {
    return await playerData.getPlayerAccountState();
  } catch (e) {
    logError("player.portal.account", e);
    return null;
  }
});

/** Portal on for this player (club flag) with a linked account in any state. */
export async function portalAccount(): Promise<LinkedAccount | null> {
  const a = await loadAccount();
  return a && a.linked && a.featureEnabled ? a : null;
}

/** Active portal account, or null (flag off / not linked / pending / revoked). */
export async function activePortalAccount(): Promise<LinkedAccount | null> {
  const a = await portalAccount();
  return a && a.status === "active" ? a : null;
}

/** Run a loader; a throw becomes { error } so the page shows its error state. */
export async function safe<T>(fn: () => Promise<T>, scope: string): Promise<{ data: T; error: false } | { data: null; error: true }> {
  try {
    return { data: await fn(), error: false };
  } catch (e) {
    logError(`player.portal.${scope}`, e);
    return { data: null, error: true };
  }
}
