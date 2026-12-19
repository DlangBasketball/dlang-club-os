import "server-only";
import { createClient } from "@/lib/supabase/server";
import { getSessionUser } from "@/lib/auth/get-user";
import { logError } from "@/lib/log";

/**
 * Club teams no longer wait for payment (migration
 * 20250420107500_team_enrolment_without_payment.sql): payment is a separate
 * status. The SQL functions scope every read: families see their own
 * children, admins and finance see the club list, coaches never see amounts.
 */

type Rpc = { rpc: (fn: string, args?: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }> };
async function db(): Promise<Rpc> { return (await createClient()) as unknown as Rpc; }

export type PaymentStatus = "due" | "partly_paid" | "paid" | "overdue";

export type MyEnrolmentPayment = {
  athleteId: string; programId: string; programName: string; invoiceId: string | null; invoiceNumber: string | null;
  status: PaymentStatus | null; amountOpen: number; total: number | null; currency: string | null; dueDate: string | null;
};

export type UnpaidPlayer = {
  athleteId: string; name: string; familyName: string | null; programName: string; teams: string | null;
  invoiceId: string | null; invoiceNumber: string | null; status: PaymentStatus; amountOpen: number; total: number | null;
  currency: string | null; dueDate: string | null;
};

export type StuckEnrolment = {
  registrationId: string; athleteId: string; name: string; familyName: string | null; programName: string;
  teamId: string | null; teamName: string | null; status: PaymentStatus | null; amountOpen: number; currency: string | null; registeredAt: string;
};

const num = (v: unknown): number => (v == null ? 0 : Number(v));

/** Parent: payment status of each child's club enrolment. */
export async function getMyEnrolmentPayments(): Promise<MyEnrolmentPayment[]> {
  const { data, error } = await (await db()).rpc("my_enrolment_payments");
  if (error) { logError("my_enrolment_payments", error); return []; }
  return ((data ?? []) as Record<string, unknown>[]).map((r) => ({
    athleteId: String(r.athlete_id), programId: String(r.program_id), programName: String(r.program_name ?? ""),
    invoiceId: (r.invoice_id as string | null) ?? null, invoiceNumber: (r.invoice_number as string | null) ?? null,
    status: (r.payment_status as PaymentStatus | null) ?? null, amountOpen: num(r.amount_open),
    total: r.total == null ? null : num(r.total), currency: (r.currency as string | null) ?? null, dueDate: (r.due_date as string | null) ?? null,
  }));
}

/** Admin + finance: enrolled players who have not paid in full. */
export async function getUnpaidEnrolledPlayers(): Promise<UnpaidPlayer[]> {
  const me = await getSessionUser();
  if (!me?.orgId || !(me.roles.includes("admin") || me.roles.includes("finance"))) return [];
  const { data, error } = await (await db()).rpc("unpaid_enrolled_players");
  if (error) { logError("unpaid_enrolled_players", error); return []; }
  return ((data ?? []) as Record<string, unknown>[]).map((r) => ({
    athleteId: String(r.athlete_id), name: `${r.first_name ?? ""} ${r.last_name ?? ""}`.trim(), familyName: (r.family_name as string | null) ?? null,
    programName: String(r.program_name ?? ""), teams: (r.teams as string | null) ?? null,
    invoiceId: (r.invoice_id as string | null) ?? null, invoiceNumber: (r.invoice_number as string | null) ?? null,
    status: r.payment_status as PaymentStatus, amountOpen: num(r.amount_open), total: r.total == null ? null : num(r.total),
    currency: (r.currency as string | null) ?? null, dueDate: (r.due_date as string | null) ?? null,
  }));
}

/** Admin: children still waiting under the old "pay first" rule, with the team each one chose. */
export async function getStuckEnrolments(): Promise<StuckEnrolment[]> {
  const me = await getSessionUser();
  if (!me?.orgId || !me.roles.includes("admin")) return [];
  const { data, error } = await (await db()).rpc("enrolment_stuck_list");
  if (error) { logError("enrolment_stuck_list", error); return []; }
  return ((data ?? []) as Record<string, unknown>[]).map((r) => ({
    registrationId: String(r.registration_id), athleteId: String(r.athlete_id), name: `${r.first_name ?? ""} ${r.last_name ?? ""}`.trim(),
    familyName: (r.family_name as string | null) ?? null, programName: String(r.program_name ?? ""),
    teamId: (r.team_id as string | null) ?? null, teamName: (r.team_name as string | null) ?? null,
    status: (r.payment_status as PaymentStatus | null) ?? null, amountOpen: num(r.amount_open), currency: (r.currency as string | null) ?? null,
    registeredAt: String(r.registered_at),
  }));
}
