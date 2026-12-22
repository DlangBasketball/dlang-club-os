import type { Metadata } from "next";
import Link from "next/link";
import { MailOpen, ShieldAlert, ShieldCheck } from "lucide-react";
import { AuthShell } from "@/components/auth/auth-shell";
import { Badge, buttonVariants } from "@/components/ui";
import { createAdminClient } from "@/lib/supabase/admin";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { hashConsentToken } from "@/lib/public-entry/token";
import { isStaffInviteToken } from "@/lib/auth/invite-status";
import { AcceptStaffInvite, InviteSignIn, AskNewInvite } from "./invite-client";

// The link is a credential: never indexed, never sent on as a referrer.
export const metadata: Metadata = { robots: { index: false, follow: false }, referrer: "no-referrer" };
export const dynamic = "force-dynamic";

type View = {
  found: boolean;
  status?: "pending" | "accepted" | "revoked" | "expired";
  role?: string;
  is_test?: boolean;
  expires_at?: string;
  club?: { name: string; slug: string };
  email_hint?: string;
  email_matches?: boolean;
  accepted_by_me?: boolean;
  renewal_requested?: boolean;
};

/**
 * Staff / family invitation link (N11). Shows the club, the role and a masked
 * e-mail. Signed in with the invited address: one tap accepts (the role comes
 * from the invitation, never from the URL). Not signed in: a sign-in link to
 * the invited address, or password / Google / Apple sign-in, back here.
 * Expired or replaced links: "Ask for a new invite" tells the inviting admin.
 */
export default async function StaffInvitePage({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  const [me, { t, f }] = await Promise.all([getSessionUser(), getI18n()]);
  let view: View = { found: false };
  if (isStaffInviteToken(token)) {
    // The server hashes the token and reads the whitelisted view with the service role.
    const { data } = await createAdminClient().rpc("staff_invite_view", { p_token_hash: hashConsentToken(token), p_profile: me?.id ?? null });
    view = (data ?? { found: false }) as View;
  }
  const self = `/auth/invite/${encodeURIComponent(token)}`;
  const role = view.role ? t.dynamic(`roles.${view.role}`, undefined, view.role) : "";
  const club = view.club?.name ?? "";

  if (!view.found) {
    return (
      <AuthShell title={t("authInvite.notFoundTitle")} icon={<ShieldAlert />} intro={t("authInvite.notFoundBody")}>
        <Link href="/login" className={buttonVariants({ variant: "secondary", className: "w-full" })}>{t("authFlows.backToSignIn")}</Link>
      </AuthShell>
    );
  }

  if (view.status === "expired" || view.status === "revoked") {
    return (
      <AuthShell
        eyebrow={club}
        title={t(view.status === "expired" ? "authInvite.expiredTitle" : "authInvite.revokedTitle")}
        icon={<ShieldAlert />}
        intro={t(view.status === "expired" ? "authInvite.expiredBody" : "authInvite.revokedBody", { club })}
      >
        {view.is_test ? null : <AskNewInvite token={token} alreadyAsked={Boolean(view.renewal_requested)} />}
      </AuthShell>
    );
  }

  if (view.status === "accepted") {
    return (
      <AuthShell eyebrow={club} title={t("authInvite.acceptedTitle")} icon={<ShieldCheck />}
        intro={t(view.accepted_by_me ? "authInvite.acceptedMine" : "authInvite.acceptedOther", { club })}>
        <Link href={me ? "/" : `/login?redirect=${encodeURIComponent("/")}`} className={buttonVariants({ size: "lg", className: "w-full" })}>
          {t(me ? "authInvite.openApp" : "authInvite.signIn")}
        </Link>
      </AuthShell>
    );
  }

  return (
    <AuthShell
      eyebrow={club}
      title={t(view.is_test ? "authInvite.testTitle" : "authInvite.title", { club })}
      icon={<MailOpen />}
      intro={view.is_test ? t("authInvite.testIntro") : t("authInvite.intro", { club, role })}
    >
      <div className="mb-5 flex flex-wrap items-center gap-2 text-sm">
        {!view.is_test && <Badge tone="brand">{role}</Badge>}
        {view.expires_at && <span className="text-text-muted">{t("authInvite.expires", { when: f.dateTime(view.expires_at) })}</span>}
      </div>
      {me ? (
        view.email_matches ? (
          <AcceptStaffInvite token={token} signedInAs={me.email ?? ""} />
        ) : (
          <div className="space-y-3 text-sm">
            <p role="alert" className="rounded-md border border-warning/30 bg-warning-soft px-3 py-2 text-warning">
              {t("authInvite.wrongAccount", { email: me.email ?? "", hint: view.email_hint ?? "" })}
            </p>
            <form action="/auth/signout" method="post">
              <input type="hidden" name="next" value={self} />
              <button type="submit" className={buttonVariants({ variant: "secondary", className: "w-full" })}>{t("authInvite.switchAccount")}</button>
            </form>
          </div>
        )
      ) : (
        <InviteSignIn token={token} emailHint={view.email_hint ?? ""} loginHref={`/login?redirect=${encodeURIComponent(self)}`} />
      )}
      <p className="mt-6 text-xs text-text-muted">{t("authInvite.privacy")}</p>
    </AuthShell>
  );
}
