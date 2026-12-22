import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { Smartphone } from "lucide-react";
import { AuthShell } from "@/components/auth/auth-shell";
import { createClient } from "@/lib/supabase/server";
import { getSessionUser } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";
import { isSafeNextPath } from "@/lib/auth/safe-next";
import { aalFromAccessToken, mfaGatePath } from "@/lib/auth/mfa-gate";
import { MfaChallengeForm } from "./challenge-form";

export const metadata: Metadata = { robots: { index: false } };
export const dynamic = "force-dynamic";

/**
 * Second step of the sign-in (N10): the 6-digit code of the authenticator app.
 * Reached after any sign-in of an account with a verified factor, and by the
 * server-side staff gate (requireAuth) at AAL1. Lost device: an admin of the
 * club resets the factor (Settings -> Security).
 */
export default async function MfaChallengePage({ searchParams }: { searchParams: Promise<{ next?: string }> }) {
  const sp = await searchParams;
  const next = isSafeNextPath(sp.next) ? sp.next : "/";
  const me = await getSessionUser();
  if (!me) redirect(`/login?redirect=${encodeURIComponent(next)}`);

  const supabase = await createClient();
  const [{ data: factors }, { data: sess }] = await Promise.all([supabase.auth.mfa.listFactors(), supabase.auth.getSession()]);
  const verified = (factors?.totp ?? []).filter((f) => f.status === "verified");
  if (verified.length === 0) {
    // Nothing to check: staff of a club that requires MFA enrol first, everyone else continues.
    redirect(me.mfaGate === "enrol" ? mfaGatePath("enrol", next) : next);
  }
  if (aalFromAccessToken(sess.session?.access_token) === "aal2") redirect(next);

  const t = await getTranslations();
  return (
    <AuthShell title={t("authFlows.mfa.challengeTitle")} icon={<Smartphone />} intro={t("authFlows.mfa.challengeIntro")}>
      <MfaChallengeForm next={next} />
      <div className="mt-6 space-y-3 border-t border-border pt-4 text-sm text-text-muted">
        <p>{t("authFlows.mfa.lostDevice")}</p>
        <form action="/auth/signout" method="post">
          <button type="submit" className="section-link">{t("authFlows.mfa.useOtherAccount")}</button>
        </form>
      </div>
    </AuthShell>
  );
}
