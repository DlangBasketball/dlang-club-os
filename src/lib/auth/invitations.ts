"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { getSessionUser } from "@/lib/auth/get-user";
import { ROLE_HOME, type AppRole } from "@/lib/auth/roles";
import type { FamilyClient } from "@/lib/family/db";
import { getTranslations } from "@/lib/i18n/server";
import { logError } from "@/lib/log";
import { dispatchNotification } from "@/lib/notifications/dispatch";
import { getOrgEmailContext } from "@/lib/email/org-context";
import { emailTranslator } from "@/lib/email/templates";
import { hashConsentToken, newConsentToken } from "@/lib/public-entry/token";
import { revalidatePersonEverywhere } from "@/lib/people/revalidate";
import { isStaffInviteToken } from "./invite-status";
import { INVITE_PATH_PREFIX } from "./auth-paths";
import { allowAuthAttempt } from "./throttle";
import { sendAuthLinkEmail } from "./auth-links";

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
 * AUTH-19 / N11: errors carry a stable code and a translated message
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
  | "TOO_SOON"
  | "INVALID_EMAIL"
  | "GENERIC";

/**
 * `link`: the invite link, for the admin to copy and send another way (chat,
 * text message). Safe to show to the club's admin: it only opens the invite
 * page; accepting needs the invitee's own account (same e-mail).
 */
export type ActionResult =
  | { ok: true; link?: string }
  | { ok: false; error: string; code: InviteErrorCode; link?: string };

async function fail(code: InviteErrorCode, raw?: unknown, link?: string): Promise<{ ok: false; error: string; code: InviteErrorCode; link?: string }> {
  if (raw) logError(`invitations.${code}`, raw);
  const t = await getTranslations();
  return { ok: false, code, error: t.dynamic(`adminInvitations.errors.${code}`, undefined, t("adminInvitations.errors.GENERIC")), ...(link ? { link } : {}) };
}

const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

/**
 * Admin invites a user. Flow (N11):
 *  1) Record the invitation with the SHA-256 of a fresh link token (RLS:
 *     admins of the club only). Expires after 7 days.
 *  2) E-mail the link /auth/invite/<token> in the club's branded e-mail.
 *  3) The invitee opens it, signs in (link, password, Google / Apple) with
 *     the invited address and accepts: staff_invite_accept() grants the
 *     role stored on the row, never one from the URL. Idempotent.
 * When the e-mail fails the row stays ("Send failed" in the list) and the
 * admin gets the link to copy, or can press Resend later.
 */
export async function inviteUser(input: InviteInput): Promise<ActionResult> {
  const me = await getSessionUser();
  if (!me || !me.orgId || !me.roles.includes("admin")) return fail("NOT_ADMIN");
  const orgId = me.orgId;
  const email = (input.email ?? "").trim().toLowerCase();
  if (!EMAIL_RE.test(email) || email.length > 254) return fail("INVALID_EMAIL");
  if (!["admin", "finance", "coach", "parent", "player"].includes(input.role)) return fail("GENERIC");

  // Linked records must belong to the inviting club: never trust ids from the
  // client (the DB trigger trg_invitations_same_org enforces the same rule).
  const admin = createAdminClient();
  if (input.familyId) {
    const { data: fam } = await admin.from("families").select("id").eq("id", input.familyId).eq("org_id", orgId).maybeSingle();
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
    const { data: coach } = await admin.from("coaches").select("id").eq("id", input.coachId).eq("org_id", orgId).maybeSingle();
    if (!coach) return fail("COACH_NOT_FOUND");
  }

  const { token, hash } = newConsentToken();
  const supabase = await createClient();
  const { data: created, error: insertError } = await supabase
    .from("invitations")
    .insert({
      org_id: orgId,
      email,
      role: input.role,
      family_id: input.familyId ?? null,
      coach_id: input.role === "coach" ? input.coachId ?? null : null,
      relation: input.relation ?? null,
      athlete_id: input.role === "player" ? input.athleteId ?? null : null,
      invited_by: me.id,
      token_hash: hash,
      send_count: 1,
      last_sent_at: new Date().toISOString(),
    })
    .select("id,expires_at")
    .single();
  // uniq_invitations_pending: one open invitation per e-mail and club -> use "Resend".
  if (insertError) return fail(insertError.code === "23505" ? "ALREADY_PENDING" : "GENERIC", insertError);

  const res = await deliver(orgId, created.id, { email, role: input.role, isTest: false, expiresAt: created.expires_at, token, inviterId: me.id });
  revalidatePath("/admin/invitations");
  return res;
}

/** "Send a test invite to myself": proves the e-mail arrives and the link opens. Grants nothing. */
export async function sendTestInvite(): Promise<ActionResult> {
  const me = await getSessionUser();
  if (!me || !me.orgId || !me.roles.includes("admin") || !me.email) return fail("NOT_ADMIN");
  if (!(await allowAuthAttempt("invite", `test:${me.id}`))) return fail("TOO_SOON");
  const supabase = await createClient();
  // One open test invite per admin: older ones are revoked.
  await supabase
    .from("invitations")
    .update({ status: "revoked" })
    .eq("org_id", me.orgId)
    .eq("email", me.email)
    .eq("is_test", true)
    .eq("status", "pending");
  const { token, hash } = newConsentToken();
  const { data: created, error } = await supabase
    .from("invitations")
    .insert({
      org_id: me.orgId,
      email: me.email,
      role: "coach",
      invited_by: me.id,
      token_hash: hash,
      is_test: true,
      send_count: 1,
      last_sent_at: new Date().toISOString(),
    })
    .select("id,expires_at")
    .single();
  if (error) return fail("GENERIC", error);
  const res = await deliver(me.orgId, created.id, { email: me.email, role: "coach", isTest: true, expiresAt: created.expires_at, token, inviterId: me.id });
  revalidatePath("/admin/invitations");
  return res;
}

/** E-mail the invite link; record the outcome on the row. */
async function deliver(
  orgId: string,
  id: string,
  inv: { email: string; role: AppRole; isTest: boolean; expiresAt: string; token: string; inviterId: string },
): Promise<ActionResult> {
  const admin = createAdminClient();
  const link = `${INVITE_PATH_PREFIX}${inv.token}`;
  let emailed = false;
  try {
    const { data: inviter } = await admin.from("profiles").select("full_name").eq("id", inv.inviterId).maybeSingle();
    const res = await dispatchNotification({
      orgId,
      type: "staff_invitation",
      recipientProfileId: null,
      toEmail: inv.email,
      vars: {
        role: inv.role,
        is_test: inv.isTest,
        booker_name: (inviter as { full_name: string | null } | null)?.full_name ?? "",
        expires_at: inv.expiresAt,
        portal_path: link,
      },
    });
    emailed = res.emailOk;
  } catch (e) {
    logError("invitations.deliver", e);
  }
  await admin
    .from("invitations")
    .update({ send_status: emailed ? "sent" : "failed" })
    .eq("id", id)
    .eq("org_id", orgId);
  const { link: abs } = await absoluteLink(orgId, link);
  if (!emailed) return fail("SEND_FAILED", undefined, abs);
  return { ok: true, link: abs };
}

async function absoluteLink(orgId: string, path: string): Promise<{ link: string }> {
  const ctx = await getOrgEmailContext(orgId);
  return { link: ctx.link(path) };
}

/**
 * Admin re-sends an open or expired invitation: a NEW token (the old link
 * stops working at once), a fresh 7 days, then the e-mail again.
 */
export async function resendInvitation(id: string): Promise<ActionResult> {
  const me = await getSessionUser();
  if (!me || !me.orgId || !me.roles.includes("admin")) return fail("NOT_ADMIN");
  if (!/^[0-9a-f-]{36}$/i.test(id)) return fail("NOT_FOUND");
  const { token, hash } = newConsentToken();
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("staff_invite_renew", { p_id: id, p_token_hash: hash });
  if (error) {
    if (/TOO_SOON/.test(error.message)) return fail("TOO_SOON");
    if (/NOT_FOUND|NOT_ADMIN/.test(error.message)) return fail("NOT_FOUND");
    if (error.code === "23505") return fail("ALREADY_PENDING");
    return fail("GENERIC", error);
  }
  const row = (data ?? {}) as { email?: string; role?: AppRole; is_test?: boolean };
  const { data: fresh } = await supabase.from("invitations").select("expires_at").eq("id", id).maybeSingle();
  const res = await deliver(me.orgId, id, {
    email: row.email ?? "",
    role: row.role ?? "coach",
    isTest: Boolean(row.is_test),
    expiresAt: (fresh as { expires_at?: string } | null)?.expires_at ?? new Date().toISOString(),
    token,
    inviterId: me.id,
  });
  revalidatePath("/admin/invitations");
  return res;
}

/** Admin revokes a still-open invitation. */
export async function revokeInvitation(id: string): Promise<ActionResult> {
  const me = await getSessionUser();
  if (!me || !me.orgId || !me.roles.includes("admin")) return fail("NOT_ADMIN");
  if (!/^[0-9a-f-]{36}$/i.test(id)) return fail("NOT_FOUND");
  const supabase = await createClient();
  const { data, error } = await supabase
    .from("invitations")
    .update({ status: "revoked" })
    .eq("id", id)
    .eq("org_id", me.orgId)
    .eq("status", "pending")
    .select("id");
  if (error) return fail("GENERIC", error);
  if (!data || data.length === 0) return fail("NOT_FOUND");
  revalidatePath("/admin/invitations");
  return { ok: true };
}

// ---------------------------------------------------------------------------
// Invitee side (/auth/invite/[token])
// ---------------------------------------------------------------------------

export type AcceptResult =
  | { ok: true; next: string; test: boolean; already: boolean }
  | { ok: false; error: string; code: string };

const ACCEPT_CODES = ["NOT_AUTHENTICATED", "NOT_FOUND", "ALREADY_USED", "REVOKED", "EXPIRED", "WRONG_ACCOUNT", "ACCEPT_FAILED"] as const;

/** The signed-in owner of the invited address accepts (role, club, links come from the row). */
export async function acceptStaffInvite(token: string): Promise<AcceptResult> {
  const t = await getTranslations();
  const no = (code: string): AcceptResult => ({ ok: false, code, error: t.dynamic(`authInvite.errors.${code}`, undefined, t("authInvite.errors.ACCEPT_FAILED")) });
  if (!isStaffInviteToken(token)) return no("NOT_FOUND");
  const me = await getSessionUser();
  if (!me) return no("NOT_AUTHENTICATED");
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("staff_invite_accept", { p_token_hash: hashConsentToken(token) });
  if (error) {
    const code = ACCEPT_CODES.find((c) => new RegExp(`\\b${c}\\b`).test(error.message));
    if (!code) logError("invitations.accept", error);
    return no(code ?? "ACCEPT_FAILED");
  }
  const r = (data ?? {}) as { org_id?: string; role?: AppRole; is_test?: boolean; already?: boolean };
  if (r.is_test) return { ok: true, next: "", test: true, already: Boolean(r.already) };
  // The invite's club becomes the current one (one login, several clubs).
  if (r.org_id && r.org_id !== me.orgId) {
    const { error: sw } = await (supabase as unknown as FamilyClient).rpc("switch_current_org", { p_org: r.org_id });
    if (sw) logError("invitations.accept.switch", sw);
  }
  revalidatePersonEverywhere(r.org_id ?? null);
  try {
    revalidatePath("/", "layout");
  } catch {
    /* no request context */
  }
  // Parents finish onboarding first; everyone else lands on their role's home
  // (the area layout applies the MFA gate for staff).
  const next = r.role === "parent" ? "/onboarding" : ROLE_HOME[r.role ?? "parent"] ?? "/";
  return { ok: true, next, test: false, already: Boolean(r.already) };
}

/** Not signed in yet: a sign-in link to the invited address (never shown), back to this invite. */
export async function sendInviteSignInLink(token: string): Promise<{ ok: true; message: string } | { ok: false; error: string }> {
  const t = await getTranslations();
  const generic = { ok: true as const, message: t("authInvite.linkSent") };
  if (!isStaffInviteToken(token)) return generic;
  const hash = hashConsentToken(token);
  if (!(await allowAuthAttempt("linkEmail", `invite:${hash}`))) return { ok: false, error: t("auth.errorRateLimited") };
  const admin = createAdminClient();
  const { data } = await admin
    .from("invitations")
    .select("email,status,expires_at")
    .eq("token_hash", hash)
    .maybeSingle();
  const inv = data as { email: string; status: string; expires_at: string } | null;
  if (!inv || inv.status !== "pending" || new Date(inv.expires_at).getTime() <= Date.now()) return generic;
  await sendAuthLinkEmail({ email: inv.email, kind: "signin", next: `${INVITE_PATH_PREFIX}${token}`, createUser: true });
  return generic;
}

/** Expired / revoked link: "Ask for a new invite". The inviter gets an in-app notice (once a day). */
export async function requestNewInvite(token: string): Promise<{ ok: true; message: string } | { ok: false; error: string }> {
  const t = await getTranslations();
  const done = { ok: true as const, message: t("authInvite.renewalAsked") };
  if (!isStaffInviteToken(token)) return done;
  const hash = hashConsentToken(token);
  if (!(await allowAuthAttempt("invite", `renew:${hash}`))) return { ok: false, error: t("auth.errorRateLimited") };
  const admin = createAdminClient();
  const { data, error } = await admin.rpc("staff_invite_request_renewal", { p_token_hash: hash });
  if (error) {
    logError("invitations.renewal", error);
    return done;
  }
  const r = (data ?? {}) as { notify?: boolean; org_id?: string; invited_by?: string | null; role?: string };
  if (r.notify && r.org_id && r.invited_by) {
    try {
      const { data: p } = await admin.from("profiles").select("locale,locale_set_at").eq("id", r.invited_by).maybeSingle();
      const prof = p as { locale: string | null; locale_set_at: string | null } | null;
      const ctx = await getOrgEmailContext(r.org_id, prof?.locale_set_at ? prof.locale : null);
      const et = emailTranslator(ctx.brand);
      const role = et.dynamic(`roles.${r.role ?? "coach"}`, undefined, r.role ?? "");
      await dispatchNotification({
        orgId: r.org_id,
        type: "announcement",
        recipientProfileId: r.invited_by,
        email: false,
        vars: { title: et("authInvite.renewalNotice.title"), message: et("authInvite.renewalNotice.body", { role }) },
      });
    } catch (e) {
      logError("invitations.renewal.notify", e);
    }
  }
  return done;
}
