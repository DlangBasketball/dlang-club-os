import type { MessagingRole } from "./permissions";

/** Which app a person reads messages in: office, coach app or parent app. */
export type MessagingApp = "admin" | "coach" | "parent";

/**
 * Staff and guardians first; a login that is only a player falls back to the
 * parent app here (callers that know about the player portal use
 * recipientAppFor() below).
 */
export function appFor(roles: readonly (MessagingRole | "player")[]): MessagingApp {
  if (roles.includes("admin") || roles.includes("finance")) return "admin";
  if (roles.includes("coach")) return "coach";
  return "parent";
}

export const MESSAGES_BASE: Record<MessagingApp, string> = {
  admin: "/admin/messages",
  coach: "/coach/messages",
  parent: "/parent/messages",
};

export function threadPath(app: MessagingApp, conversationId: string): string {
  return `${MESSAGES_BASE[app]}/${conversationId}`;
}

/** Home page of each app (where the alert banner links to). */
export const APP_HOME: Record<MessagingApp, string> = { admin: "/admin/dashboard", coach: "/coach", parent: "/parent/home" };

// ---------------------------------------------------------------------------
// Player portal (spec docs/specs/2026-12-player-portal.md §3.4)
// ---------------------------------------------------------------------------

/** Any app that reads messages, including the player portal. */
export type RecipientApp = MessagingApp | "player";

export const PLAYER_MESSAGES_BASE = "/player/messages";
export const PLAYER_HOME = "/player/home";

/** Thread of the player portal. */
export function playerThreadPath(conversationId: string): string {
  return `${PLAYER_MESSAGES_BASE}/${conversationId}`;
}

/**
 * App of a message recipient when the player portal is on: a login whose
 * only role is `player` (an athlete's own login: never a guardian of the same
 * family, never staff) reads messages in /player/messages. Everyone else as
 * appFor(). Pass `portalOn = false` to keep today's routing (the parent app).
 */
export function recipientAppFor(roles: readonly (MessagingRole | "player")[], portalOn: boolean): RecipientApp {
  if (portalOn && roles.includes("player") && !roles.some((r) => r === "admin" || r === "finance" || r === "coach" || r === "parent")) return "player";
  return appFor(roles);
}

export function recipientThreadPath(app: RecipientApp, conversationId: string): string {
  return app === "player" ? playerThreadPath(conversationId) : threadPath(app, conversationId);
}

export function recipientHome(app: RecipientApp): string {
  return app === "player" ? PLAYER_HOME : APP_HOME[app];
}
