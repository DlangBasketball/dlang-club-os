/**
 * Player portal: the shared contract between the DB/backend stream (A), the
 * player UI (B) and the parent approval / admin settings UI (C). Spec:
 * docs/specs/2026-12-player-portal.md.
 *
 * Pure types and constants: safe to import from client components. The
 * implementations live in:
 *   - `@/lib/player/data`    server-only loaders (RSC pages)
 *   - `@/lib/player/actions` server actions ("use server")
 *
 * Rules every implementation keeps:
 *   - The org is always the signed-in user's org (never a client value).
 *   - The database decides (RLS + security definer RPCs); the TS layer only
 *     validates input with zod and maps errors.
 *   - Player-facing shapes carry NO money (no price, no currency, no invoice),
 *     no guardian contacts, no medical data, no other players' contacts.
 *   - Errors come back as `{ ok: false, code, error }`: `code` is one of
 *     PLAYER_PORTAL_ERROR_CODES, `error` is already translated from
 *     `playerPortal.errors.<code>`.
 */

// ---------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------
export const PLAYER_PORTAL_ERROR_CODES = [
  "NOT_AUTHENTICATED",
  "NOT_AUTHORIZED",
  "NOT_GUARDIAN",
  "NOT_FOUND",
  "NOT_ALLOWED",
  "NOT_ACTIVE",
  "FEATURE_OFF",
  "INVALID_INPUT",
  "CODE_INVALID",
  "CODE_EXPIRED",
  "CODE_LOCKED",
  "RATE_LIMITED",
  "ALREADY_LINKED",
  "PLAYER_IS_GUARDIAN",
  "REVOKED_BY_OTHER",
  "NO_GUARDIAN",
  "BLOCKED",
  "REQUESTS_OFF",
  "MESSAGING_OFF",
  "AGE_OUT_OF_RANGE",
  /** A day-pick camp option (fewer days than the camp) was requested without `days`. */
  "DAYS_REQUIRED",
  "PROGRAM_NOT_OPEN",
  "FULL",
  "SLOT_UNAVAILABLE",
  "CONSENT_REQUIRED",
  "CONSENT_NOT_PENDING",
  "EXPIRED",
  "APPROVAL_AGE_BELOW_FLOOR",
  "APPROVAL_AGE_ABOVE_CEILING",
  "INVALID_QUIET_HOURS",
  "RETENTION_TOO_SHORT",
  // Admin-assisted set-up and approval (migration 20250420109860)
  /** A non-guardian admin used the plain approve: the assisted form is required. */
  "ASSISTED_FORM_REQUIRED",
  /** COPPA (US under 13): only a parent can approve in this club. */
  "GUARDIAN_REQUIRED",
  /** The named person is not a guardian of this athlete. */
  "GUARDIAN_MISMATCH",
  /** The named guardian joined the family less than 24 hours ago (migration 20250420109870). */
  "GUARDIAN_TOO_NEW",
  /** The named guardian is staff of the club (migration 20250420109880). */
  "GUARDIAN_IS_STAFF",
  /** Another record of this child (same name + DOB) is paused by a guardian (migration 20250420109880). */
  "DUPLICATE_OF_PAUSED",
  /** Restore after a guardian's revoke: only that guardian can be named. */
  "RESTORE_GUARDIAN_ONLY",
  /** The account is turned off: restore it (assisted form) before a new set-up. */
  "RESTORE_REQUIRED",
  "DATE_IN_FUTURE",
  /** No player login yet: set one up first. */
  "NO_LOGIN",
  // Self-booking and self-pay (migration 20250420109900)
  /** The club switched self-booking off. */
  "SELF_BOOKING_OFF",
  /** Another guardian switched it off: only that guardian (or the assisted form naming them) can switch it back on. */
  "SELF_BOOKING_OFF_BY_OTHER",
  /** Below the legal floor (US 13 / EU member-state age): nobody can switch it on. */
  "BELOW_LEGAL_AGE",
  /** Another guardian set the monthly limit: it can be lowered, not raised or removed. */
  "LIMIT_SET_BY_OTHER",
  /** 18+: the player books as an adult (no guardian switch). */
  "NOT_APPLICABLE",
  "SELF_BOOKING_AGE_BELOW_FLOOR",
  "ALREADY_PAID",
  "NOT_PAYABLE",
  "NOTHING_DUE",
  "SELF_BOOKING_LOCKED",
  "BOOKINGS_DISABLED",
  /** Online card / TWINT payment is not set up for this club. */
  "PAYMENT_UNAVAILABLE",
  "UNKNOWN",
] as const;
export type PlayerPortalErrorCode = (typeof PLAYER_PORTAL_ERROR_CODES)[number];

/** Result of every player-portal server action. */
export type PlayerResult<T = undefined> =
  | { ok: true; data: T; message?: string }
  | { ok: false; code: PlayerPortalErrorCode; error: string };

// ---------------------------------------------------------------------------
// Account state (drives /player/pending, the nav, the parent cards)
// ---------------------------------------------------------------------------
export type PlayerAccountStatus = "pending" | "active" | "revoked";
export type PlayerAccountMethod = "email" | "device" | "legacy" | "self_join";

/**
 * The signed-in user's own player account, whatever its status. Works while
 * pending or revoked (the only player read that does), so the UI can show
 * "Waiting for your parent's approval" or "Access turned off".
 */
export type PlayerAccountState =
  | { linked: false; featureEnabled: boolean }
  | {
      linked: true;
      /** The `player_portal` feature AND the club's own switch are on. Off: the classic player app, no new features. */
      featureEnabled: boolean;
      athleteId: string;
      firstName: string;
      status: PlayerAccountStatus;
      method: PlayerAccountMethod;
      /** True when a guardian approval was required at link time (under the approval age). */
      approvalRequired: boolean;
      /** Pending accounts: when the request lapses (14 days). */
      expiresAt: string | null;
      revokedAt: string | null;
      /** 18+ on today's club date. */
      isAdult: boolean;
      /** Club setting on, and not a US under-13 (COPPA). */
      messagingAllowed: boolean;
      /** Club setting `player_requests_enabled`. */
      requestsAllowed: boolean;
      /** Club setting `player_replies_in_channels`. */
      repliesInChannels: boolean;
      /** Club quiet hours for minors ("HH:MM", club time; default 21:00-07:00). */
      quietStart: string;
      quietEnd: string;
      timezone: string;
    };

// ---------------------------------------------------------------------------
// Schedule + RSVP (S4)
// ---------------------------------------------------------------------------
export type PlayerRsvp = "going" | "maybe" | "not_going";

export type PlayerScheduleItem = {
  /** team_event: an event of one of the player's teams; club_event: no team; booked_session: own PT/booking. */
  kind: "team_event" | "club_event" | "booked_session";
  /** events.id (null only for a booked session without a calendar event). */
  eventId: string | null;
  bookingId: string | null;
  /** Event type (practice, game, tournament, ...) or the training service kind. */
  type: string;
  title: string;
  startsAt: string;
  endsAt: string | null;
  location: string | null;
  teamId: string | null;
  teamName: string | null;
  status: "scheduled" | "cancelled";
  /** The player's own reply (team/club events only). */
  rsvp: PlayerRsvp | null;
  /** RSVP possible (team/club event, not started, not cancelled). */
  rsvpOpen: boolean;
};

export type PlayerWeek = {
  /** Inclusive club-local dates (YYYY-MM-DD). */
  from: string;
  to: string;
  timezone: string;
  items: PlayerScheduleItem[];
};

// ---------------------------------------------------------------------------
// Roster (data minimisation: first name + last initial + jersey + position)
// ---------------------------------------------------------------------------
export type PlayerRosterRow = {
  athleteId: string;
  firstName: string;
  lastInitial: string;
  jerseyNumber: number | null;
  position: string | null;
  /** Storage path, only when the teammate has media consent (sign it server-side). */
  photoPath: string | null;
  isMe: boolean;
};

// ---------------------------------------------------------------------------
// Camps + PT requests (S5, S6). No prices anywhere on the player side.
// ---------------------------------------------------------------------------
export type PlayerCampOffer = {
  programId: string;
  editionId: string;
  programName: string;
  editionName: string | null;
  startsOn: string;
  endsOn: string;
  /** Age group matching the player (null: the camp has no age groups). */
  ageGroupId: string | null;
  ageGroupLabel: string | null;
  /** Bookable options (labels only). `daysCount` < camp length: the player picks `days` (YYYY-MM-DD). */
  options: { id: string; label: string; daysCount: number }[];
  /** "ok" | "approval" (admins decide after the guardian) | "full". */
  availability: "ok" | "approval" | "full";
  /** An open request / registration exists for this edition. */
  alreadyRequested: boolean;
};

export type PlayerTrainingSlot = {
  serviceId: string;
  serviceName: string;
  kind: string;
  coachId: string;
  coachName: string | null;
  /** Existing open session, or null for a free-time request (availability mode). */
  sessionId: string | null;
  startsAt: string;
  endsAt: string;
  placesLeft: number | null;
  location: string | null;
};

export type PlayerTrainingCatalog = {
  timezone: string;
  enabled: boolean;
  services: { id: string; name: string; kind: string; durationMin: number; coaches: { id: string; name: string | null }[]; individual?: boolean }[];
  slots: PlayerTrainingSlot[];
};

/** Player side of a request: status only, never an amount. */
export type PlayerRequestStatus =
  | "awaiting_guardian" // held, waiting for a guardian
  | "awaiting_payment" // guardian approved, invoice open
  | "awaiting_club" // guardian approved, coach / admin approval pending
  | "confirmed"
  | "declined"
  | "expired"
  | "cancelled";

export type PlayerRequest = {
  consentRequestId: string;
  kind: "camp" | "training";
  itemId: string;
  title: string;
  startsAt: string | null;
  endsAt: string | null;
  status: PlayerRequestStatus;
  /** Hold end while awaiting a guardian. */
  expiresAt: string | null;
  createdAt: string;
  /** Declined: the guardian's optional note to the player (never an amount). */
  note?: string | null;
  /** Booked by the player under the self-booking rule (109900). */
  selfBooked?: boolean;
  /**
   * Open family invoice of the player's OWN self-booked item (the only
   * amount a player ever sees). Pay with `payMyInvoice`.
   */
  pay?: { invoiceId: string; amount: number; currency: string } | null;
};

/** Why a request was (not) booked at once. */
export type SelfBookingReason =
  | "adult"
  | "club_off"
  | "below_floor"
  /** 109910: a minor without a family member of 24 h+ who is not club staff. */
  | "no_guardian"
  | "guardian_on"
  | "guardian_off"
  | "default_on"
  | "default_off"
  | "consents"
  | "limit";

/** Player side: may I book myself? Never an amount. */
export type PlayerSelfBookingStatus = {
  allowed: boolean;
  adult: boolean;
  reason: SelfBookingReason;
  hasLimit: boolean;
  limitLeft: boolean;
};

/** Result of player_request_camp / player_request_training. */
export type PlayerRequestOutcome = {
  consentRequestId: string;
  itemId: string;
  selfBooked: boolean;
  reason: SelfBookingReason | null;
};

/** Guardian / admin view of the per-child switch (parent child page). */
export type GuardianSelfBookingView = {
  athleteId: string;
  allowed: boolean;
  reason: SelfBookingReason;
  adult: boolean;
  minAge: number;
  legalFloor: number;
  clubEnabled: boolean;
  offByMe: boolean;
  lockedByOther: boolean;
  canTurnOn: boolean;
  canTurnOff: boolean;
  monthlyLimit: number | null;
  limitLockedByOther: boolean;
  currency: string;
  spentThisMonth: number;
  /** 109920: paused because of a linked record of another family (no name). */
  offLinked?: boolean;
  /** Staff only. */
  offByName?: string | null;
  offById?: string | null;
};

/** Private 1-on-1 availability for one service (times only). */
export type PlayerPtAvailability = {
  timezone: string;
  availabilityMode: string;
  fromDate: string;
  days: number;
  slotStepMin: number;
  leadHours: number;
  service: { id: string; name: string; durationMin: number; venueId: string | null; maxParticipants: number };
  coaches: { id: string; name: string | null }[];
  templates: { coachId: string; weekday: number; startTime: string; endTime: string; capacity: number; validFrom: string | null; validUntil: string | null; venueId: string | null; serviceId: string | null }[];
  windows: { coachId: string; startsAt: string; endsAt: string; capacity: number; venueId: string | null; serviceId: string | null }[];
  blackouts: { coachId: string | null; venueId: string | null; startsAt: string; endsAt: string }[];
  busy: { coachId: string; serviceId: string; start: string; end: string; booked: number }[];
  venueHours: Record<string, Record<string, [string, string][]>>;
};

export type RequestCampInput = {
  programId: string;
  editionId: string;
  ageGroupId: string | null;
  priceOptionId: string | null;
  /**
   * Day-pick options only (option `daysCount` < camp weekdays): the chosen
   * dates. Omitted: the whole camp; a day-pick option without days is refused
   * with DAYS_REQUIRED. No option chosen: the whole-camp option.
   */
  days?: string[];
  /** One uuid per user intent (reuse on retry). */
  requestId: string;
};

export type RequestTrainingInput = {
  serviceId: string;
  coachId?: string | null;
  sessionId?: string | null;
  startsAt?: string | null;
  notes?: string | null;
  requestId: string;
};

// ---------------------------------------------------------------------------
// Guardian side: requests inbox + approve-and-pay (stream C)
// ---------------------------------------------------------------------------
export type GuardianRequestItem = {
  kind: "camp" | "training";
  itemId: string;
  title: string;
  startsAt: string | null;
  endsAt: string | null;
  /** Guardians see the price (record currency; format with Intl). */
  amount: number | null;
  currency: string | null;
  status: string;
  /** Family invoice issued for this item once approved (null before). */
  invoiceId?: string | null;
};

export type GuardianRequest = {
  consentRequestId: string;
  athleteId: string;
  athleteFirstName: string;
  status: "pending" | "accepted" | "declined" | "expired" | "revoked";
  createdAt: string;
  expiresAt: string | null;
  items: GuardianRequestItem[];
  /** Set when the player booked it under the self-booking rule (no guardian decision needed). */
  selfBookedAt?: string | null;
  /** Consent forms to tick (latest version per key). */
  consentForms: { id: string; key: string; title: string; version: number; required: boolean }[];
};

export type ApproveRequestInput = { consentRequestId: string; acceptedKeys: string[] };
export type ApproveRequestResult = {
  status: "accepted";
  /** Invoices issued to the FAMILY payer (never the player). Pay via /parent/invoices/[id]. */
  invoiceIds: string[];
  /** Where to send the guardian to pay (first open invoice) or null when nothing is due. */
  payPath: string | null;
};

// ---------------------------------------------------------------------------
// Messaging (S7)
// ---------------------------------------------------------------------------
export type PlayerThreadSummary = {
  conversationId: string;
  kind: "direct" | "channel";
  /** Coach name (DM) or team / programme / camp name (channel). */
  title: string;
  lastMessageAt: string;
  unread: number;
  /** DMs with a minor: guardians are copied (show "Your parents can read this"). */
  guardiansCopied: boolean;
  blocked: boolean;
  canPost: boolean;
};

export type PlayerMessage = {
  id: string;
  senderName: string | null;
  side: "staff" | "family" | "player";
  mine: boolean;
  body: string;
  createdAt: string;
  hidden: boolean;
};

export type PlayerThread = PlayerThreadSummary & {
  people: { name: string | null; side: "staff" | "family" | "player" }[];
  messages: PlayerMessage[];
};

/** Who the player may write to: coaches who coach them + the club office. */
export type PlayerContact = { profileId: string | null; name: string | null; kind: "coach" | "office" };

export type StartPlayerDirectInput = {
  /** Coach profile id; null = the club office. */
  targetId: string | null;
  body: string;
};
export type SendPlayerMessageInput = { conversationId: string; body: string };
export type BlockThreadInput = { conversationId: string; blocked: boolean };
export type ReportMessageInput = { messageId: string; reason: string };

/** Coach composer hint before sending to a minor. */
export type QuietHoursNotice = { deferred: boolean; deliverAt: string | null };

// ---------------------------------------------------------------------------
// Pairing, approval, revoke, devices (S1-S3)
// ---------------------------------------------------------------------------
export type PairingCode = {
  /** 8 characters, shown once (QR payload = `${origin}/player/pair?code=${code}`). */
  code: string;
  expiresAt: string;
  /** Consent form version the guardian approved in the same step. */
  consentVersion: number | null;
};
export type CreatePairingInput = { athleteId: string; acceptConsent: true };
export type RedeemPairingInput = { code: string };
export type RedeemPairingResult = { athleteId: string; redirectTo: string };

export type InvitePlayerInput = { athleteId: string; email: string };
export type ApproveAccountInput = { athleteId: string; acceptConsent: true };
export type RevokeAccountInput = { athleteId: string; reason?: string | null };

/** Approval page `/consent/player/[token]` (sign-in required). */
export type PlayerAccountTokenView = {
  athleteId: string;
  athleteFirstName: string;
  status: PlayerAccountStatus;
  method: PlayerAccountMethod;
  clubName: string;
  expiresAt: string | null;
  consentForm: { id: string; key: string; title: string; body: string | null; version: number } | null;
  /** Caller is a guardian of the athlete (else the page shows NOT_GUARDIAN). */
  canApprove: boolean;
};

/** One row per child of the signed-in guardian (parent app cards). */
/**
 * Signed-OUT revoke link preview (`/consent/player/<token>` when the token is
 * a revoke token): club, child's first name, status and what the account
 * allows. Approve tokens are NOT readable here (sign-in required).
 */
export type PlayerRevokeTokenView = {
  clubName: string;
  athleteFirstName: string;
  status: PlayerAccountStatus;
  /** Unused, unexpired (14 days), and still the same login. */
  canRevoke: boolean;
  expiresAt: string | null;
  allows: { schedule: boolean; requests: boolean; messaging: boolean };
};

export type GuardianPlayerAccount = {
  athleteId: string;
  firstName: string;
  age: number | null;
  status: PlayerAccountStatus | "none";
  method: PlayerAccountMethod | null;
  approvalRequired: boolean;
  approvedAt: string | null;
  revokedAt: string | null;
  /** Only the revoking guardian or an admin may re-approve ("most protective wins"). */
  canReapprove: boolean;
  expiresAt: string | null;
};

export type PlayerDevice = {
  /** Auth session id. */
  id: string;
  createdAt: string;
  lastSeenAt: string | null;
  userAgent: string | null;
};

// ---------------------------------------------------------------------------
// Admin settings (S8)
// ---------------------------------------------------------------------------
export type PlayerPortalSettings = {
  /** The `player_portal` feature is in the club's plan / grants (read-only). */
  featureEnabled: boolean;
  /**
   * The club's own switch (default OFF). The portal is live only when the
   * feature AND this switch are on: a club with every feature granted still
   * behaves exactly as before until an admin turns this on.
   */
  portalEnabled: boolean;
  /** Effective age (after floor clamp). */
  approvalAge: number;
  /** Lowest value the club may set (US 13, EU member-state age, else 0). */
  approvalAgeFloor: number;
  requestsEnabled: boolean;
  messagingEnabled: boolean;
  repliesInChannels: boolean;
  /** "HH:MM" club time. */
  quietStart: string;
  quietEnd: string;
  /** Minimum 12. */
  retentionMonths: number;
  /** Players may book and pay in the app (club switch, default on). */
  selfBookingEnabled: boolean;
  /** Default-on age for the per-child switch (default 13, >= the legal floor, <= 18). */
  selfBookingMinAge: number;
};
export type PlayerPortalSettingsInput = Omit<PlayerPortalSettings, "featureEnabled" | "approvalAgeFloor">;

/** Guardian approval link (e-mail): `${PLAYER_APPROVAL_PATH_PREFIX}<token>` (stream C page). */
export const PLAYER_APPROVAL_PATH_PREFIX = "/consent/player/";

/**
 * Notification types the backend raises for guardians (stream C adds the
 * templates in src/lib/notifications/templates.ts; until then they are
 * skipped and logged). Vars: athlete_name (first name), athlete_id,
 * has_account, portal_path, expires_at?, title? (request activity).
 *   player_account_approval  pending account: approve link (portal_path = PLAYER_APPROVAL_PATH_PREFIX + token)
 *   player_account_notice    "[name] now has a player login" with Revoke (portal_path = /parent/children/<id>/player)
 *   player_account_revoked   another guardian / admin revoked it
 *   player_request           the player asked to join a camp / PT (portal_path = /parent/requests)
 */
export const PLAYER_NOTICE_TYPES = ["player_account_approval", "player_account_notice", "player_account_revoked", "player_request", "player_self_booked"] as const;
export type PlayerNoticeType = (typeof PLAYER_NOTICE_TYPES)[number];

/** Player app message routes (the player side of the board). */
export const PLAYER_MESSAGES_BASE = "/player/messages";
export function playerThreadPath(conversationId: string): string {
  return `${PLAYER_MESSAGES_BASE}/${conversationId}`;
}

/** Founder defaults (spec §14). */
export const PLAYER_PORTAL_DEFAULTS = {
  portalEnabled: false,
  approvalAge: 12,
  requestsEnabled: true,
  messagingEnabled: true,
  repliesInChannels: true,
  quietStart: "21:00",
  quietEnd: "07:00",
  retentionMonths: 24,
  selfBookingEnabled: true,
  selfBookingMinAge: 13,
} as const;

// ---------------------------------------------------------------------------
// Home (S4 + §3.5)
// ---------------------------------------------------------------------------
export type PlayerHome = {
  account: Extract<PlayerAccountState, { linked: true }>;
  week: PlayerWeek;
  messages: { unread: number; threads: PlayerThreadSummary[] };
  camps: PlayerCampOffer[];
  trainingSlots: PlayerTrainingSlot[];
  requests: PlayerRequest[];
};

// ---------------------------------------------------------------------------
// Function signatures (implemented in data.ts / actions.ts with these names)
// ---------------------------------------------------------------------------
export type PlayerDataApi = {
  /** Any signed-in user; works while pending/revoked. */
  getPlayerAccountState(): Promise<PlayerAccountState>;
  /** Active player. Null when not active or the flag is off. */
  getPlayerHome(): Promise<PlayerHome | null>;
  /** Active player. `from` = club-local YYYY-MM-DD (default today), 1..31 days (default 7). */
  getPlayerWeek(from?: string, days?: number): Promise<PlayerWeek | null>;
  getPlayerTeamRoster(teamId: string): Promise<PlayerRosterRow[]>;
  listPlayerCamps(): Promise<PlayerCampOffer[]>;
  getPlayerTrainingCatalog(): Promise<PlayerTrainingCatalog | null>;
  listPlayerRequests(): Promise<PlayerRequest[]>;
  listPlayerThreads(): Promise<PlayerThreadSummary[]>;
  getPlayerThread(conversationId: string): Promise<PlayerThread | null>;
  listPlayerContacts(): Promise<PlayerContact[]>;
  /** Guardian: one row per child in the current club. */
  listGuardianPlayerAccounts(): Promise<GuardianPlayerAccount[]>;
  /** Guardian of the athlete: signed-in sessions of the child's login. */
  listPlayerDevices(athleteId: string): Promise<PlayerDevice[]>;
  /** Guardian requests inbox (pending first, then the last 30 days). */
  listGuardianRequests(): Promise<GuardianRequest[]>;
  /** Signed-in; null when the token is unknown/other club (no leak). */
  getPlayerAccountByToken(token: string): Promise<PlayerAccountTokenView | null>;
  /** Signed out allowed: revoke-link preview; null for an unknown / approve token. */
  getPlayerRevokeByToken(token: string): Promise<PlayerRevokeTokenView | null>;
  /** Admin. */
  getPlayerPortalSettings(): Promise<PlayerPortalSettings | null>;
  /** Coach/staff composer hint for a DM with a minor. */
  getQuietHoursNotice(conversationId: string): Promise<QuietHoursNotice>;
};

export type PlayerActionsApi = {
  // Player
  setPlayerRsvp(input: { eventId: string; status: PlayerRsvp; note?: string | null }): Promise<PlayerResult>;
  requestCamp(input: RequestCampInput): Promise<PlayerResult<{ consentRequestId: string; itemId: string; expiresAt: string | null }>>;
  requestTraining(input: RequestTrainingInput): Promise<PlayerResult<{ consentRequestId: string; itemId: string; expiresAt: string | null }>>;
  cancelPlayerRequest(consentRequestId: string): Promise<PlayerResult>;
  startPlayerDirect(input: StartPlayerDirectInput): Promise<PlayerResult<{ conversationId: string }>>;
  sendPlayerMessage(input: SendPlayerMessageInput): Promise<PlayerResult<{ messageId: string }>>;
  markPlayerThreadRead(conversationId: string): Promise<PlayerResult>;
  blockThread(input: BlockThreadInput): Promise<PlayerResult>;
  reportPlayerMessage(input: ReportMessageInput): Promise<PlayerResult>;
  /** Device side (no session needed): creates/reuses the managed login and signs this device in. */
  redeemPairingCode(input: RedeemPairingInput): Promise<PlayerResult<RedeemPairingResult>>;
  // Guardian
  createPairingCode(input: CreatePairingInput): Promise<PlayerResult<PairingCode>>;
  invitePlayerByEmail(input: InvitePlayerInput): Promise<PlayerResult>;
  approvePlayerAccount(input: ApproveAccountInput): Promise<PlayerResult<{ status: PlayerAccountStatus }>>;
  approvePlayerAccountByToken(input: { token: string; acceptConsent: true }): Promise<PlayerResult<{ status: PlayerAccountStatus; athleteId: string }>>;
  /** Signed out allowed (the safe direction): one-time revoke link from the e-mail. */
  revokePlayerAccountByToken(token: string): Promise<PlayerResult<{ status: PlayerAccountStatus }>>;
  revokePlayerAccount(input: RevokeAccountInput): Promise<PlayerResult<{ status: PlayerAccountStatus }>>;
  signOutPlayerDevices(athleteId: string): Promise<PlayerResult>;
  approveRequest(input: ApproveRequestInput): Promise<PlayerResult<ApproveRequestResult>>;
  /** `note`: optional message to the player (max 500 characters). */
  declineRequest(consentRequestId: string, note?: string | null): Promise<PlayerResult>;
  // Admin
  updatePlayerPortalSettings(input: PlayerPortalSettingsInput): Promise<PlayerResult<PlayerPortalSettings>>;
};

/** Map a raw DB / RPC error message to a contract code. */
export function playerErrorCode(message: string | null | undefined): PlayerPortalErrorCode {
  const m = (message ?? "").toUpperCase();
  for (const c of PLAYER_PORTAL_ERROR_CODES) if (c !== "UNKNOWN" && new RegExp(`\\b${c}\\b`).test(m)) return c;
  if (/\bATHLETE_NOT_FOUND\b|\bPROGRAM_NOT_FOUND\b|\bEDITION_NOT_FOUND\b|\bSERVICE_NOT_FOUND\b/.test(m)) return "NOT_FOUND";
  if (/\bEDITION_FULL\b|\bCAPACITY\b|\bSESSION_FULL\b|\bOPTION_FULL\b/.test(m)) return "FULL";
  if (/\bTOO_YOUNG\b|\bTOO_OLD\b|\bAGE_/.test(m)) return "AGE_OUT_OF_RANGE";
  if (/\bSLOT_|\bOUTSIDE_AVAILABILITY\b|\bCOACH_BUSY\b|\bINVALID_TIME\b|\bBOOKINGS_DISABLED\b/.test(m)) return "SLOT_UNAVAILABLE";
  if (/\bPLAYER_ALREADY_LINKED\b/.test(m)) return "ALREADY_LINKED";
  if (/\bNOT_A_THIRD_PARTY\b|\bBOOKER_CANNOT_CONSENT\b|\bEMAIL_MISMATCH\b/.test(m)) return "NOT_AUTHORIZED";
  if (/\bREGISTRATION_CLOSED\b|\bPROGRAM_CLOSED\b/.test(m)) return "PROGRAM_NOT_OPEN";
  if (/\bINVALID\b|\bTOO_LONG\b|\bREQUIRED\b/.test(m)) return "INVALID_INPUT";
  return "UNKNOWN";
}
