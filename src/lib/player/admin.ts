import { z } from "zod";
import type { PlayerAccountMethod } from "./contract";

/**
 * Player portal: admin-assisted set-up and approval (migration
 * 20250420109860). Pure types, schemas and mappers: client-safe, unit tested
 * in tests/unit/player-admin-assisted.test.ts. The database decides (admin of
 * the club, the guardian belongs to the athlete, COPPA, "most protective
 * wins"); these only shape input and output.
 */

export const ASSISTED_CHANNELS = ["in_person", "phone", "email", "paper_form"] as const;
export type AssistedChannel = (typeof ASSISTED_CHANNELS)[number];
export const ASSISTED_NOTE_MAX = 300;

export const ADMIN_LIST_STATUSES = ["pending", "unconfirmed", "revoked", "active", "all"] as const;
export type AdminListStatus = (typeof ADMIN_LIST_STATUSES)[number];

/** Admin panel status: no login yet / waiting / live / turned off. */
export type AdminAccountStatus = "none" | "pending" | "active" | "revoked";

export type AdminGuardianOption = {
  profileId: string;
  name: string;
  /** Restore rule: may this guardian be named (only the revoking one after a guardian's revoke)? */
  canConfirm: boolean;
  isRevoker: boolean;
  /** Joined the family less than 24 hours ago: cannot be named yet (migration 20250420109870). */
  tooNew: boolean;
  /** Staff of the club: never selectable (migration 20250420109880). */
  isStaff: boolean;
};

export type AdminPlayerAccountView = {
  featureOn: boolean;
  athleteId: string;
  firstName: string;
  age: number | null;
  approvalAge: number;
  /** COPPA (US under 13): only a parent can approve; the assisted form is not offered. */
  guardianOnly: boolean;
  status: AdminAccountStatus;
  hasLogin: boolean;
  /** Active but waiting for a guardian's confirmation (30-day window). */
  unconfirmed: boolean;
  confirmBy: string | null;
  method: PlayerAccountMethod | null;
  approvalRequired: boolean;
  approvedAt: string | null;
  approvedByName: string | null;
  expiresAt: string | null;
  revokedAt: string | null;
  /** Who turned it off: a guardian, staff, the family-contact e-mail link, or the system (unlink / expiry). */
  revokedBy: "guardian" | "staff" | "family_contact" | "system" | null;
  revokedByName: string | null;
  /** False when the guardian (or contact address) that paused the account is no longer in the family: nobody can be named. */
  revokerInFamily: boolean;
  /** Another record of this child, or this login, is paused by a guardian: the office cannot approve. */
  duplicateOfPaused: boolean;
  restoreNeedsForm: boolean;
  guardians: AdminGuardianOption[];
  lastAssisted: {
    kind: "approve" | "restore";
    channel: AssistedChannel;
    confirmedOn: string;
    createdAt: string;
    guardianName: string | null;
    recordedByName: string | null;
    noticeSentAt: string | null;
  } | null;
};

export type AdminPlayerAccountRow = {
  athleteId: string;
  firstName: string;
  lastName: string;
  familyId: string | null;
  familyName: string | null;
  age: number | null;
  status: "pending" | "active" | "revoked";
  unconfirmed: boolean;
  method: PlayerAccountMethod | null;
  createdAt: string | null;
  expiresAt: string | null;
  confirmBy: string | null;
  revokedAt: string | null;
  guardiansWithLogin: number;
};

/** What the panel offers, from the view (the database re-checks every rule). */
export function adminPanelActions(v: AdminPlayerAccountView): { setup: boolean; assist: boolean; assistKind: "approve" | "restore" | null } {
  if (!v.featureOn) return { setup: false, assist: false, assistKind: null };
  const setup = v.status === "none";
  const waiting = v.hasLogin && (v.status === "pending" || v.unconfirmed || v.status === "revoked");
  const assist = waiting && !v.guardianOnly && !v.duplicateOfPaused && v.guardians.some((g) => g.canConfirm);
  return { setup, assist, assistKind: assist ? (v.status === "revoked" ? "restore" : "approve") : null };
}

// ---------------------------------------------------------------------------
// Input schemas
// ---------------------------------------------------------------------------
const uuid = z.string().uuid();
const isoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

export const adminSetupSchema = z.object({ athleteId: uuid });
export const adminInviteSchema = z.object({ athleteId: uuid, email: z.string().trim().toLowerCase().email().max(254) });
export const assistedApproveSchema = z.object({
  athleteId: uuid,
  guardianProfileId: uuid,
  channel: z.enum(ASSISTED_CHANNELS),
  confirmedOn: isoDate,
  note: z.string().trim().max(ASSISTED_NOTE_MAX).nullish().transform((v) => (v ? v : null)),
  /** The mandatory "The guardian confirmed they allow this account" tick. */
  confirmed: z.literal(true),
});
export type AssistedApproveInput = z.input<typeof assistedApproveSchema>;

export const adminListSchema = z.object({
  status: z.enum(ADMIN_LIST_STATUSES).catch("pending"),
  q: z.string().trim().max(80).catch(""),
});

/** The confirmation date may not be after the club's today (both YYYY-MM-DD). */
export function isFutureDay(day: string, today: string): boolean {
  return day > today;
}

// ---------------------------------------------------------------------------
// Mappers (whitelisted)
// ---------------------------------------------------------------------------
type J = Record<string, unknown>;
const str = (v: unknown): string | null => (typeof v === "string" ? v : null);
const num = (v: unknown): number | null => (typeof v === "number" ? v : typeof v === "string" && v !== "" && !Number.isNaN(Number(v)) ? Number(v) : null);
const bool = (v: unknown): boolean => v === true || v === "true";
const method = (v: unknown): PlayerAccountMethod | null =>
  v === "email" || v === "device" || v === "legacy" || v === "self_join" ? v : null;
const channel = (v: unknown): AssistedChannel => (ASSISTED_CHANNELS as readonly string[]).includes(String(v)) ? (v as AssistedChannel) : "in_person";

export function mapAdminView(j: J): AdminPlayerAccountView {
  const s = str(j.status);
  const rb = str(j.revoked_by);
  const last = (j.last_assisted ?? null) as J | null;
  return {
    featureOn: bool(j.feature_on),
    athleteId: String(j.athlete_id ?? ""),
    firstName: str(j.first_name) ?? "",
    age: num(j.age),
    approvalAge: num(j.approval_age) ?? 12,
    guardianOnly: bool(j.guardian_only),
    status: s === "pending" || s === "active" || s === "revoked" ? s : "none",
    hasLogin: bool(j.has_login),
    unconfirmed: bool(j.unconfirmed),
    confirmBy: str(j.confirm_by),
    method: method(j.method),
    approvalRequired: bool(j.approval_required),
    approvedAt: str(j.approved_at),
    approvedByName: str(j.approved_by_name),
    expiresAt: str(j.expires_at),
    revokedAt: str(j.revoked_at),
    revokedBy: rb === "guardian" || rb === "staff" || rb === "family_contact" || rb === "system" ? rb : null,
    revokedByName: str(j.revoked_by_name),
    revokerInFamily: j.revoker_in_family === undefined || j.revoker_in_family === null ? true : bool(j.revoker_in_family),
    duplicateOfPaused: bool(j.duplicate_of_paused),
    restoreNeedsForm: bool(j.restore_needs_form),
    guardians: (Array.isArray(j.guardians) ? (j.guardians as J[]) : []).map((g) => ({
      profileId: String(g.profile_id ?? ""),
      name: str(g.name) ?? "",
      canConfirm: bool(g.can_confirm),
      isRevoker: bool(g.is_revoker),
      tooNew: bool(g.too_new),
      isStaff: bool(g.is_staff),
    })).filter((g) => g.profileId),
    lastAssisted: last ? {
      kind: last.kind === "restore" ? "restore" : "approve",
      channel: channel(last.channel),
      confirmedOn: str(last.confirmed_on) ?? "",
      createdAt: str(last.created_at) ?? "",
      guardianName: str(last.guardian_name),
      recordedByName: str(last.recorded_by_name),
      noticeSentAt: str(last.notice_sent_at),
    } : null,
  };
}

export function mapAdminRows(rows: J[]): AdminPlayerAccountRow[] {
  return rows.map((r) => {
    const s = str(r.status);
    return {
      athleteId: String(r.athlete_id ?? ""),
      firstName: str(r.first_name) ?? "",
      lastName: str(r.last_name) ?? "",
      familyId: str(r.family_id),
      familyName: str(r.family_name),
      age: num(r.age),
      status: s === "active" || s === "revoked" ? s : "pending",
      unconfirmed: bool(r.unconfirmed),
      method: method(r.method),
      createdAt: str(r.created_at),
      expiresAt: str(r.expires_at),
      confirmBy: str(r.confirm_by),
      revokedAt: str(r.revoked_at),
      guardiansWithLogin: num(r.guardians_with_login) ?? 0,
    };
  });
}
