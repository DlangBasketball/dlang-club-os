import { asBillingClient } from "@/lib/people/billing-athletes";
import { createClient } from "@/lib/supabase/server";
import { auditSensitiveRead } from "@/lib/audit/sensitive-read";
import { licenceFromRow, type Licence } from "@/lib/people/licence";
import { sponsorshipFromRow, type Sponsorship } from "@/lib/people/sponsorship";

export type Result<T> = { data: T; error: null } | { data: null; error: string };
const ok = <T>(data: T): Result<T> => ({ data, error: null });
const fail = (error: string): Result<never> => ({ data: null, error });

const uniq = (ids: (string | null | undefined)[]) =>
  Array.from(new Set(ids.filter((x): x is string => Boolean(x))));

export type AthleteCore = {
  id: string;
  familyId: string;
  familyName: string | null;
  firstName: string;
  lastName: string;
  /** Null for a finance-only caller (billing columns only). */
  dob: string | null;
  gender: string | null;
  nationality: string | null;
  school: string | null;
  jerseySize: string | null;
  dominantHand: string | null;
  positionPref: string | null;
  status: string;
  notes: string | null;
  photoPath: string | null;
  orgId: string;
  licence: Licence;
  sponsorship: Sponsorship;
};

export type Medical = {
  allergies: string | null;
  conditions: string | null;
  medications: string | null;
  insurance: string | null;
  emergencyContactName: string | null;
  emergencyContactPhone: string | null;
  notes: string | null;
} | null;

/** Subset visible to coaches via the SECURITY DEFINER athlete_safety() RPC. */
export type SafetyInfo = {
  allergies: string | null;
  conditions: string | null;
  emergencyContactName: string | null;
  emergencyContactPhone: string | null;
} | null;

export type TimelineEvent = {
  id: string;
  kind: "registration" | "attendance" | "consent";
  label: string;
  sublabel: string | null;
  at: string;
  tone: "maroon" | "success" | "warning" | "neutral";
};

export type AthleteProgram = { id: string; name: string; status: string };

export type AthleteDetail = {
  athlete: AthleteCore;
  medical: Medical; // full record (admin/guardian only; null otherwise)
  safety: SafetyInfo; // coach-safe subset (always access-checked)
  programs: AthleteProgram[];
  timeline: TimelineEvent[];
};

export async function getAthleteDetail(id: string): Promise<Result<AthleteDetail | null>> {
  const supabase = await createClient();

  const { data: full, error } = await supabase
    .from("athletes")
    .select(
      "id,org_id,family_id,first_name,last_name,dob,gender,nationality,school,jersey_size,dominant_hand,position_pref,status,notes,photo_path,licence_number,licence_category,licence_federation,licence_issued_on,licence_fee,sponsorship_kind,sponsorship_percent,sponsorship_scope,sponsor_name,sponsorship_reason,sponsorship_from,sponsorship_until,sponsored_at",
    )
    .eq("id", id)
    .maybeSingle();
  if (error) return fail(error.message);
  type Row = Omit<NonNullable<typeof full>, "dob"> & { dob: string | null };
  let a: Row | null = full;
  if (!a) {
    // Finance (20250420106300): billing columns only, through billing_athletes —
    // no DOB, sex, sports / profile fields, school, notes, photo or licence identity.
    const { data: b } = await asBillingClient(supabase)
      .from("billing_athletes")
      .select("id,org_id,family_id,first_name,last_name,status,licence_fee,sponsorship_kind,sponsorship_percent,sponsorship_scope,sponsor_name,sponsorship_reason,sponsorship_from,sponsorship_until,sponsored_at")
      .eq("id", id)
      .maybeSingle();
    if (!b) return ok(null);
    a = {
      ...b, dob: null, gender: null, nationality: null, school: null, jersey_size: null, dominant_hand: null, position_pref: null,
      notes: null, photo_path: null, licence_number: null, licence_category: null, licence_federation: null, licence_issued_on: null,
    } as unknown as Row;
  }
  if (!a) return ok(null);

  const [familyRes, medicalRes, safetyRes, regsRes, marksRes, consentsRes] =
    await Promise.all([
      supabase.from("families").select("name").eq("id", a.family_id).maybeSingle(),
      supabase
        .from("athlete_medical")
        .select(
          "allergies,conditions,medications,insurance,emergency_contact_name,emergency_contact_phone,notes",
        )
        .eq("athlete_id", id)
        .maybeSingle(),
      supabase.rpc("athlete_safety", { p_athlete: id }),
      supabase.from("registrations").select("id,status,created_at,program_id").eq("athlete_id", id).order("created_at", { ascending: false }),
      supabase.from("attendance_marks").select("id,status,marked_at,attendance_session_id").eq("athlete_id", id).order("marked_at", { ascending: false }),
      supabase.from("consent_acceptances").select("id,accepted_at,consent_form_id,status").eq("athlete_id", id).order("accepted_at", { ascending: false }),
    ]);

  // resolve program / session / consent names
  const programIds = uniq((regsRes.data ?? []).map((r) => r.program_id));
  const sessionIds = uniq((marksRes.data ?? []).map((m) => m.attendance_session_id));
  const consentIds = uniq((consentsRes.data ?? []).map((c) => c.consent_form_id));

  const [programs, sessions, consentForms] = await Promise.all([
    programIds.length ? supabase.from("programs").select("id,name").in("id", programIds) : Promise.resolve({ data: [] }),
    sessionIds.length ? supabase.from("attendance_sessions").select("id,program_id,session_date").in("id", sessionIds) : Promise.resolve({ data: [] }),
    consentIds.length ? supabase.from("consent_forms").select("id,title").in("id", consentIds) : Promise.resolve({ data: [] }),
  ]);
  const pName = new Map((programs.data as { id: string; name: string }[] ?? []).map((p) => [p.id, p.name]));
  const sProgram = new Map((sessions.data as { id: string; program_id: string | null }[] ?? []).map((s) => [s.id, s.program_id]));
  const cTitle = new Map((consentForms.data as { id: string; title: string }[] ?? []).map((c) => [c.id, c.title]));

  const attTone: Record<string, TimelineEvent["tone"]> = {
    present: "success",
    late: "warning",
    absent: "neutral",
    excused: "neutral",
  };

  const timeline: TimelineEvent[] = [
    ...(regsRes.data ?? []).map((r) => ({
      id: `reg-${r.id}`,
      kind: "registration" as const,
      label: `Registered for ${pName.get(r.program_id) ?? "a program"}`,
      sublabel: r.status,
      at: r.created_at,
      tone: "maroon" as const,
    })),
    ...(marksRes.data ?? []).map((m) => {
      const pid = sProgram.get(m.attendance_session_id);
      return {
        id: `att-${m.id}`,
        kind: "attendance" as const,
        label: `Marked ${m.status}`,
        sublabel: pid ? pName.get(pid) ?? null : null,
        at: m.marked_at,
        tone: attTone[m.status] ?? "neutral",
      };
    }),
    ...(consentsRes.data ?? []).map((c) => ({
      id: `con-${c.id}`,
      kind: "consent" as const,
      label: `${c.status === "accepted" ? "Accepted" : c.status} ${cTitle.get(c.consent_form_id) ?? "consent"}`,
      sublabel: null,
      at: c.accepted_at,
      tone: "neutral" as const,
    })),
  ].sort((x, y) => (y.at ?? "").localeCompare(x.at ?? ""));

  const m = medicalRes.data;
  const s = safetyRes.data?.[0] ?? null;
  // OPS-25 / SEC-19: viewing a child's medical record (full) or safety summary (coach) is audit-logged; no content is copied.
  if (m || s) await auditSensitiveRead("medical.view", "athlete_medical", a.id, a.org_id, { scope: m ? "full" : "safety", view: "athlete_detail" });

  return ok({
    athlete: {
      id: a.id,
      familyId: a.family_id,
      familyName: familyRes.data?.name ?? null,
      firstName: a.first_name,
      lastName: a.last_name,
      dob: a.dob,
      gender: a.gender,
      nationality: a.nationality,
      school: a.school,
      jerseySize: a.jersey_size,
      dominantHand: a.dominant_hand,
      positionPref: a.position_pref,
      status: a.status,
      notes: a.notes,
      photoPath: a.photo_path,
      orgId: a.org_id,
      licence: licenceFromRow(a),
      sponsorship: sponsorshipFromRow(a),
    },
    medical: m
      ? {
          allergies: m.allergies,
          conditions: m.conditions,
          medications: m.medications,
          insurance: m.insurance,
          emergencyContactName: m.emergency_contact_name,
          emergencyContactPhone: m.emergency_contact_phone,
          notes: m.notes,
        }
      : null,
    safety: s
      ? {
          allergies: s.allergies,
          conditions: s.conditions,
          emergencyContactName: s.emergency_contact_name,
          emergencyContactPhone: s.emergency_contact_phone,
        }
      : null,
    programs: (regsRes.data ?? []).map((r) => ({
      id: r.id,
      name: pName.get(r.program_id) ?? "Program",
      status: r.status,
    })),
    timeline,
  });
}

/** SEC-01b: medical details a parent typed on a public form for this (existing) child, pending admin review. */
export type MedicalSubmission = {
  flagId: string;
  allergies: string | null;
  conditions: string | null;
  notes: string | null;
  emergencyContactName: string | null;
  emergencyContactPhone: string | null;
  programIds: string[];
  submissionCount: number;
  updatedAt: string;
};

/**
 * The open medical submission of an athlete (athlete_medical_submissions; RLS:
 * admin of the club only, so finance / coach / parent get null). The read is
 * audit-logged like a medical record view (no content copied).
 */
export async function getPendingMedicalSubmission(athleteId: string): Promise<MedicalSubmission | null> {
  const db = await createClient();
  const { data, error } = await db.from("athlete_medical_submissions")
    .select("flag_id,org_id,allergies,conditions,notes,emergency_contact_name,emergency_contact_phone,program_ids,submission_count,updated_at")
    .eq("athlete_id", athleteId).order("updated_at", { ascending: false }).limit(1).maybeSingle();
  if (error || !data) return null;
  await auditSensitiveRead("medical.view", "athlete_medical", athleteId, data.org_id, { scope: "submission", view: "athlete_edit" });
  return {
    flagId: data.flag_id, allergies: data.allergies, conditions: data.conditions, notes: data.notes,
    emergencyContactName: data.emergency_contact_name, emergencyContactPhone: data.emergency_contact_phone,
    programIds: data.program_ids ?? [], submissionCount: data.submission_count, updatedAt: data.updated_at,
  };
}
