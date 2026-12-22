"use server";

import { orgCanWrite } from "@/lib/platform/org-entitlements";
import { parentSignupsPaused } from "@/lib/teams/pause";
import { z } from "zod";
import { getLocaleContext, getTranslations } from "@/lib/i18n/server";
import { redirect } from "next/navigation";
import { headers } from "next/headers";
import { revalidatePath } from "next/cache";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";
import { getSessionUser } from "@/lib/auth/get-user";
import { getOrgEmailContext } from "@/lib/email/org-context";
import { getOrgAlertRecipients } from "@/lib/data/org-alert-recipients";
import { sendEmail } from "@/lib/email/resend";
import { registrationConfirmation, adminRegistrationAlert } from "@/lib/email/templates";
import type { Json } from "@/types/database";
import { requireRole, writeAudit, type ActionResult as PeopleResult } from "@/lib/people/server";
import {
  registrationEditSchema,
  registrationCreateSchema,
  cancelSchema,
  firstIssueKey,
  type RegistrationEditInput,
  type RegistrationCreateInput,
} from "@/lib/people/validation";
import { logError } from "@/lib/log";
import { consentRequired } from "@/lib/consents/media";
import { getTenant } from "@/lib/tenant/server";
import { hostPinnedOrgId } from "@/lib/tenant/public-scope";
import { getRegistrationConfig, storeRegistrationExtras, type ChildAnswers } from "@/lib/registration-form/server";
import { validateRegistrationExtras, type BuiltinField, type ChildExtras } from "@/lib/registration-form/config";
import { issueContractsForRegistrations } from "@/lib/contracts/server";
import { refillAfterCancellation } from "@/lib/club-admin/waitlist-server";
import { revalidatePersonEverywhere } from "@/lib/people/revalidate";
import { submitClubRequestsForPublicForm } from "@/lib/public-entry/club-request";

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------
const childSchema = z.object({
  firstName: z.string().trim().min(1, "First name is required"),
  lastName: z.string().trim().min(1, "Last name is required"),
  dob: z.string().trim().min(1, "Date of birth is required").refine(
    (v) => !Number.isNaN(Date.parse(v)) && new Date(v) < new Date(),
    "Enter a valid past date",
  ),
  gender: z.string().optional().default(""),
  allergies: z.string().optional().default(""),
  conditions: z.string().optional().default(""),
  medicalNotes: z.string().optional().default(""),
  /** Configured extra built-ins (school, nationality, ...) — see the registration form editor. */
  extras: z.record(z.string(), z.string().max(2000)).optional().default({}),
  /** Answers to the programme's custom questions, by question id. */
  answers: z.record(z.string(), z.unknown()).optional().default({}),
});

const schema = z.object({
  programSlug: z.string().min(1),
  parent: z.object({
    name: z.string().trim().min(1, "Your name is required"),
    email: z.string().trim().email("Enter a valid email"),
    phone: z.string().trim().min(3, "Phone is required"),
    address: z.string().optional().default(""),
    emergencyName: z.string().trim().min(1, "Emergency contact name is required"),
    emergencyPhone: z.string().trim().min(3, "Emergency contact phone is required"),
  }),
  children: z.array(childSchema).min(1, "Add at least one child"),
  consents: z.array(z.string()).default([]),
});

export type RegistrationInput = z.infer<typeof schema>;
/** signIn: the e-mail belongs to a family with an account (SIGN_IN_REQUIRED) — show a sign-in link. */
export type SubmitResult = { ok: false; formError?: string; errors?: Record<string, string>; signIn?: boolean };

function flatten(err: z.ZodError): Record<string, string> {
  const out: Record<string, string> = {};
  for (const issue of err.issues) out[issue.path.join(".")] = issue.message;
  return out;
}

// ---------------------------------------------------------------------------
// Public submission
// ---------------------------------------------------------------------------
export async function submitRegistration(input: RegistrationInput): Promise<SubmitResult> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return { ok: false, errors: flatten(parsed.error) };
  const data = parsed.data;

  const supabase = createAdminClient();

  // Re-resolve the program server-side (never trust client price/id).
  // WEB-27: on a club host only that club's programme matches the slug.
  const pinned = hostPinnedOrgId(await getTenant());
  let programQuery = supabase
    .from("programs")
    .select("id,org_id,name,price_chf,is_public,is_active")
    .eq("slug", data.programSlug);
  if (pinned) programQuery = programQuery.eq("org_id", pinned);
  const { data: program } = await programQuery.maybeSingle();
  if (!program || !program.is_public || !program.is_active) {
    return { ok: false, formError: (await getTranslations())("editOps.registration.closed") };
  }
  if (await parentSignupsPaused(program.org_id)) {
    return { ok: false, formError: (await getTranslations(program.org_id))("teamRequests.errors.paused") };
  }
  // SaaS billing (N22): a read-only club takes no new registrations.
  if (!(await orgCanWrite(program.org_id))) {
    return { ok: false, formError: (await getTranslations(program.org_id))("saasBilling.readOnlyError") };
  }

  // Enforce required consents (authoritative — from the DB, not the client).
  const { data: forms } = await supabase
    .from("consent_forms")
    .select("key,is_required")
    .eq("org_id", program.org_id)
    .eq("is_active", true);
  // OPS-27: media / photo consent is never required to register.
  const required = (forms ?? []).filter((f) => consentRequired(f.key, f.is_required)).map((f) => f.key);
  const accepted = new Set(data.consents);
  const missing = required.filter((k) => !accepted.has(k));
  if (missing.length > 0) {
    return { ok: false, formError: (await getTranslations(program.org_id))("registration.consents.missing") };
  }

  // Registration form editor: configured built-ins and custom questions
  // (the default config reproduces the original form).
  const config = await getRegistrationConfig(program.org_id, program.id);
  const tCfg = await getTranslations(program.org_id);
  const extraErrors: Record<string, string> = {};
  const parentCheck = validateRegistrationExtras(config, { address: data.parent.address }, {}, "parent");
  for (const [k, key] of Object.entries(parentCheck.errors)) extraErrors[`parent.${k}`] = tCfg.dynamic(key);
  const perChild = data.children.map((c, i) => {
    const values: ChildExtras = { ...(c.extras as ChildExtras), gender: c.gender, allergies: c.allergies, conditions: c.conditions, medicalNotes: c.medicalNotes };
    const r = validateRegistrationExtras(config, values, c.answers, "child");
    for (const [k, key] of Object.entries(r.errors)) extraErrors[`children.${i}.${k}`] = tCfg.dynamic(key);
    return r;
  });
  if (Object.keys(extraErrors).length) return { ok: false, errors: extraErrors };
  // A field the club hid is never stored, whatever the client sent.
  const keep = (k: BuiltinField, v: string) => (config.builtin[k].shown ? v : "");

  // Client IP for the consent/waiver audit trail.
  const hdrs = await headers();
  const ip = (hdrs.get("x-forwarded-for") ?? "").split(",")[0].trim() || null;

  // Signed-in visitor (Workstream B): their own family and children are reused
  // (no duplicate family / child). The profile id is resolved here from the
  // session, never taken from the client; register_public honours it from the
  // service role only.
  const viewer = await getSessionUser();
  const { data: rules } = await supabase.from("programs").select("*").eq("id", program.id).maybeSingle();
  if ((rules as { requires_club_approval?: boolean } | null)?.requires_club_approval) {
    // Club programme with club approval (Workstream C): a family request, never a direct registration.
    const tEntry = await getTranslations(program.org_id);
    if (!viewer) return { ok: false, formError: tEntry("entry.clubApproval.signIn") };
    const sent = await submitClubRequestsForPublicForm({
      profileId: viewer.id, currentOrgId: viewer.orgId, programId: program.id, orgId: program.org_id,
      parent: { name: data.parent.name, email: data.parent.email, phone: data.parent.phone, address: keep("address", data.parent.address),
                emergency_name: data.parent.emergencyName, emergency_phone: data.parent.emergencyPhone },
      children: data.children.map((c) => ({ first_name: c.firstName, last_name: c.lastName, dob: c.dob, gender: keep("gender", c.gender),
                                            allergies: keep("allergies", c.allergies), conditions: keep("conditions", c.conditions),
                                            medical_notes: keep("medicalNotes", c.medicalNotes) })),
    });
    if (!sent.ok) return { ok: false, formError: tEntry.dynamic(sent.key, undefined, tEntry("entry.errors.generic")) };
    revalidatePersonEverywhere(program.org_id);
    redirect(sent.enrolled ? "/parent/athletes?enrolled=1" : "/parent/club-programmes?requested=1");
  }

  const payload = {
    program_id: program.id,
    account_profile_id: viewer?.id ?? null,
    parent: {
      name: data.parent.name,
      email: data.parent.email,
      phone: data.parent.phone,
      address: keep("address", data.parent.address),
      emergency_name: data.parent.emergencyName,
      emergency_phone: data.parent.emergencyPhone,
    },
    children: data.children.map((c) => ({
      first_name: c.firstName,
      last_name: c.lastName,
      dob: c.dob,
      gender: keep("gender", c.gender),
      allergies: keep("allergies", c.allergies),
      conditions: keep("conditions", c.conditions),
      medical_notes: keep("medicalNotes", c.medicalNotes),
    })),
    consents: data.consents,
    ip,
  };

  const { data: result, error } = await supabase.rpc("register_public", {
    p_payload: payload as unknown as Json,
  });
  if (error) {
    const msg = error.message ?? "";
    const t = await getTranslations(program.org_id);
    // The family behind this e-mail has an account: it is never changed from
    // an anonymous form (SEC-01); the parent signs in and comes back here.
    if (/SIGN_IN_REQUIRED/.test(msg)) return { ok: false, formError: t("registration.errors.signInRequired"), signIn: true };
    if (/ALREADY_REGISTERED/.test(msg)) return { ok: false, formError: t("registration.errors.alreadyRegistered") };
    logError("register.rpc", error, { orgId: program.org_id });
    if (/REGISTRATION_CLOSED|PROGRAM_NOT_OPEN|AGE_OUT_OF_RANGE/.test(msg)) {
      const key = /AGE_OUT_OF_RANGE/.test(msg) ? "editOps.registration.ageOutOfRange" : "editOps.registration.closed";
      return { ok: false, formError: t(key) };
    }
    if (/VPC_REQUIRED/.test(msg)) return { ok: false, formError: t("registration.errors.vpcRequired") };
    return { ok: false, formError: t("registration.errors.generic") };
  }

  const r = (result ?? {}) as {
    invoice_number?: string;
    total_chf?: number;
    family_id?: string;
    registration_ids?: string[];
    athlete_ids?: string[];
  };
  // Custom answers + athlete built-ins, then the participation contracts.
  // Neither may undo the committed registration (both log and continue).
  const regIds = r.registration_ids ?? [];
  const athIds = r.athlete_ids ?? [];
  const rows: ChildAnswers[] = perChild
    .map((pc, i) => ({ athleteId: athIds[i], registrationId: regIds[i], extras: pc.extras, answers: pc.answers }))
    .filter((x) => x.athleteId && x.registrationId);
  await storeRegistrationExtras(program.org_id, program.id, config, rows);
  await issueContractsForRegistrations(program.org_id, regIds);
  const invoiceNumber = r.invoice_number ?? "";
  const total = Number(r.total_chf ?? 0);

  // Confirmation + admin alert. Email failure must NOT roll back the (committed) registration.
  try {
    const childNames = data.children.map((c) => `${c.firstName} ${c.lastName}`);
    // The club's own name, brand, currency, time zone and host (never the platform apex).
    // The parent reads the confirmation in the language they registered in; the
    // staff alert goes out in the club default language.
    const org = await getOrgEmailContext(program.org_id, (await getLocaleContext(program.org_id)).locale);
    const staffOrg = await getOrgEmailContext(program.org_id);
    const clubName = org.clubName;
    const conf = registrationConfirmation({
      ...org.brand,
      parentName: data.parent.name,
      programName: program.name,
      children: childNames,
      invoiceNumber,
      totalChf: total,
      dueDateLabel: org.f.date(new Date(Date.now() + 14 * 864e5)),
      manageUrl: org.link("/login"),
    });
    await sendEmail({ orgId: program.org_id, to: data.parent.email, subject: conf.subject, html: conf.html, fromName: org.senderName ?? clubName });

    // The club's own staff only (per-org setting or its admins): the alert
    // names the parent and children, so it never goes to a shared inbox.
    const adminInboxes = await getOrgAlertRecipients(program.org_id);
    if (adminInboxes.length) {
      const alert = adminRegistrationAlert({
        ...staffOrg.brand,
        programName: program.name,
        parentName: data.parent.name,
        children: childNames,
        totalChf: total,
        invoiceNumber,
      });
      for (const to of adminInboxes) {
        await sendEmail({ orgId: program.org_id, to, subject: alert.subject, html: alert.html, fromName: org.senderName ?? clubName });
      }
    }
  } catch (e) {
    console.error("[register] email error (non-fatal):", e);
  }

  revalidatePersonEverywhere(program.org_id);
  redirect(`/register/${data.programSlug}/success?ref=${encodeURIComponent(invoiceNumber)}`);
}

// ---------------------------------------------------------------------------
// Admin: update a registration's status
// ---------------------------------------------------------------------------
const STATUSES = ["pending", "confirmed", "waitlist", "cancelled", "completed"] as const;
export type RegistrationStatus = (typeof STATUSES)[number];

export async function updateRegistrationStatus(
  id: string,
  status: RegistrationStatus,
): Promise<{ ok: boolean; error?: string }> {
  const me = await getSessionUser();
  if (!me || !(me.roles.includes("admin") || me.roles.includes("finance"))) {
    return { ok: false, error: "Not permitted" };
  }
  if (!STATUSES.includes(status)) return { ok: false, error: "Invalid status" };

  const supabase = await createClient();
  const { error } = await supabase.from("registrations").update({ status }).eq("id", id);
  if (error) return { ok: false, error: error.message };
  revalidatePath(`/admin/registrations/${id}`);
  revalidatePath("/admin/registrations");
  return { ok: true };
}

// ---------------------------------------------------------------------------
// Admin: edit a registration (programme, status, notes), cancel with reason,
// enrol an athlete. Admin only; the org comes from the session and every
// referenced programme / athlete is re-resolved inside that org.
// ---------------------------------------------------------------------------

async function programInOrg(programId: string, orgId: string) {
  const supabase = await createClient();
  const { data } = await supabase.from("programs").select("id").eq("id", programId).eq("org_id", orgId).maybeSingle();
  return !!data;
}

function revalidateRegistration(id: string, athleteId?: string | null) {
  revalidatePath(`/admin/registrations/${id}`);
  revalidatePath("/admin/registrations");
  if (athleteId) {
    revalidatePath(`/admin/athletes/${athleteId}`);
    revalidatePath(`/admin/athletes/${athleteId}/edit`);
  }
}

export async function updateRegistration(id: string, input: RegistrationEditInput): Promise<PeopleResult> {
  const { me, t } = await requireRole(["admin"]);
  if (!me) return { ok: false, error: t("editPeople.errors.forbidden") };
  const p = registrationEditSchema.safeParse(input);
  if (!p.success) return { ok: false, error: t.dynamic(firstIssueKey(p.error)) };

  const supabase = await createClient();
  const { data: reg } = await supabase
    .from("registrations")
    .select("id,athlete_id,program_id,status,cancelled_at")
    .eq("id", id)
    .eq("org_id", me.orgId)
    .maybeSingle();
  if (!reg) return { ok: false, error: t("editPeople.errors.notFound") };
  if (!(await programInOrg(p.data.programId, me.orgId))) return { ok: false, error: t("editPeople.errors.programNotFound") };

  if (p.data.programId !== reg.program_id) {
    const { data: dup } = await supabase
      .from("registrations")
      .select("id")
      .eq("athlete_id", reg.athlete_id)
      .eq("program_id", p.data.programId)
      .neq("id", id)
      .maybeSingle();
    if (dup) return { ok: false, error: t("editPeople.registrations.duplicate") };
  }

  const cancelled = p.data.status === "cancelled";
  const keepCancelledAt = reg.status === "cancelled" && reg.cancelled_at;
  const { error } = await supabase
    .from("registrations")
    .update({
      program_id: p.data.programId,
      status: p.data.status,
      notes: p.data.notes,
      cancellation_reason: cancelled ? p.data.cancellationReason : null,
      cancelled_at: cancelled ? (keepCancelledAt ? reg.cancelled_at : new Date().toISOString()) : null,
      cancelled_by: cancelled ? me.id : null,
    })
    .eq("id", id)
    .eq("org_id", me.orgId);
  if (error) {
    logError("updateRegistration", error);
    return { ok: false, error: t("editPeople.errors.saveFailed") };
  }
  if (p.data.programId !== reg.program_id) {
    await writeAudit(me, "registration.program.change", "registrations", id, { from: reg.program_id, to: p.data.programId });
  }
  if (cancelled && reg.status !== "cancelled") await refillAfterCancellation(me.orgId, id);
  revalidateRegistration(id, reg.athlete_id);
  return { ok: true, message: t("editPeople.saved") };
}

export async function cancelRegistration(id: string, reason: string): Promise<PeopleResult> {
  const { me, t } = await requireRole(["admin"]);
  if (!me) return { ok: false, error: t("editPeople.errors.forbidden") };
  const p = cancelSchema.safeParse({ reason });
  if (!p.success) return { ok: false, error: t.dynamic(firstIssueKey(p.error)) };
  const supabase = await createClient();
  const { data, error } = await supabase
    .from("registrations")
    .update({ status: "cancelled", cancellation_reason: p.data.reason, cancelled_at: new Date().toISOString(), cancelled_by: me.id })
    .eq("id", id)
    .eq("org_id", me.orgId)
    .select("athlete_id");
  if (error) {
    logError("cancelRegistration", error);
    return { ok: false, error: t("editPeople.errors.saveFailed") };
  }
  if (!data?.length) return { ok: false, error: t("editPeople.errors.notFound") };
  await writeAudit(me, "registration.cancel", "registrations", id);
  // A spot is free: offer it to the next person on the waiting list.
  await refillAfterCancellation(me.orgId, id);
  revalidateRegistration(id, data[0].athlete_id);
  revalidatePersonEverywhere(me.orgId);
  return { ok: true, message: t("editPeople.registrations.cancelled") };
}

/** Enrol an athlete in a programme from the admin side (no invoice is created here). */
export async function createRegistration(input: RegistrationCreateInput): Promise<PeopleResult<{ id: string }>> {
  const { me, t } = await requireRole(["admin"]);
  if (!me) return { ok: false, error: t("editPeople.errors.forbidden") };
  const p = registrationCreateSchema.safeParse(input);
  if (!p.success) return { ok: false, error: t.dynamic(firstIssueKey(p.error)) };
  if (!(await orgCanWrite(me.orgId))) return { ok: false, error: t("saasBilling.readOnlyError") };
  const supabase = await createClient();
  const { data: athlete } = await supabase.from("athletes").select("id").eq("id", p.data.athleteId).eq("org_id", me.orgId).maybeSingle();
  if (!athlete) return { ok: false, error: t("editPeople.errors.notFound") };
  if (!(await programInOrg(p.data.programId, me.orgId))) return { ok: false, error: t("editPeople.errors.programNotFound") };
  const { data: dup } = await supabase
    .from("registrations")
    .select("id")
    .eq("athlete_id", p.data.athleteId)
    .eq("program_id", p.data.programId)
    .maybeSingle();
  if (dup) return { ok: false, error: t("editPeople.registrations.duplicate") };
  const { data, error } = await supabase
    .from("registrations")
    .insert({ org_id: me.orgId, athlete_id: p.data.athleteId, program_id: p.data.programId, status: p.data.status, registered_by: me.id })
    .select("id")
    .single();
  if (error || !data) {
    logError("createRegistration", error);
    return { ok: false, error: t("editPeople.errors.saveFailed") };
  }
  revalidateRegistration(data.id, p.data.athleteId);
  revalidatePersonEverywhere(me.orgId);
  return { ok: true, message: t("editPeople.registrations.enrolled"), data: { id: data.id } };
}
