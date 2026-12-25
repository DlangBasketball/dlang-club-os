/**
 * Types of the player portal screens. The data shapes are the stream A
 * contract (src/lib/player/contract.ts, spec docs/specs/2026-12-player-portal.md
 * §7); this file only adds what the UI needs on top.
 *
 * Data minimisation (§3.6): none of these shapes carries an e-mail, phone,
 * date of birth, medical field, price, amount, currency or invoice.
 */
import type { PlayerResult } from "@/lib/player/contract";

export type {
  PlayerAccountState,
  PlayerCampOffer,
  PlayerContact,
  PlayerMessage,
  PlayerRequest,
  PlayerRequestStatus,
  PlayerRosterRow,
  PlayerRsvp,
  PlayerScheduleItem,
  PlayerThread,
  PlayerThreadSummary,
  PlayerTrainingSlot,
  PlayerWeek,
} from "@/lib/player/contract";

/** Linked account fields the nav and the booking buttons read. */
export type PlayerAccountFlags = { messagingAllowed: boolean; isAdult: boolean; requestsAllowed: boolean };

/** Any server action result the client components accept (error already translated). */
export type UiResult = PlayerResult<unknown>;
