/**
 * Who may message whom — the TypeScript mirror of public.msg_can_contact(),
 * msg_can_read() and msg_can_post() (migration 20250420100700). The database
 * is the authority (RLS + RPCs); this copy drives the UI (which contacts to
 * offer, whether to show a composer) and is unit-tested against the same
 * matrix as tests/db/messaging.sql.
 *
 *   admin / finance (office) -> any staff member or guardian of the club
 *   coach                    -> any staff member; guardians of athletes they coach
 *   guardian                 -> the office; coaches of their own children;
 *                               never another guardian (contact confidentiality)
 *
 * Athletes reach the board only through the player portal (rules below,
 * feature + club switch): a minor's thread always copies every guardian
 * (safeguarding: no private adult <-> minor threads).
 */

export type MessagingRole = "admin" | "finance" | "coach" | "parent";

export type Party = {
  id: string;
  orgId: string;
  roles: readonly MessagingRole[];
  active?: boolean;
  /** Families this person is a guardian of. */
  familyIds?: readonly string[];
  /** Coaches: families whose athletes they coach (programme, team, booking). */
  servedFamilyIds?: readonly string[];
};

const isOffice = (p: Party) => p.roles.includes("admin") || p.roles.includes("finance");
const isStaff = (p: Party) => isOffice(p) || p.roles.includes("coach");
const isGuardian = (p: Party) => (p.familyIds?.length ?? 0) > 0 || p.roles.includes("parent");

/** May `sender` start a direct thread with `target`? */
export function canMessage(sender: Party, target: Party): boolean {
  if (sender.id === target.id || sender.orgId !== target.orgId) return false;
  if (target.active === false || sender.active === false) return false;
  if (!isStaff(target) && !isGuardian(target)) return false;
  if (isOffice(sender)) return true;
  if (isStaff(sender)) {
    if (isStaff(target)) return true;
    const served = new Set(sender.servedFamilyIds ?? []);
    return (target.familyIds ?? []).some((f) => served.has(f));
  }
  if (isGuardian(sender)) {
    if (isOffice(target)) return true;
    if (isStaff(target)) {
      const served = new Set(target.servedFamilyIds ?? []);
      return (sender.familyIds ?? []).some((f) => served.has(f));
    }
  }
  return false;
}

/** May this person write to the club office (a thread without a named recipient)? */
export function canWriteToOffice(sender: Party, parentsCanStart: boolean): boolean {
  return !isStaff(sender) && isGuardian(sender) && parentsCanStart;
}

export type ThreadFacts = {
  sameOrg: boolean;
  kind: "direct" | "channel";
  status: "open" | "closed";
  office: boolean;
  allowReplies: boolean;
  /** Club setting: parents may reply in channels. */
  parentRepliesEnabled: boolean;
  /** Viewer is an explicit participant (direct threads). */
  isParticipant: boolean;
  /** Viewer coaches the channel's team / programme / camp edition. */
  isScopeStaff: boolean;
  /** Viewer guards an athlete in the channel's scope. */
  isScopeGuardian: boolean;
};

export type ThreadAccess = { read: boolean; post: boolean; member: boolean; moderate: boolean };

/** Read / post / membership for a viewer (mirror of the SQL access functions). */
export function threadAccess(roles: readonly MessagingRole[], t: ThreadFacts): ThreadAccess {
  const none = { read: false, post: false, member: false, moderate: false };
  if (!t.sameOrg) return none;
  const admin = roles.includes("admin");
  const office = admin || roles.includes("finance");
  const member =
    t.kind === "direct"
      ? t.isParticipant || (t.office && office)
      : admin || t.isScopeStaff || t.isScopeGuardian;
  const read = admin || member;
  let post = false;
  if (read && t.status === "open") {
    post =
      t.kind === "direct" ||
      admin ||
      t.isScopeStaff ||
      (t.allowReplies && t.parentRepliesEnabled && t.isScopeGuardian);
  }
  return { read, post, member, moderate: admin };
}

/** Staff side of the board (coach, finance, admin) vs family side. */
export function sideOf(roles: readonly MessagingRole[]): "staff" | "family" {
  return roles.some((r) => r !== "parent") ? "staff" : "family";
}

// ---------------------------------------------------------------------------
// Player portal (migration 20250420109820): the player's own messaging rules.
// Mirror of the player branches of msg_can_contact / msg_is_member /
// msg_can_post and of msg_minor_guardian_guard. The database decides.
//
//   player (active account, club messaging on, not a US under-13)
//     -> the club office, or a coach who serves their own athlete (team,
//        programme, booking) and whom the thread is not blocked for;
//        never another player, never another family's parent.
//   staff -> player: the office, or a coach who serves the athlete.
//   A minor's direct thread always carries every guardian with a login.
// ---------------------------------------------------------------------------
export type PlayerFacts = {
  orgId: string;
  /** Account status is `active` (pending / revoked players read nothing). */
  active: boolean;
  /** Club switch `player_messaging_enabled` and not a US player under 13. */
  messagingAllowed: boolean;
  isMinor: boolean;
};

export type PlayerContactTarget = {
  orgId: string;
  kind: "office" | "coach" | "guardian" | "player";
  /** Coach: serves this player's athlete. */
  servesPlayer?: boolean;
  /** The player (or a guardian) blocked this coach. */
  blocked?: boolean;
};

/** May a player start a direct thread with this target? */
export function playerCanMessage(player: PlayerFacts, target: PlayerContactTarget): boolean {
  if (!player.active || !player.messagingAllowed || player.orgId !== target.orgId) return false;
  if (target.kind === "office") return true;
  if (target.kind === "coach") return Boolean(target.servesPlayer) && !target.blocked;
  return false;
}

/** May a staff member open a direct thread with a player? */
export function staffCanMessagePlayer(
  staff: Party,
  player: PlayerFacts & { servedByStaff: boolean; blockedForStaff: boolean },
): boolean {
  if (staff.orgId !== player.orgId || staff.active === false) return false;
  if (!player.active || !player.messagingAllowed || player.blockedForStaff) return false;
  if (isOffice(staff)) return true;
  return staff.roles.includes("coach") && player.servedByStaff;
}

/** Can a player post in this thread? */
export function playerCanPost(t: {
  kind: "direct" | "channel";
  status: "open" | "closed";
  blocked: boolean;
  isMember: boolean;
  allowReplies: boolean;
  /** Club setting `player_replies_in_channels` (default on). */
  repliesInChannels: boolean;
}): boolean {
  if (!t.isMember || t.status !== "open") return false;
  if (t.kind === "direct") return !t.blocked;
  return t.allowReplies && t.repliesInChannels;
}

/** Safeguarding invariant: a minor's direct thread needs a guardian participant and at most one player. */
export function minorThreadValid(t: { players: number; guardians: number; playerIsMinor: boolean }): boolean {
  if (t.players > 1) return false;
  if (t.players === 1 && t.playerIsMinor) return t.guardians > 0;
  return true;
}

/** Quiet hours for minors (club time, "HH:MM"): is `now` inside, and when does it end? */
export function inQuietHours(nowHHMM: string, start: string, end: string): boolean {
  const n = toMin(nowHHMM);
  const s = toMin(start);
  const e = toMin(end);
  if (s === e) return false;
  return s < e ? n >= s && n < e : n >= s || n < e;
}
function toMin(hhmm: string): number {
  const [h, m] = hhmm.split(":").map(Number);
  return (h || 0) * 60 + (m || 0);
}
