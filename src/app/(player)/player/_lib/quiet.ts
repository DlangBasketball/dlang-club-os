import { PLAYER_PORTAL_DEFAULTS } from "@/lib/player/contract";
import type { LinkedAccount } from "./load";

/**
 * Quiet hours of the club for the player notice. The account state does not
 * carry them yet (contract request in WAVE2-player-ui.md): read them when
 * present, else the founder defaults 21:00-07:00.
 */
export function quietHoursOf(account: LinkedAccount): { start: string; end: string } {
  const a = account as LinkedAccount & { quietStart?: string | null; quietEnd?: string | null };
  return { start: a.quietStart || PLAYER_PORTAL_DEFAULTS.quietStart, end: a.quietEnd || PLAYER_PORTAL_DEFAULTS.quietEnd };
}
