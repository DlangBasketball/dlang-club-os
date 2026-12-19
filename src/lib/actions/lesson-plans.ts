"use server";

import { assertFeature } from "@/lib/upgrades/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { requireRole, writeAudit, type ActionResult } from "@/lib/people/server";
import { sniffImageType } from "@/lib/people/validation";
import { staffDb } from "@/lib/staff/db";
import {
  LESSON_PLAN_BUCKET,
  LESSON_PLAN_MAX_BYTES,
  LESSON_PLAN_TYPES,
  lessonPlanSchema,
  staffErrorKey,
  uuid,
  type LessonPlanInput,
} from "@/lib/staff/validation";
import { logError } from "@/lib/log";

/**
 * Lesson plans per programme session / team event. Written by the session's
 * coach (or a coach of the event's team) and admins; RLS (lesson_plans_*) and
 * public.can_plan_lesson enforce the same rule. Attachments live in the
 * private "lesson-plans" bucket at <org_id>/<plan_id>/<random>.<ext>.
 * Audit: the table trigger records each change; writeAudit adds the intent.
 */

function revalidatePlan(kind: "session" | "event", itemId: string) {
  revalidatePath(`/coach/lesson-plans/${kind}/${itemId}`);
  revalidatePath(`/admin/lesson-plans/${kind}/${itemId}`);
  revalidatePath("/admin/lesson-plans");
  revalidatePath("/coach", "layout");
  revalidatePath("/parent/schedule");
  revalidatePath("/parent/calendar");
}

export async function saveLessonPlan(input: LessonPlanInput): Promise<ActionResult<{ id: string }>> {
  await assertFeature("lesson_plans");
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me) return { ok: false, error: t("staff.errors.forbidden") };
  const p = lessonPlanSchema.safeParse(input);
  if (!p.success) return { ok: false, error: t("staff.errors.invalid") };
  const db = await staffDb();
  const { kind, itemId } = p.data;
  const { data: can } = await db.rpc("can_plan_lesson", { p_session: kind === "session" ? itemId : null, p_event: kind === "event" ? itemId : null });
  if (can !== true) return { ok: false, error: t("staff.errors.forbidden") };

  const col = kind === "session" ? "program_session_id" : "event_id";
  const { data: existing } = await db.from("lesson_plans").select("id,shared_with_parents,shared_at").eq("org_id", me.orgId).eq(col, itemId).maybeSingle();
  const { data: coach } = await db.from("coaches").select("id").eq("org_id", me.orgId).eq("profile_id", me.id).limit(1).maybeSingle();
  const fields = {
    title: p.data.title,
    objectives: p.data.objectives,
    drills: p.data.drills,
    notes: p.data.notes,
    shared_with_parents: p.data.sharedWithParents,
    shared_at: p.data.sharedWithParents ? (existing?.shared_with_parents ? existing.shared_at : new Date().toISOString()) : null,
  };
  const res = existing
    ? await db.from("lesson_plans").update(fields).eq("id", existing.id).eq("org_id", me.orgId).select("id").maybeSingle()
    : await db.from("lesson_plans").insert({
        ...fields,
        org_id: me.orgId,
        [col]: itemId,
        coach_id: coach?.id ?? null,
        author_id: me.id,
      }).select("id").single();
  if (res.error || !res.data) {
    logError("lessonPlans.save", res.error);
    return { ok: false, error: t.dynamic(staffErrorKey(res.error?.message ?? "NOT_AUTHORIZED")) };
  }
  await writeAudit(me, existing ? "lesson_plan.update" : "lesson_plan.create", "lesson_plans", res.data.id, {
    kind, shared: p.data.sharedWithParents, drills: p.data.drills.length,
  });
  revalidatePlan(kind, itemId);
  return { ok: true, message: t("staff.messages.planSaved"), data: { id: res.data.id } };
}

async function loadPlan(planId: string, orgId: string) {
  const db = await staffDb();
  const { data } = await db.from("lesson_plans").select("id,org_id,program_session_id,event_id,attachment_path").eq("id", planId).eq("org_id", orgId).maybeSingle();
  return data;
}

export async function deleteLessonPlan(planId: string): Promise<ActionResult> {
  await assertFeature("lesson_plans");
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me) return { ok: false, error: t("staff.errors.forbidden") };
  if (!uuid.safeParse(planId).success) return { ok: false, error: t("staff.errors.notFound") };
  const plan = await loadPlan(planId, me.orgId);
  if (!plan) return { ok: false, error: t("staff.errors.notFound") };
  const db = await staffDb();
  const { data, error } = await db.from("lesson_plans").delete().eq("id", planId).eq("org_id", me.orgId).select("id");
  if (error || !data?.length) return { ok: false, error: t("staff.errors.forbidden") };
  if (plan.attachment_path) await db.storage.from(LESSON_PLAN_BUCKET).remove([plan.attachment_path]);
  await writeAudit(me, "lesson_plan.delete", "lesson_plans", planId);
  revalidatePlan(plan.program_session_id ? "session" : "event", (plan.program_session_id ?? plan.event_id) as string);
  return { ok: true, message: t("staff.messages.planDeleted") };
}

function sniffType(bytes: Uint8Array): string | null {
  if (bytes.length >= 5 && bytes[0] === 0x25 && bytes[1] === 0x50 && bytes[2] === 0x44 && bytes[3] === 0x46 && bytes[4] === 0x2d) return "application/pdf";
  return sniffImageType(bytes);
}

export async function uploadLessonPlanAttachment(formData: FormData): Promise<ActionResult> {
  await assertFeature("lesson_plans");
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me) return { ok: false, error: t("staff.errors.forbidden") };
  const planId = String(formData.get("planId") ?? "");
  if (!uuid.safeParse(planId).success) return { ok: false, error: t("staff.errors.notFound") };
  const file = formData.get("file");
  if (!(file instanceof File) || file.size === 0) return { ok: false, error: t("staff.errors.invalid") };
  if (file.size > LESSON_PLAN_MAX_BYTES) return { ok: false, error: t("staff.errors.fileTooLarge") };
  const bytes = new Uint8Array(await file.arrayBuffer());
  const type = sniffType(bytes);
  if (!type || !LESSON_PLAN_TYPES[type]) return { ok: false, error: t("staff.errors.fileType") };

  const plan = await loadPlan(planId, me.orgId);
  if (!plan) return { ok: false, error: t("staff.errors.notFound") };
  const db = await staffDb();
  const path = `${me.orgId}/${plan.id}/${crypto.randomUUID()}.${LESSON_PLAN_TYPES[type]}`;
  const up = await db.storage.from(LESSON_PLAN_BUCKET).upload(path, bytes, { contentType: type, upsert: false });
  if (up.error) {
    logError("lessonPlans.upload", up.error);
    return { ok: false, error: t("staff.errors.uploadFailed") };
  }
  const name = file.name.replace(/[^\p{L}\p{N} ._-]/gu, "").slice(0, 200) || `attachment.${LESSON_PLAN_TYPES[type]}`;
  const { data, error } = await db.from("lesson_plans").update({ attachment_path: path, attachment_name: name }).eq("id", plan.id).eq("org_id", me.orgId).select("id");
  if (error || !data?.length) {
    await db.storage.from(LESSON_PLAN_BUCKET).remove([path]);
    return { ok: false, error: t("staff.errors.forbidden") };
  }
  if (plan.attachment_path) await db.storage.from(LESSON_PLAN_BUCKET).remove([plan.attachment_path]);
  await writeAudit(me, "lesson_plan.attachment.upload", "lesson_plans", plan.id, { type });
  revalidatePlan(plan.program_session_id ? "session" : "event", (plan.program_session_id ?? plan.event_id) as string);
  return { ok: true, message: t("staff.messages.attachmentUploaded") };
}

export async function removeLessonPlanAttachment(planId: string): Promise<ActionResult> {
  await assertFeature("lesson_plans");
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me) return { ok: false, error: t("staff.errors.forbidden") };
  if (!uuid.safeParse(planId).success) return { ok: false, error: t("staff.errors.notFound") };
  const plan = await loadPlan(planId, me.orgId);
  if (!plan) return { ok: false, error: t("staff.errors.notFound") };
  const db = await staffDb();
  const { data, error } = await db.from("lesson_plans").update({ attachment_path: null, attachment_name: null }).eq("id", plan.id).eq("org_id", me.orgId).select("id");
  if (error || !data?.length) return { ok: false, error: t("staff.errors.forbidden") };
  if (plan.attachment_path) await db.storage.from(LESSON_PLAN_BUCKET).remove([plan.attachment_path]);
  await writeAudit(me, "lesson_plan.attachment.remove", "lesson_plans", plan.id);
  revalidatePlan(plan.program_session_id ? "session" : "event", (plan.program_session_id ?? plan.event_id) as string);
  return { ok: true, message: t("staff.messages.attachmentRemoved") };
}

const copySchema = z.object({
  eventId: z.string().uuid(),
  /** series: rest of the weekly series; team: the team's next 8 weeks; event: one chosen session (another date or team). */
  scope: z.enum(["series", "team", "event"]),
  targetEventId: z.string().uuid().optional(),
  overwrite: z.boolean().default(false),
});

/**
 * Copy a training plan to later trainings: the rest of its weekly series, or
 * the team's upcoming trainings (next 8 weeks). Plans already written for a
 * target are kept unless `overwrite`. Attachments are not copied. Every
 * target goes through can_plan_lesson (coach of the team or admin).
 */
export async function copyLessonPlan(input: z.input<typeof copySchema>): Promise<ActionResult<{ copied: number; kept: number }>> {
  await assertFeature("lesson_plans");
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me) return { ok: false, error: t("staff.errors.forbidden") };
  const p = copySchema.safeParse(input);
  if (!p.success) return { ok: false, error: t("staff.errors.invalid") };
  const db = await staffDb();
  const { data: can } = await db.rpc("can_plan_lesson", { p_session: null, p_event: p.data.eventId });
  if (can !== true) return { ok: false, error: t("staff.errors.forbidden") };
  const [{ data: src }, { data: ev }] = await Promise.all([
    db.from("lesson_plans").select("title,objectives,drills,notes,shared_with_parents").eq("org_id", me.orgId).eq("event_id", p.data.eventId).maybeSingle(),
    db.from("events").select("id,team_id,series_id,type,starts_at").eq("org_id", me.orgId).eq("id", p.data.eventId).maybeSingle(),
  ]);
  if (!src || !ev) return { ok: false, error: t("lessonPlanCopy.errors.saveFirst") };

  let q = db.from("events").select("id").eq("org_id", me.orgId).neq("status", "cancelled").gt("starts_at", ev.starts_at).order("starts_at").limit(60);
  if (p.data.scope === "event") {
    if (!p.data.targetEventId || p.data.targetEventId === p.data.eventId) return { ok: false, error: t("staff.errors.invalid") };
    q = db.from("events").select("id").eq("org_id", me.orgId).eq("id", p.data.targetEventId).limit(1);
  } else if (p.data.scope === "series") {
    if (!ev.series_id) return { ok: false, error: t("lessonPlanCopy.errors.noSeries") };
    q = q.eq("series_id", ev.series_id);
  } else {
    if (!ev.team_id) return { ok: false, error: t("lessonPlanCopy.errors.noTeam") };
    const horizon = new Date(Math.max(Date.now(), Date.parse(ev.starts_at)) + 56 * 864e5).toISOString();
    q = q.eq("team_id", ev.team_id).eq("type", ev.type).lte("starts_at", horizon);
  }
  const { data: targets, error: tErr } = await q;
  if (tErr) { logError("lessonPlans.copy.targets", tErr); return { ok: false, error: t("staff.errors.invalid") }; }
  const ids = (targets ?? []).map((r: { id: string }) => r.id);
  if (!ids.length) return { ok: true, message: t("lessonPlanCopy.nothing"), data: { copied: 0, kept: 0 } };

  const { data: existing } = await db.from("lesson_plans").select("id,event_id").eq("org_id", me.orgId).in("event_id", ids);
  const byEvent = new Map(((existing ?? []) as { id: string; event_id: string }[]).map((r) => [r.event_id, r.id]));
  const { data: coach } = await db.from("coaches").select("id").eq("org_id", me.orgId).eq("profile_id", me.id).limit(1).maybeSingle();
  const now = new Date().toISOString();
  const fields = {
    title: src.title, objectives: src.objectives, drills: src.drills, notes: src.notes,
    shared_with_parents: src.shared_with_parents, shared_at: src.shared_with_parents ? now : null,
  };
  let copied = 0;
  let kept = 0;
  for (const id of ids) {
    const { data: ok } = await db.rpc("can_plan_lesson", { p_session: null, p_event: id });
    if (ok !== true) { kept++; continue; }
    const planId = byEvent.get(id);
    if (planId && !p.data.overwrite) { kept++; continue; }
    const res = planId
      ? await db.from("lesson_plans").update(fields).eq("id", planId).eq("org_id", me.orgId)
      : await db.from("lesson_plans").insert({ ...fields, org_id: me.orgId, event_id: id, coach_id: coach?.id ?? null, author_id: me.id });
    if (res.error) { logError("lessonPlans.copy", res.error); kept++; continue; }
    copied++;
    revalidatePath(`/coach/lesson-plans/event/${id}`);
    revalidatePath(`/admin/lesson-plans/event/${id}`);
  }
  await writeAudit(me, "lesson_plan.copy", "events", p.data.eventId, { scope: p.data.scope, copied, kept, overwrite: p.data.overwrite });
  revalidatePlan("event", p.data.eventId);
  return { ok: true, message: t("lessonPlanCopy.done", { copied, kept }), data: { copied, kept } };
}

// ---------------------------------------------------------------------------
// Templates: save a plan once, start any session's plan from it.
// ---------------------------------------------------------------------------
type Loose = {
  from: (table: string) => any;
  rpc: (fn: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }>;
};

const itemSchema = z.object({ kind: z.enum(["session", "event"]), itemId: z.string().uuid() });

async function canPlan(db: Loose, kind: "session" | "event", itemId: string): Promise<boolean> {
  const { data } = await db.rpc("can_plan_lesson", { p_session: kind === "session" ? itemId : null, p_event: kind === "event" ? itemId : null });
  return data === true;
}

/** Save the plan of this session as a reusable template for the club's coaches. */
export async function saveLessonPlanTemplate(input: { kind: "session" | "event"; itemId: string; name: string }): Promise<ActionResult<{ id: string }>> {
  await assertFeature("lesson_plans");
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me) return { ok: false, error: t("staff.errors.forbidden") };
  const p = itemSchema.extend({ name: z.string().trim().min(1).max(120) }).safeParse(input);
  if (!p.success) return { ok: false, error: t("lessonPlanCopy.templates.nameRequired") };
  const db = (await staffDb()) as unknown as Loose;
  if (!(await canPlan(db, p.data.kind, p.data.itemId))) return { ok: false, error: t("staff.errors.forbidden") };
  const col = p.data.kind === "session" ? "program_session_id" : "event_id";
  const { data: src } = await db.from("lesson_plans").select("title,objectives,drills,notes").eq("org_id", me.orgId).eq(col, p.data.itemId).maybeSingle();
  if (!src) return { ok: false, error: t("lessonPlanCopy.errors.saveFirst") };
  const { data, error } = await db.from("lesson_plan_templates").insert({
    org_id: me.orgId, name: p.data.name, title: src.title, objectives: src.objectives, drills: src.drills ?? [], notes: src.notes, created_by: me.id,
  }).select("id").single();
  if (error || !data) { logError("lessonPlans.template.save", error); return { ok: false, error: t("staff.errors.invalid") }; }
  await writeAudit(me, "lesson_plan.template.save", "lesson_plan_templates", data.id);
  revalidatePlan(p.data.kind, p.data.itemId);
  return { ok: true, message: t("lessonPlanCopy.templates.saved"), data: { id: data.id } };
}

/** Fill this session's plan from a template (an existing plan is replaced only with `overwrite`). */
export async function applyLessonPlanTemplate(input: { kind: "session" | "event"; itemId: string; templateId: string; overwrite?: boolean }): Promise<ActionResult> {
  await assertFeature("lesson_plans");
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me) return { ok: false, error: t("staff.errors.forbidden") };
  const p = itemSchema.extend({ templateId: z.string().uuid(), overwrite: z.boolean().optional() }).safeParse(input);
  if (!p.success) return { ok: false, error: t("staff.errors.invalid") };
  const db = (await staffDb()) as unknown as Loose;
  if (!(await canPlan(db, p.data.kind, p.data.itemId))) return { ok: false, error: t("staff.errors.forbidden") };
  const { data: tpl } = await db.from("lesson_plan_templates").select("title,objectives,drills,notes").eq("org_id", me.orgId).eq("id", p.data.templateId).maybeSingle();
  if (!tpl) return { ok: false, error: t("staff.errors.invalid") };
  const col = p.data.kind === "session" ? "program_session_id" : "event_id";
  const { data: existing } = await db.from("lesson_plans").select("id").eq("org_id", me.orgId).eq(col, p.data.itemId).maybeSingle();
  if (existing && !p.data.overwrite) return { ok: false, error: t("lessonPlanCopy.templates.exists") };
  const fields = { title: tpl.title, objectives: tpl.objectives, drills: tpl.drills ?? [], notes: tpl.notes };
  const { data: coach } = await db.from("coaches").select("id").eq("org_id", me.orgId).eq("profile_id", me.id).limit(1).maybeSingle();
  const res = existing
    ? await db.from("lesson_plans").update(fields).eq("id", existing.id).eq("org_id", me.orgId)
    : await db.from("lesson_plans").insert({ ...fields, org_id: me.orgId, [col]: p.data.itemId, coach_id: coach?.id ?? null, author_id: me.id, shared_with_parents: false });
  if (res.error) { logError("lessonPlans.template.apply", res.error); return { ok: false, error: t("staff.errors.invalid") }; }
  await writeAudit(me, "lesson_plan.template.apply", "lesson_plan_templates", p.data.templateId, { kind: p.data.kind, item: p.data.itemId });
  revalidatePlan(p.data.kind, p.data.itemId);
  return { ok: true, message: t("lessonPlanCopy.templates.applied") };
}

export async function deleteLessonPlanTemplate(templateId: string): Promise<ActionResult> {
  const { me, t } = await requireRole(["admin", "coach"]);
  if (!me || !uuid.safeParse(templateId).success) return { ok: false, error: t("staff.errors.forbidden") };
  const db = (await staffDb()) as unknown as Loose;
  const { data, error } = await db.from("lesson_plan_templates").delete().eq("org_id", me.orgId).eq("id", templateId).select("id");
  if (error || !data?.length) return { ok: false, error: t("staff.errors.forbidden") };
  await writeAudit(me, "lesson_plan.template.delete", "lesson_plan_templates", templateId);
  revalidatePath("/coach", "layout");
  revalidatePath("/admin/lesson-plans", "layout");
  return { ok: true, message: t("lessonPlanCopy.templates.deleted") };
}
