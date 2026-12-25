import { createHash, createHmac, randomInt } from "node:crypto";
import { z } from "zod";
import type {
  GuardianPlayerAccount,
  GuardianRequest,
  GuardianSelfBookingView,
  PlayerAccountState,
  PlayerPtAvailability,
  PlayerRequestOutcome,
  PlayerSelfBookingStatus,
  SelfBookingReason,
  PlayerCampOffer,
  PlayerPortalSettings,
  PlayerRequest,
  PlayerRosterRow,
  PlayerScheduleItem,
  PlayerTrainingCatalog,
  PlayerWeek,
} from "./contract";

/**
 * Player portal: input schemas, pairing-code helpers and row mappers (pure,
 * unit-tested in tests/unit/player-portal.test.ts). The database decides;
 * these only shape input and output. Mappers whitelist fields: whatever an
 * RPC returns, a player-side shape never carries money or contacts.
 */

export const uuid = z.string().uuid();
const isoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const hhmm = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/);

export const rsvpSchema = z.object({
  eventId: uuid,
  status: z.enum(["going", "maybe", "not_going"]),
  note: z.string().trim().max(500).nullish(),
});

export const requestCampSchema = z.object({
  programId: uuid,
  editionId: uuid,
  ageGroupId: uuid.nullable(),
  priceOptionId: uuid.nullable(),
  days: z.array(isoDate).max(31).optional(),
  requestId: uuid,
});

export const requestTrainingSchema = z
  .object({
    serviceId: uuid,
    coachId: uuid.nullish(),
    sessionId: uuid.nullish(),
    startsAt: z.string().datetime({ offset: true }).nullish(),
    notes: z.string().trim().max(1000).nullish(),
    requestId: uuid,
  })
  .refine((v) => Boolean(v.sessionId) || Boolean(v.startsAt), { message: "slot" });

export const messageBody = z.string().trim().min(1).max(5000);
export const startDirectSchema = z.object({ targetId: uuid.nullable(), body: messageBody });
export const sendMessageSchema = z.object({ conversationId: uuid, body: messageBody });
export const blockSchema = z.object({ conversationId: uuid, blocked: z.boolean() });
export const reportSchema = z.object({ messageId: uuid, reason: z.string().trim().min(3).max(1000) });

export const createPairingSchema = z.object({ athleteId: uuid, acceptConsent: z.literal(true) });
export const invitePlayerSchema = z.object({
  athleteId: uuid,
  email: z.string().trim().toLowerCase().max(254).regex(/^[^@\s]+@[^@\s]+\.[^@\s]+$/).refine((e) => !e.endsWith(".invalid")),
});
export const approveSchema = z.object({ athleteId: uuid, acceptConsent: z.literal(true) });
export const revokeSchema = z.object({ athleteId: uuid, reason: z.string().trim().max(300).nullish() });
export const declineNoteSchema = z.string().trim().max(500).nullable().transform((v) => (v ? v : null));
export const approveRequestSchema = z.object({ consentRequestId: uuid, acceptedKeys: z.array(z.string().max(80)).max(30) });

export const settingsSchema = z.object({
  portalEnabled: z.boolean(),
  approvalAge: z.number().int().min(0).max(18),
  requestsEnabled: z.boolean(),
  messagingEnabled: z.boolean(),
  repliesInChannels: z.boolean(),
  quietStart: hhmm,
  quietEnd: hhmm,
  retentionMonths: z.number().int().min(12).max(120),
  selfBookingEnabled: z.boolean(),
  selfBookingMinAge: z.number().int().min(0).max(18),
});

// Self-booking (109900)
export const selfBookingSetSchema = z.object({ athleteId: uuid, allowed: z.boolean() });
/** Monthly limit in the record currency; null removes it. */
export const selfBookingLimitSchema = z.object({ athleteId: uuid, limit: z.number().min(0).max(100000).multipleOf(0.01).nullable() });
export const adminSelfBookingSchema = z.object({
  athleteId: uuid,
  guardianProfileId: uuid,
  allowed: z.boolean(),
  channel: z.enum(["in_person", "phone", "email", "paper_form"]),
  confirmedOn: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  confirmed: z.literal(true),
});
export const ptAvailabilitySchema = z.object({ serviceId: uuid, fromDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).nullish(), days: z.number().int().min(1).max(28).nullish() });

// ---------------------------------------------------------------------------
// Pairing codes: 8 characters from an alphabet without look-alikes (no 0/O,
// 1/I/L). 31^8 ≈ 8.5e11 codes, one use, 10 minutes, device lock after 5 misses.
// ---------------------------------------------------------------------------
export const PAIR_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
export const PAIR_CODE_LENGTH = 8;

export function newPairingCode(): string {
  let s = "";
  for (let i = 0; i < PAIR_CODE_LENGTH; i++) s += PAIR_ALPHABET[randomInt(PAIR_ALPHABET.length)];
  return s;
}

/** Upper-case, drop spaces / dashes; null when it cannot be a code. */
export function normalizePairingCode(input: string): string | null {
  const c = (input ?? "").toUpperCase().replace(/[\s-]/g, "");
  if (c.length !== PAIR_CODE_LENGTH) return null;
  for (const ch of c) if (!PAIR_ALPHABET.includes(ch)) return null;
  return c;
}

export function hashPairingCode(code: string): string {
  return createHash("sha256").update(code, "utf8").digest("hex");
}

/** HMAC of a device key (cookie id, else hashed IP) so the DB never sees it raw. */
export function deviceHash(secret: string, key: string): string {
  return createHmac("sha256", secret).update(`player-pair:${key}`, "utf8").digest("hex");
}

/** Placeholder login address of a managed (device) account: never deliverable (RFC 2606 .invalid). */
export function managedEmail(id: string): string {
  return `${id}@players.invalid`;
}
export function isManagedEmail(email: string | null | undefined): boolean {
  return Boolean(email && email.toLowerCase().endsWith("@players.invalid"));
}

// ---------------------------------------------------------------------------
// Mappers (snake_case RPC JSON -> contract shapes; whitelisted)
// ---------------------------------------------------------------------------
type J = Record<string, unknown>;
const str = (v: unknown): string | null => (typeof v === "string" ? v : null);
const num = (v: unknown): number | null => (typeof v === "number" ? v : typeof v === "string" && v !== "" && !Number.isNaN(Number(v)) ? Number(v) : null);
const bool = (v: unknown): boolean => v === true || v === "true";

export function mapAccountState(j: J | null | undefined): PlayerAccountState {
  if (!j || !bool(j.linked)) return { linked: false, featureEnabled: bool(j?.feature_enabled) };
  const status = str(j.status);
  const method = str(j.method);
  return {
    linked: true,
    featureEnabled: bool(j.feature_enabled),
    athleteId: String(j.athlete_id),
    firstName: str(j.first_name) ?? "",
    status: status === "active" || status === "revoked" ? status : "pending",
    method: method === "device" || method === "legacy" || method === "self_join" ? method : "email",
    approvalRequired: bool(j.approval_required),
    expiresAt: str(j.expires_at),
    revokedAt: str(j.revoked_at),
    isAdult: bool(j.is_adult),
    messagingAllowed: bool(j.messaging_allowed),
    requestsAllowed: bool(j.requests_allowed),
    repliesInChannels: bool(j.replies_in_channels),
    quietStart: str(j.quiet_start) ?? "21:00",
    quietEnd: str(j.quiet_end) ?? "07:00",
    timezone: str(j.timezone) ?? "UTC",
  };
}

export function mapScheduleItem(j: J): PlayerScheduleItem {
  const kind = str(j.kind);
  const rsvp = str(j.rsvp);
  return {
    kind: kind === "club_event" || kind === "booked_session" ? kind : "team_event",
    eventId: str(j.event_id),
    bookingId: str(j.booking_id),
    type: str(j.type) ?? "training",
    title: str(j.title) ?? "",
    startsAt: String(j.starts_at),
    endsAt: str(j.ends_at),
    location: str(j.location),
    teamId: str(j.team_id),
    teamName: str(j.team_name),
    status: str(j.status) === "cancelled" ? "cancelled" : "scheduled",
    rsvp: rsvp === "going" || rsvp === "maybe" || rsvp === "not_going" ? rsvp : null,
    rsvpOpen: bool(j.rsvp_open),
  };
}

export function mapWeek(j: J): PlayerWeek {
  const items = Array.isArray(j.items) ? (j.items as J[]) : [];
  return { from: String(j.from), to: String(j.to), timezone: str(j.timezone) ?? "UTC", items: items.map(mapScheduleItem) };
}

export function mapRoster(rows: J[]): PlayerRosterRow[] {
  return rows.map((r) => ({
    athleteId: String(r.athlete_id),
    firstName: str(r.first_name) ?? "",
    lastInitial: (str(r.last_initial) ?? "").slice(0, 1),
    jerseyNumber: num(r.jersey_number),
    position: str(r.player_position),
    photoPath: str(r.photo_path),
    isMe: bool(r.is_me),
  }));
}

export function mapCampOffers(rows: J[]): PlayerCampOffer[] {
  return rows.map((o) => {
    const a = str(o.availability);
    return {
      programId: String(o.program_id),
      editionId: String(o.edition_id),
      programName: str(o.program_name) ?? "",
      editionName: str(o.edition_name),
      startsOn: String(o.starts_on),
      endsOn: String(o.ends_on),
      ageGroupId: str(o.age_group_id),
      ageGroupLabel: str(o.age_group_label),
      options: (Array.isArray(o.options) ? (o.options as J[]) : []).map((x) => ({ id: String(x.id), label: str(x.label) ?? "", daysCount: num(x.days_count) ?? 0 })),
      availability: a === "full" || a === "approval" ? a : "ok",
      alreadyRequested: bool(o.already_requested),
    };
  });
}

export function mapTrainingCatalog(j: J): PlayerTrainingCatalog {
  const services = Array.isArray(j.services) ? (j.services as J[]) : [];
  const slots = Array.isArray(j.slots) ? (j.slots as J[]) : [];
  return {
    timezone: str(j.timezone) ?? "UTC",
    enabled: bool(j.enabled),
    services: services.map((s) => ({
      id: String(s.id),
      name: str(s.name) ?? "",
      kind: str(s.kind) ?? "",
      durationMin: num(s.duration_min) ?? 0,
      coaches: (Array.isArray(s.coaches) ? (s.coaches as J[]) : []).map((c) => ({ id: String(c.id), name: str(c.display_name) ?? str(c.name) })),
      individual: bool(s.individual),
    })),
    slots: slots.map((x) => ({
      serviceId: String(x.service_id),
      serviceName: str(x.service_name) ?? "",
      kind: str(x.kind) ?? "",
      coachId: String(x.coach_id),
      coachName: str(x.coach_name),
      sessionId: str(x.session_id),
      startsAt: String(x.starts_at),
      endsAt: String(x.ends_at),
      placesLeft: num(x.places_left),
      location: str(x.location),
    })),
  };
}

const REQUEST_STATUSES = ["awaiting_guardian", "awaiting_payment", "awaiting_club", "confirmed", "declined", "expired", "cancelled"] as const;
export function mapPlayerRequests(rows: J[]): PlayerRequest[] {
  return rows.map((r) => {
    const s = str(r.status) as PlayerRequest["status"] | null;
    return {
      consentRequestId: String(r.consent_request_id),
      kind: str(r.kind) === "training" ? "training" : "camp",
      itemId: String(r.item_id),
      title: str(r.title) ?? "",
      startsAt: str(r.starts_at),
      endsAt: str(r.ends_at),
      status: s && (REQUEST_STATUSES as readonly string[]).includes(s) ? s : "awaiting_club",
      expiresAt: str(r.expires_at),
      createdAt: String(r.created_at),
      note: str(r.note),
      selfBooked: bool(r.self_booked),
      pay: mapPay(r.pay),
    };
  });
}

function mapPay(v: unknown): PlayerRequest["pay"] {
  if (!v || typeof v !== "object") return null;
  const p = v as J;
  const amount = num(p.amount);
  const invoiceId = str(p.invoice_id);
  const currency = str(p.currency);
  return invoiceId && currency && amount !== null && amount > 0 ? { invoiceId, amount, currency } : null;
}

const SELF_REASONS: readonly SelfBookingReason[] = ["adult", "club_off", "below_floor", "no_guardian", "guardian_on", "guardian_off", "default_on", "default_off", "consents", "limit"];
export function selfReason(v: unknown): SelfBookingReason {
  return typeof v === "string" && (SELF_REASONS as readonly string[]).includes(v) ? (v as SelfBookingReason) : "default_off";
}

export function mapSelfBookingStatus(j: J | null | undefined): PlayerSelfBookingStatus {
  const r = j ?? {};
  return { allowed: bool(r.allowed), adult: bool(r.adult), reason: selfReason(r.reason), hasLimit: bool(r.has_limit), limitLeft: r.limit_left !== false };
}

export function mapRequestOutcome(j: J | null | undefined): PlayerRequestOutcome {
  const r = j ?? {};
  return {
    consentRequestId: String(r.consent_request_id ?? ""),
    itemId: String(r.item_id ?? ""),
    selfBooked: bool(r.self_booked),
    reason: typeof r.reason === "string" && (SELF_REASONS as readonly string[]).includes(r.reason) ? (r.reason as SelfBookingReason) : null,
  };
}

export function mapGuardianSelfBooking(j: J | null | undefined): GuardianSelfBookingView {
  const r = j ?? {};
  return {
    athleteId: String(r.athlete_id ?? ""),
    allowed: bool(r.allowed),
    reason: selfReason(r.reason),
    adult: bool(r.adult),
    minAge: num(r.min_age) ?? 13,
    legalFloor: num(r.legal_floor) ?? 0,
    clubEnabled: bool(r.club_enabled),
    offByMe: bool(r.off_by_me),
    lockedByOther: bool(r.locked_by_other),
    canTurnOn: bool(r.can_turn_on),
    canTurnOff: bool(r.can_turn_off),
    monthlyLimit: num(r.monthly_limit),
    limitLockedByOther: bool(r.limit_locked_by_other),
    currency: str(r.currency) ?? "",
    spentThisMonth: num(r.spent_this_month) ?? 0,
    offLinked: bool(r.off_linked),
    offByName: str(r.off_by_name),
    offById: str(r.off_by_id),
  };
}

const arr = (v: unknown): J[] => (Array.isArray(v) ? (v as J[]) : []);
export function mapPtAvailability(j: J): PlayerPtAvailability {
  const sv = (j.service ?? {}) as J;
  const set = (j.settings ?? {}) as J;
  const hours: PlayerPtAvailability["venueHours"] = {};
  for (const [k, v] of Object.entries((j.venue_hours ?? {}) as J)) if (v && typeof v === "object") hours[k] = v as Record<string, [string, string][]>;
  return {
    timezone: str(j.timezone) ?? "UTC",
    availabilityMode: str(j.availability_mode) ?? "declared",
    fromDate: str(j.from_date) ?? "",
    days: num(j.days) ?? 14,
    slotStepMin: num(set.slot_step_min) ?? 30,
    leadHours: num(set.lead_hours) ?? 0,
    service: {
      id: String(sv.id ?? ""), name: str(sv.name) ?? "", durationMin: num(sv.duration_min) ?? 60,
      venueId: str(sv.venue_id), maxParticipants: num(sv.max_participants) ?? 1,
    },
    coaches: arr(j.coaches).map((c) => ({ id: String(c.id), name: str(c.name) })),
    templates: arr(j.templates).map((t) => ({
      coachId: String(t.coach_id), weekday: num(t.weekday) ?? 1, startTime: str(t.start_time) ?? "00:00", endTime: str(t.end_time) ?? "00:00",
      capacity: num(t.capacity) ?? 1, validFrom: str(t.valid_from), validUntil: str(t.valid_until), venueId: str(t.venue_id), serviceId: str(t.service_id),
    })),
    windows: arr(j.windows).map((w) => ({
      coachId: String(w.coach_id), startsAt: String(w.starts_at), endsAt: String(w.ends_at), capacity: num(w.capacity) ?? 1,
      venueId: str(w.venue_id), serviceId: str(w.service_id),
    })),
    blackouts: arr(j.blackouts).map((b) => ({ coachId: str(b.coach_id), venueId: str(b.venue_id), startsAt: String(b.starts_at), endsAt: String(b.ends_at) })),
    busy: arr(j.busy).map((b) => ({ coachId: String(b.coach_id), serviceId: String(b.service_id), start: String(b.start), end: String(b.end), booked: num(b.booked) ?? 0 })),
    venueHours: hours,
  };
}

export function mapGuardianRequests(rows: J[]): GuardianRequest[] {
  return rows.map((r) => {
    const prices = new Map<string, J>((Array.isArray(r.prices) ? (r.prices as J[]) : []).map((p) => [String(p.id), p]));
    const st = str(r.status);
    return {
      consentRequestId: String(r.consent_request_id),
      athleteId: String(r.athlete_id),
      athleteFirstName: str(r.athlete_first_name) ?? "",
      status: st === "accepted" || st === "declined" || st === "expired" || st === "revoked" ? st : "pending",
      createdAt: String(r.created_at),
      expiresAt: str(r.expires_at),
      selfBookedAt: str(r.self_booked_at),
      items: (Array.isArray(r.items) ? (r.items as J[]) : []).map((i) => {
        const p = prices.get(String(i.id));
        return {
          kind: str(i.kind) === "training" ? "training" : "camp",
          itemId: String(i.id),
          title: [str(i.activity), str(i.edition)].filter(Boolean).join(" — "),
          startsAt: str(i.starts_at) ?? str(i.starts_on),
          endsAt: str(i.ends_at) ?? str(i.ends_on),
          amount: p ? num(p.amount) : null,
          currency: p ? str(p.currency) : null,
          status: str(i.status) ?? "",
          invoiceId: p ? str(p.invoice_id) : null,
        };
      }),
      consentForms: (Array.isArray(r.consent_forms) ? (r.consent_forms as J[]) : []).map((f) => ({
        id: String(f.id),
        key: String(f.key),
        title: str(f.title) ?? "",
        version: num(f.version) ?? 1,
        required: bool(f.required),
      })),
    };
  });
}

export function mapGuardianAccounts(rows: J[]): GuardianPlayerAccount[] {
  return rows.map((r) => {
    const s = str(r.status);
    const m = str(r.method);
    return {
      athleteId: String(r.athlete_id),
      firstName: str(r.first_name) ?? "",
      age: num(r.age),
      status: s === "pending" || s === "active" || s === "revoked" ? s : "none",
      method: m === "email" || m === "device" || m === "legacy" || m === "self_join" ? m : null,
      approvalRequired: bool(r.approval_required),
      approvedAt: str(r.approved_at),
      revokedAt: str(r.revoked_at),
      canReapprove: bool(r.can_reapprove),
      expiresAt: str(r.expires_at),
    };
  });
}

export function mapSettings(j: J): PlayerPortalSettings {
  return {
    featureEnabled: bool(j.feature_enabled),
    portalEnabled: bool(j.portal_enabled),
    approvalAge: num(j.approval_age) ?? 12,
    approvalAgeFloor: num(j.approval_age_floor) ?? 0,
    requestsEnabled: bool(j.requests_enabled),
    messagingEnabled: bool(j.messaging_enabled),
    repliesInChannels: bool(j.replies_in_channels),
    quietStart: str(j.quiet_start) ?? "21:00",
    quietEnd: str(j.quiet_end) ?? "07:00",
    retentionMonths: num(j.retention_months) ?? 24,
    selfBookingEnabled: j.self_booking_enabled === undefined ? true : bool(j.self_booking_enabled),
    selfBookingMinAge: num(j.self_booking_min_age) ?? 13,
  };
}

/** Club-local "today" (YYYY-MM-DD) in a time zone. */
export function localDate(timeZone: string, at: Date = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(at);
}

export function addDays(isoDay: string, days: number): string {
  const d = new Date(`${isoDay}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}
