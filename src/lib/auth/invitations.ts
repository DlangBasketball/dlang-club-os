"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { getSessionUser } from "@/lib/auth/get-user";
import { SITE_URL } from "@/lib/constants";
import type { AppRole } from "@/lib/auth/roles";
import type { FamilyClient } from "@/lib/family/db";
import { getTranslations } from "@/lib/i18n/server";
import { logError } from "@/lib/log";

export type InviteInput = {
  email: string;
  role: AppRole;
  familyId?: string | null;
  coachId?: string | null;
  relation?: string | null;
  /** Role 'player': the athlete this login becomes the player account of. */
  athleteId?: string | null;
};

/**
 * AUTH-19: errors carry a stable code and a translated message
 * (adminInvitations.errors.*); raw GoTrue / Postgres text is only logged.
 */
export type InviteErrorCode =
  | "NOT_ADMIN"
  | "FAMILY_NOT_FOUND"
  | "PLAYER_NOT_FOUND"
  | "PLAYER_ALREADY_LINKED"
  | "COACH_NOT_FOUND"
  | "ALREADY_PENDING"
  | "NOT_FOUND"
  | "SEND_FAILED"
  | "LINK_FAILED"
  | "GENERIC";

export type ActionResult = { ok: true } | { ok: false; error: string; code: InviteErrorCode };

async function fail(code: InviteErrorCode, raw?: unknown): Promise<{ ok: false; error: string; code: InviteErrorCode }> {
  if (raw) logError(`invitations.${code}`, raw);
  const t = await getTranslations();
  return { ok: false, code, error: t.dynamic(`adminInvitations.errors.${code}`, undefined, t("adminInvitations.errors.GENERIC")) };
}

type Admin = ReturnType<typeof createAdminClient>;
type InvitationRow = {
  id: string;
  email: string;
  role: AppRole;
  family_id: string | null;
  coach_id: string | null;
  relation: string | null;
  athlete_id: string | null;
};

/**
 * Admin invites a user. Flow:
 *  1) Record the invitation (RLS allows admins only) — this is what the
 *     handle_new_user trigger reads to auto-link the user on first sign-in.
 *  2) Send the Supabase invite email via the service role.
 * If the email already has an account, we link them directly instead.
 * If the e-mail cannot be sent (and there is no account to link), the new
 * invitation row is removed again: no orphan `pending` row (AUTH-19).
 */
export async function inviteUser(input: InviteInput): Promise<ActionResult> {
  const me = await getSessionUser();
  if (!me || !me.orgId || !me.roles.includes("admin")) return fail("NOT_ADMIN");
  const orgId = me.orgId;

  // Linked records must belong to the inviting club: never trust ids from the
  // client (the DB trigger trg_invitations_same_org enforces the same rule).
  const admin = createAdminClient();
  if (input.familyId) {
    const { data: fam } = await admin
      .from("families")
      .select("id")
      .eq("id", input.familyId)
      .eq("org_id", orgId)
      .maybeSingle();
    if (!fam) return fail("FAMILY_NOT_FOUND");
  }
  if (input.role === "player") {
    if (!input.athleteId) return fail("PLAYER_NOT_FOUND");
    const { data: ath } = await admin
      .from("athletes")
      .select("id,player_profile_id")
      .eq("id", input.athleteId)
      .eq("org_id", orgId)
      .is("archived_at", null)
      .maybeSingle();
    if (!ath) return fail("PLAYER_NOT_FOUND");
    if (ath.player_profile_id) return fail("PLAYER_ALREADY_LINKED");
  }
  if (input.coachId) {
    const { data: coach } = await admin
      .from("coaches")
      .select("id")
      .eq("id", input.coachId)
      .eq("org_id", orgId)
      .maybeSingle();
    if (!coach) return fail("COACH_NOT_FOUND");
  }

  const supabase = await createClient();
  const { data: created, error: insertError } = await supabase
    .from("invitations")
    .insert({
      org_id: orgId,
      email: input.email,
      role: input.role,
      family_id: input.familyId ?? null,
      coach_id: input.coachId ?? null,
      relation: input.relation ?? null,
      athlete_id: input.role === "player" ? input.athleteId ?? null : null,
      invited_by: me.id,
    })
    .select("id")
    .single();
  // uniq_invitations_pending: one open invitation per e-mail and club -> use "Resend".
  if (insertError) return fail(insertError.code === "23505" ? "ALREADY_PENDING" : "GENERIC", insertError);

  const sent = await deliverInvitation(admin, orgId, {
    id: created.id,
    email: input.email,
    role: input.role,
    family_id: input.familyId ?? null,
    coach_id: input.coachId ?? null,
    relation: input.relation ?? null,
    athlete_id: input.role === "player" ? input.athleteId ?? null : null,
  });
  if (!sent.ok && sent.code === "SEND_FAILED") {
    // Nothing went out and nobody can accept it: remove the row we just created.
    await admin.from("invitations").delete().eq("id", created.id).eq("org_id", orgId).eq("status", "pending");
  }
  revalidatePath("/admin/invitations");
  return sent;
}

/**
 * Sends (or re-sends) the invite e-mail for a pending invitation; when the
 * address already has an account, links it directly instead.
 */
async function deliverInvitation(admin: Admin, orgId: string, inv: InvitationRow): Promise<ActionResult> {
  const { error: inviteError } = await admin.auth.admin.inviteUserByEmail(inv.email, {
    redirectTo: `${SITE_URL}/auth/callback?next=/onboarding`,
    data: { invited_role: inv.role },
  });
  if (!inviteError) return { ok: true };

  // If the user already exists, the invite email errors. The invitation row
  // is in place; link an existing user immediately so they're ready on login.
  // listUsers() returns one page (50 accounts): on a platform with more
  // users an existing account was "not found" and the invitation failed.
  // The profile row carries the account id and e-mail.
  const existing = await findAccountByEmail(admin, inv.email);
  if (!existing) return fail("SEND_FAILED", inviteError);

  // An existing account may only be linked when it belongs to this club or
  // to no club yet. A member of another club is never given roles here:
  // roles and family links in a foreign org would be a tenant hop.
  const { data: profile } = await admin
    .from("profiles")
    .select("org_id")
    .eq("id", existing.id)
    .maybeSingle();
  // A member of another club gets a MEMBERSHIP in this club (one login,
  // several clubs). Roles and family links are created in this club only,
  // by consume_invitation(); their current club does not change.
  if (profile?.org_id && profile.org_id !== orgId) {
    const famDb = admin as unknown as FamilyClient;
    const { data: linked, error: linkErr } = await famDb.rpc("consume_invitation", { p_inv: inv.id, p_profile: existing.id });
    if (linkErr || !linked) return fail("LINK_FAILED", linkErr ?? "consume_invitation returned false");
    return { ok: true };
  }
  if (profile && !profile.org_id) {
    const { error: homeError } = await admin
      .from("profiles")
      .update({ org_id: orgId })
      .eq("id", existing.id)
      .is("org_id", null);
    if (homeError) return fail("LINK_FAILED", homeError);
  }

  if (inv.family_id) {
    const { error: famErr } = await admin.from("family_members").upsert(
      { family_id: inv.family_id, profile_id: existing.id, relation: inv.relation ?? "guardian" },
      { onConflict: "family_id,profile_id", ignoreDuplicates: true },
    );
    if (famErr) return fail("LINK_FAILED", famErr);
  }
  if (inv.role === "player" && inv.athlete_id) {
    // Player account: linked to the athlete, never a staff role.
    const famDb = admin as unknown as FamilyClient;
    const { data: linked, error: linkErr } = await (famDb.rpc as unknown as (fn: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }>)(
      "ta_link_player", { p_athlete: inv.athlete_id, p_profile: existing.id, p_org: orgId });
    if (linkErr || linked !== true) return linkErr ? fail("LINK_FAILED", linkErr) : fail("PLAYER_ALREADY_LINKED");
  }
  if (inv.role !== "parent" && inv.role !== "player") {
    // Unique (org_id, profile_id, role): re-inviting someone who already
    // holds the role is a no-op, not an error.
    const { error: roleErr } = await admin
      .from("staff_roles")
      .upsert({ org_id: orgId, profile_id: existing.id, role: inv.role }, { onConflict: "org_id,profile_id,role", ignoreDuplicates: true });
    if (roleErr) return fail("LINK_FAILED", roleErr);
  }
  if (inv.coach_id) {
    const { error: coachErr } = await admin
      .from("coaches")
      .update({ profile_id: existing.id })
      .eq("id", inv.coach_id)
      .eq("org_id", orgId);
    if (coachErr) return fail("LINK_FAILED", coachErr);
  }
  await admin
    .from("invitations")
    .update({ status: "accepted", accepted_at: new Date().toISOString(), accepted_by: existing.id })
    .eq("id", inv.id)
    .eq("org_id", orgId)
    .eq("status", "pending");
  return { ok: true };
}

/**
 * Admin re-sends a still-pending invitation (lost e-mail, SMTP fixed, or the
 * link expired). A failed resend keeps the row: it was already valid before.
 */
export async function resendInvitation(id: string): Promise<ActionResult> {
  const me = await getSessionUser();
  if (!me || !me.orgId || !me.roles.includes("admin")) return fail("NOT_ADMIN");
  if (!/^[0-9a-f-]{36}$/i.test(id)) return fail("NOT_FOUND");
  // RLS read: only this club's admins see the row.
  const supabase = await createClient();
  const { data: inv } = await supabase
    .from("invitations")
    .select("id,email,role,family_id,coach_id,relation,athlete_id,org_id,status")
    .eq("id", id)
    .maybeSingle();
  if (!inv || inv.org_id !== me.orgId || inv.status !== "pending") return fail("NOT_FOUND");
  const admin = createAdminClient();
  const res = await deliverInvitation(admin, me.orgId, inv as unknown as InvitationRow);
  if (res.ok) {
    // A fresh e-mail gets a fresh validity window.
    // Service role (the column is not client-writable), pinned to the admin's club.
    await admin
      .from("invitations")
      .update({ expires_at: new Date(Date.now() + 14 * 24 * 3600 * 1000).toISOString() } as never)
      .eq("id", id)
      .eq("org_id", me.orgId)
      .eq("status", "pending");
  }
  revalidatePath("/admin/invitations");
  return res;
}

/** Admin revokes a still-pending invitation. */
export async function revokeInvitation(id: string): Promise<ActionResult> {
  const me = await getSessionUser();
  if (!me || !me.roles.includes("admin")) return fail("NOT_ADMIN");
  const supabase = await createClient();
  const { error } = await supabase
    .from("invitations")
    .update({ status: "revoked" })
    .eq("id", id)
    .eq("status", "pending");
  if (error) return fail("GENERIC", error);
  revalidatePath("/admin/invitations");
  return { ok: true };
}

/**
 * The auth account of an e-mail address: its profile row (same id), else a
 * paged search of the auth users (an account whose profile is missing).
 */
async function findAccountByEmail(admin: Admin, email: string): Promise<{ id: string } | null> {
  const wanted = email.trim().toLowerCase();
  const { data: profs } = await admin.from("profiles").select("id,email").ilike("email", wanted.replace(/[\\%_]/g, (c) => `\\${c}`)).limit(5);
  const hit = (profs ?? []).find((p) => (p.email ?? "").toLowerCase() === wanted);
  if (hit) return { id: hit.id };
  for (let page = 1; page <= 50; page++) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 1000 });
    if (error || !data) return null;
    const u = data.users.find((x) => x.email?.toLowerCase() === wanted);
    if (u) return { id: u.id };
    if (data.users.length < 1000) return null;
  }
  return null;
}
