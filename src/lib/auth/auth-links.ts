import "server-only";
import { after } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";
import { getOrgEmailContext } from "@/lib/email/org-context";
import { sendEmail } from "@/lib/email/resend";
import { render } from "@/lib/notifications/templates";
import { getLocaleContext } from "@/lib/i18n/server";
import { getTenant } from "@/lib/tenant/server";
import { tenantBaseUrl } from "@/lib/tenant/url";
import { logError } from "@/lib/log";
import { authCallbackPath } from "./auth-paths";

/**
 * Sign-in and password-reset e-mails (N10, AUTH-10).
 *
 * With RESEND_API_KEY (production): the link is generated with the service
 * role and sent in the club's own branded, translated e-mail. It opens
 * /auth/callback?token_hash=…, which works on any device (no PKCE verifier
 * needed). The e-mail body is NOT stored in email_logs: it is a credential.
 *
 * Without it (local, preview): Supabase Auth sends its own e-mail
 * (resetPasswordForEmail / signInWithOtp, PKCE: open it in the same browser).
 *
 * Never reveals whether an address has an account: an unknown address is a
 * silent no-op and the caller shows the same message either way.
 */
export type AuthLinkKind = "recovery" | "signin";

export async function sendAuthLinkEmail(opts: {
  email: string;
  kind: AuthLinkKind;
  /** Same-origin path to open after the link (already validated by the caller). */
  next: string;
  /** signin only: create the account when there is none (invite page). */
  createUser?: boolean;
}): Promise<void> {
  const email = opts.email.trim().toLowerCase();
  const tenant = await getTenant();
  try {
    if (process.env.RESEND_API_KEY) {
      // Request-scoped values are read now (they do not depend on the address).
      // The account lookup, link generation and sending run after the response
      // (SF5): the answer is the same and equally fast for known and unknown
      // addresses.
      const { locale } = await getLocaleContext(tenant.id);
      after(() => deliverAuthLink({ email, kind: opts.kind, next: opts.next, createUser: Boolean(opts.createUser), orgId: tenant.id, locale }));
      return;
    }

    // Fallback: Supabase Auth's own mailer (PKCE, same browser). Not deferred:
    // the PKCE verifier cookie must be set on this response. Local / preview only.
    const base = tenantBaseUrl({ slug: tenant.slug, customDomain: tenant.customDomain ?? null });
    const redirectTo = `${base}/auth/callback?next=${encodeURIComponent(opts.next)}`;
    const supabase = await createClient();
    const { error } =
      opts.kind === "recovery"
        ? await supabase.auth.resetPasswordForEmail(email, { redirectTo })
        : await supabase.auth.signInWithOtp({ email, options: { emailRedirectTo: redirectTo, shouldCreateUser: Boolean(opts.createUser) } });
    if (error && error.status !== 422 && error.status !== 400) logError("auth.link.gotrue", error, { kind: opts.kind });
  } catch (e) {
    logError("auth.link", e, { kind: opts.kind });
  }
}

/** Branded link e-mail (Resend path). Runs after the response; never throws. */
export async function deliverAuthLink(o: {
  email: string;
  kind: AuthLinkKind;
  next: string;
  createUser: boolean;
  orgId: string | null;
  locale: string | null;
}): Promise<void> {
  try {
    const admin = createAdminClient();
    const type = o.kind === "recovery" ? "recovery" : "magiclink";
    if (type === "magiclink" && !o.createUser) {
      // generateLink(magiclink) would create the account: only for existing ones here.
      const { data: prof } = await admin.from("profiles").select("id").eq("email", o.email).limit(1).maybeSingle();
      if (!prof) return;
    }
    const { data, error } = await admin.auth.admin.generateLink({ type, email: o.email });
    if (error || !data?.properties?.hashed_token) {
      // Unknown address (recovery) or a provider error: never surfaced to the visitor.
      if (error && error.status !== 404) logError("auth.link.generate", error, { kind: o.kind });
      return;
    }
    const ctx = await getOrgEmailContext(o.orgId, o.locale);
    const path = authCallbackPath({
      tokenHash: data.properties.hashed_token,
      type: data.properties.verification_type,
      next: o.next,
    });
    const r = render("auth_link", { auth_kind: o.kind, portal_path: path }, { ...ctx.brand, timeZone: ctx.f.timeZone, baseUrl: ctx.baseUrl });
    const sent = await sendEmail({ to: o.email, subject: r.subject, html: r.html, fromName: ctx.senderName, orgId: o.orgId });
    if (!sent.ok) logError("auth.link.send", sent.error ?? "unknown", { kind: o.kind });
  } catch (e) {
    logError("auth.link", e, { kind: o.kind });
  }
}
