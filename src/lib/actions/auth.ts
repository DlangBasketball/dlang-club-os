"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { getSessionUser } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";
import { getTenant } from "@/lib/tenant/server";
import { logError } from "@/lib/log";
import { writeAudit } from "@/lib/people/server";
import { allowAuthAttempt } from "@/lib/auth/throttle";
import { sendAuthLinkEmail } from "@/lib/auth/auth-links";
import { getOrgEmailContext } from "@/lib/email/org-context";
import { brandedMessage } from "@/lib/email/templates";
import { sendEmail } from "@/lib/email/resend";
import { getStandaloneI18n } from "@/lib/i18n/messages";
import { safeRedirectPath } from "@/lib/auth/safe-next";
import { UPDATE_PASSWORD_PATH } from "@/lib/auth/auth-paths";
import { aalFromAccessToken, mfaGatePath, needsChallenge } from "@/lib/auth/mfa-gate";
import { PASSWORD_MAX, isTotpCode, passwordProblem } from "@/lib/auth/password-policy";

/*
 * Sign-in a club can trust (roadmap N10): password sign-in next to the magic
 * link, password reset, TOTP MFA (enrol, challenge, remove, admin reset) and
 * "sign out everywhere". Every message is translated and generic: nothing
 * tells a visitor whether an e-mail address has an account. Requests are
 * throttled per IP and per address / account (src/lib/auth/throttle.ts).
 */

export type AuthResult<T = undefined> = { ok: true; data: T; message?: string } | { ok: false; error: string; code?: string };

const emailSchema = z.string().trim().toLowerCase().email().max(254);

async function err(key: string, code?: string): Promise<{ ok: false; error: string; code?: string }> {
  const t = await getTranslations();
  return { ok: false, error: t.dynamic(key, undefined, t("authFlows.errors.generic")), code };
}

// ---------------------------------------------------------------------------
// Password sign-in, reset, update
// ---------------------------------------------------------------------------

/** Email + password. On success: where to go (the MFA code first when the account has a factor). */
export async function passwordSignIn(input: { email: string; password: string; redirect?: string | null }): Promise<AuthResult<{ next: string }>> {
  const email = emailSchema.safeParse(input.email);
  const password = typeof input.password === "string" ? input.password : "";
  if (!email.success || password.length === 0 || password.length > PASSWORD_MAX) return err("auth.passwordError", "INVALID");
  if (!(await allowAuthAttempt("password", email.data))) return err("auth.errorRateLimited", "RATE_LIMITED");

  const supabase = await createClient();
  const { data, error } = await supabase.auth.signInWithPassword({ email: email.data, password });
  if (error || !data.session) {
    // Wrong password, unknown address, unconfirmed account: one generic answer.
    if (error && error.status !== 400) logError("auth.password.signin", error);
    return err(error?.status === 429 ? "auth.errorRateLimited" : "auth.passwordError", "INVALID");
  }
  const dest = safeRedirectPath(input.redirect, "/");
  const hasFactor = (data.user?.factors ?? []).some((f) => f.status === "verified");
  if (needsChallenge(aalFromAccessToken(data.session.access_token), hasFactor)) {
    return { ok: true, data: { next: mfaGatePath("challenge", dest) } };
  }
  return { ok: true, data: { next: dest } };
}

/** "Forgot password": always the same answer, whether or not the address has an account. */
export async function requestPasswordReset(input: { email: string }): Promise<AuthResult> {
  const t = await getTranslations();
  const email = emailSchema.safeParse(input.email);
  if (!email.success) return err("authFlows.errors.email", "INVALID");
  if (!(await allowAuthAttempt("resetEmail", email.data))) return err("auth.errorRateLimited", "RATE_LIMITED");
  await sendAuthLinkEmail({ email: email.data, kind: "recovery", next: UPDATE_PASSWORD_PATH });
  return { ok: true, data: undefined, message: t("authFlows.forgot.sent") };
}

/** Set or change the signed-in user's password (account page, or after a reset link). */
export async function updatePassword(input: { password: string; confirm: string }): Promise<AuthResult> {
  const me = await getSessionUser();
  if (!me) return err("authFlows.errors.sessionExpired", "NOT_AUTHENTICATED");
  const problem = passwordProblem(input.password, input.confirm);
  if (problem) return err(`authFlows.password.errors.${problem}`, problem);
  if (!(await allowAuthAttempt("password", me.id))) return err("auth.errorRateLimited", "RATE_LIMITED");

  const supabase = await createClient();
  const { error } = await supabase.auth.updateUser({ password: input.password });
  if (error) {
    const code = error.code ?? "";
    if (code === "same_password") return err("authFlows.password.errors.same", code);
    if (code === "weak_password") return err("authFlows.password.errors.weak", code);
    if (code === "insufficient_aal" || code === "reauthentication_needed") return err("authFlows.password.errors.needsMfa", code);
    logError("auth.password.update", error);
    return err("authFlows.errors.generic", "GENERIC");
  }
  if (me.orgId) await writeAudit({ id: me.id, orgId: me.orgId }, "auth.password.set", "profiles", me.id);
  const t = await getTranslations();
  return { ok: true, data: undefined, message: t("authFlows.password.saved") };
}

// ---------------------------------------------------------------------------
// MFA (TOTP)
// ---------------------------------------------------------------------------

export type EnrolStart = { factorId: string; qrCode: string; secret: string };

/** Start enrolment: a fresh TOTP secret (QR + manual key). Stale unverified factors are removed first. */
export async function mfaStartEnrol(): Promise<AuthResult<EnrolStart>> {
  const me = await getSessionUser();
  if (!me) return err("authFlows.errors.sessionExpired", "NOT_AUTHENTICATED");
  const supabase = await createClient();
  const { data: list } = await supabase.auth.mfa.listFactors();
  for (const f of list?.all ?? []) {
    if (f.status !== "verified" && f.factor_type === "totp") await supabase.auth.mfa.unenroll({ factorId: f.id });
  }
  const tenant = await getTenant();
  const issuer = (tenant.appName || tenant.name).slice(0, 60);
  const { data, error } = await supabase.auth.mfa.enroll({
    factorType: "totp",
    issuer,
    friendlyName: `${issuer} ${new Date().toISOString().slice(0, 16)}`,
  });
  if (error || !data || data.type !== "totp") {
    logError("auth.mfa.enroll", error ?? "no factor");
    return err("authFlows.mfa.errors.enrolFailed", "ENROL_FAILED");
  }
  return { ok: true, data: { factorId: data.id, qrCode: data.totp.qr_code, secret: data.totp.secret } };
}

/** Confirm enrolment with the first code: the factor is verified and the session becomes AAL2. */
export async function mfaConfirmEnrol(input: { factorId: string; code: string }): Promise<AuthResult> {
  const me = await getSessionUser();
  if (!me) return err("authFlows.errors.sessionExpired", "NOT_AUTHENTICATED");
  if (!z.string().uuid().safeParse(input.factorId).success || !isTotpCode(input.code)) return err("authFlows.mfa.errors.badCode", "BAD_CODE");
  if (!(await allowAuthAttempt("mfa", me.id))) return err("auth.errorRateLimited", "RATE_LIMITED");
  const supabase = await createClient();
  const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId: input.factorId, code: input.code.replace(/\s/g, "") });
  if (error) return err("authFlows.mfa.errors.badCode", "BAD_CODE");
  if (me.orgId) await writeAudit({ id: me.id, orgId: me.orgId }, "auth.mfa.enrol", "profiles", me.id, { factor_type: "totp" });
  revalidatePath("/", "layout");
  const t = await getTranslations();
  return { ok: true, data: undefined, message: t("authFlows.mfa.enrolled") };
}

/** The code at sign-in (challenge). */
export async function mfaVerify(input: { code: string; next?: string | null }): Promise<AuthResult<{ next: string }>> {
  const me = await getSessionUser();
  if (!me) return err("authFlows.errors.sessionExpired", "NOT_AUTHENTICATED");
  if (!isTotpCode(input.code)) return err("authFlows.mfa.errors.badCode", "BAD_CODE");
  if (!(await allowAuthAttempt("mfa", me.id))) return err("auth.errorRateLimited", "RATE_LIMITED");
  const supabase = await createClient();
  const { data: list } = await supabase.auth.mfa.listFactors();
  const factor = (list?.totp ?? []).find((f) => f.status === "verified");
  if (!factor) return err("authFlows.mfa.errors.noFactor", "NO_FACTOR");
  const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId: factor.id, code: input.code.replace(/\s/g, "") });
  if (error) return err("authFlows.mfa.errors.badCode", "BAD_CODE");
  revalidatePath("/", "layout");
  return { ok: true, data: { next: safeRedirectPath(input.next, "/") } };
}

/** Remove one of my factors (needs an AAL2 session, as Supabase requires). */
export async function mfaRemoveFactor(input: { factorId: string }): Promise<AuthResult> {
  const me = await getSessionUser();
  if (!me) return err("authFlows.errors.sessionExpired", "NOT_AUTHENTICATED");
  if (!z.string().uuid().safeParse(input.factorId).success) return err("authFlows.errors.generic", "INVALID");
  const supabase = await createClient();
  const { error } = await supabase.auth.mfa.unenroll({ factorId: input.factorId });
  if (error) {
    if (error.code === "insufficient_aal" || /aal2/i.test(error.message)) return err("authFlows.mfa.errors.verifyFirst", "AAL2_REQUIRED");
    logError("auth.mfa.unenroll", error);
    return err("authFlows.errors.generic", "GENERIC");
  }
  // Refresh the session so its factor list and aal follow the change.
  await supabase.auth.refreshSession().catch(() => undefined);
  if (me.orgId) await writeAudit({ id: me.id, orgId: me.orgId }, "auth.mfa.remove", "profiles", me.id, { factor_type: "totp" });
  revalidatePath("/", "layout");
  const t = await getTranslations();
  return { ok: true, data: undefined, message: t("authFlows.mfa.removed") };
}

/** Sign this account out on every device (AUTH-14). */
export async function signOutEverywhere(): Promise<AuthResult> {
  const me = await getSessionUser();
  if (!me) return err("authFlows.errors.sessionExpired", "NOT_AUTHENTICATED");
  const supabase = await createClient();
  const { error } = await supabase.auth.signOut({ scope: "global" });
  if (error) {
    logError("auth.signout.global", error);
    return err("authFlows.errors.generic", "GENERIC");
  }
  if (me.orgId) await writeAudit({ id: me.id, orgId: me.orgId }, "auth.signout.global", "profiles", me.id);
  return { ok: true, data: undefined };
}

// ---------------------------------------------------------------------------
// Admin: club setting and recovery by an admin reset
// ---------------------------------------------------------------------------

/** Settings -> Security. The database checks admin + AAL2 and audits the change. */
export async function setRequireMfaForStaff(on: boolean): Promise<AuthResult> {
  const me = await getSessionUser();
  if (!me?.orgId || !me.roles.includes("admin")) return err("authFlows.errors.notAdmin", "NOT_ADMIN");
  const supabase = await createClient();
  const { error } = await supabase.rpc("set_require_mfa_for_staff", { p_on: Boolean(on) });
  if (error) {
    if (/MFA_FACTOR_REQUIRED/.test(error.message)) return err("authFlows.security.errors.factorFirst", "MFA_FACTOR_REQUIRED");
    if (/NOT_AUTHORIZED/.test(error.message)) return err("authFlows.errors.notAdmin", "NOT_ADMIN");
    logError("auth.mfa.setting", error);
    return err("authFlows.errors.generic", "GENERIC");
  }
  revalidatePath("/admin/settings/security");
  const t = await getTranslations();
  return { ok: true, data: undefined, message: t(on ? "authFlows.security.turnedOn" : "authFlows.security.turnedOff") };
}

/**
 * A staff member lost their phone: an admin of the same club removes their
 * factors (service role). Only for a person with a staff role in this club and
 * in no other club (an admin cannot weaken another club's account); the acting
 * admin must be at AAL2 when the club requires MFA. Audited, and the person is
 * told by e-mail (security review SF2).
 */
export async function adminResetMfa(profileId: string): Promise<AuthResult> {
  const me = await getSessionUser();
  if (!me?.orgId || !me.roles.includes("admin")) return err("authFlows.errors.notAdmin", "NOT_ADMIN");
  if (!z.string().uuid().safeParse(profileId).success) return err("authFlows.errors.generic", "INVALID");
  if (profileId === me.id) return err("authFlows.security.errors.notSelf", "SELF");
  const orgId = me.orgId;
  const admin = createAdminClient();

  // The acting admin's own session: AAL2 while the club requires MFA.
  const { data: org } = await admin.from("organizations").select("require_mfa_for_staff").eq("id", orgId).maybeSingle();
  if ((org as { require_mfa_for_staff?: boolean } | null)?.require_mfa_for_staff) {
    const supabase = await createClient();
    const { data: sess } = await supabase.auth.getSession();
    if (aalFromAccessToken(sess.session?.access_token) !== "aal2") return err("authFlows.security.errors.needsMfa", "AAL2_REQUIRED");
  }

  // Staff of this club, and of no other club.
  const { data: roles, error: rolesErr } = await admin.from("staff_roles").select("org_id").eq("profile_id", profileId);
  if (rolesErr) {
    logError("auth.mfa.admin.roles", rolesErr);
    return err("authFlows.errors.generic", "GENERIC");
  }
  const orgs = new Set(((roles ?? []) as { org_id: string }[]).map((r) => r.org_id));
  if (!orgs.has(orgId)) return err("authFlows.security.errors.notMember", "NOT_MEMBER");
  if (orgs.size > 1) return err("authFlows.security.errors.otherClub", "OTHER_CLUB");

  const { data: factors, error } = await admin.auth.admin.mfa.listFactors({ userId: profileId });
  if (error) {
    logError("auth.mfa.admin.list", error);
    return err("authFlows.errors.generic", "GENERIC");
  }
  let removed = 0;
  for (const f of factors?.factors ?? []) {
    const { error: delErr } = await admin.auth.admin.mfa.deleteFactor({ id: f.id, userId: profileId });
    if (delErr) logError("auth.mfa.admin.delete", delErr);
    else removed += 1;
  }
  await writeAudit({ id: me.id, orgId }, "auth.mfa.admin_reset", "profiles", profileId, { removed });
  if (removed > 0) await notifyMfaReset(orgId, profileId, me.fullName ?? null);
  revalidatePath("/admin/settings/security");
  const t = await getTranslations();
  return { ok: true, data: undefined, message: t("authFlows.security.resetDone", { count: removed }) };
}

/** Tell the person their authenticator app was removed (their sign-in address, their language). Never throws. */
async function notifyMfaReset(orgId: string, profileId: string, adminName: string | null): Promise<void> {
  try {
    const admin = createAdminClient();
    const [{ data: u }, { data: prof }] = await Promise.all([
      admin.auth.admin.getUserById(profileId),
      admin.from("profiles").select("locale,locale_set_at").eq("id", profileId).maybeSingle(),
    ]);
    const to = u?.user?.email_confirmed_at ? u.user.email : null;
    if (!to) return;
    const pr = prof as { locale?: string | null; locale_set_at?: string | null } | null;
    const ctx = await getOrgEmailContext(orgId);
    const { t } = getStandaloneI18n({ locale: pr?.locale_set_at ? pr.locale ?? null : null, timeZone: ctx.f.timeZone });
    const club = ctx.clubName ?? "";
    const msg = brandedMessage({
      ...ctx.brand,
      title: t("authFlows.security.resetEmail.subject", { club }),
      intro: t("authFlows.security.resetEmail.intro", { name: adminName ?? club, club }),
      note: t("authFlows.security.resetEmail.note"),
      cta: { label: t("authFlows.security.resetEmail.cta"), url: ctx.link("/auth/security") },
      footer: t("authFlows.security.resetEmail.footer"),
    });
    const sent = await sendEmail({ orgId, to, subject: msg.subject, html: msg.html, fromName: ctx.senderName ?? ctx.clubName });
    if (!sent.ok) logError("auth.mfa.admin.notify", sent.error ?? "unknown");
  } catch (e) {
    logError("auth.mfa.admin.notify", e);
  }
}
