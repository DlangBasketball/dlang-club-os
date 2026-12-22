import type { Metadata } from "next";
import Link from "next/link";
import { redirect } from "next/navigation";
import { KeyRound, LogOut, ShieldCheck, Smartphone } from "lucide-react";
import { AuthShell } from "@/components/auth/auth-shell";
import { PasswordForm } from "@/components/auth/password-form";
import { createClient } from "@/lib/supabase/server";
import { getSessionUser } from "@/lib/auth/get-user";
import { getFormatter, getTranslations } from "@/lib/i18n/server";
import { isSafeNextPath } from "@/lib/auth/safe-next";
import { MfaEnrol, FactorList, SignOutEverywhere } from "./security-client";

export const metadata: Metadata = { robots: { index: false } };
export const dynamic = "force-dynamic";

/**
 * Account security for every signed-in person (N10, AUTH-14): set or change
 * the password, two-step sign-in (TOTP: enrol with a QR code or the manual
 * key, list, remove) and "sign out everywhere". Staff of a club that requires
 * MFA land here (?setup=required) until they have enrolled a factor; this page
 * therefore never calls requireAuth().
 */
export default async function AccountSecurityPage({ searchParams }: { searchParams: Promise<{ setup?: string; next?: string }> }) {
  const sp = await searchParams;
  const me = await getSessionUser();
  if (!me) redirect("/login?redirect=/auth/security");
  const next = isSafeNextPath(sp.next) ? sp.next : null;
  const [t, f, supabase] = await Promise.all([getTranslations(), getFormatter(), createClient()]);
  const { data: factors } = await supabase.auth.mfa.listFactors();
  const verified = (factors?.totp ?? [])
    .filter((x) => x.status === "verified")
    .map((x) => ({ id: x.id, name: x.friendly_name ?? "", created: f.date(x.created_at) }));
  const required = sp.setup === "required" || me.mfaGate === "enrol";

  return (
    <AuthShell title={t("authFlows.security.title")} icon={<ShieldCheck />} intro={t("authFlows.security.intro", { email: me.email ?? "" })} wide>
      {required && verified.length === 0 && (
        <p role="alert" className="mb-6 rounded-md border border-warning/30 bg-warning-soft px-3 py-2 text-sm text-warning">
          {t("authFlows.security.requiredBanner")}
        </p>
      )}

      <section aria-labelledby="sec-mfa" className="space-y-3">
        <h2 id="sec-mfa" className="section-title flex items-center gap-2 text-lg">
          <Smartphone className="h-5 w-5 text-brand-primary" aria-hidden /> {t("authFlows.mfa.sectionTitle")}
        </h2>
        <p className="text-sm text-text-secondary">{t("authFlows.mfa.sectionBody")}</p>
        {verified.length > 0 ? (
          <FactorList factors={verified} />
        ) : (
          <MfaEnrol next={required ? next ?? "/" : null} />
        )}
      </section>

      <section aria-labelledby="sec-pw" className="mt-8 space-y-3 border-t border-border pt-6">
        <h2 id="sec-pw" className="section-title flex items-center gap-2 text-lg">
          <KeyRound className="h-5 w-5 text-brand-primary" aria-hidden /> {t("authFlows.password.sectionTitle")}
        </h2>
        <p className="text-sm text-text-secondary">{t("authFlows.password.sectionBody")}</p>
        <PasswordForm hasPassword />
      </section>

      <section aria-labelledby="sec-out" className="mt-8 space-y-3 border-t border-border pt-6">
        <h2 id="sec-out" className="section-title flex items-center gap-2 text-lg">
          <LogOut className="h-5 w-5 text-brand-primary" aria-hidden /> {t("authFlows.signOutAll.title")}
        </h2>
        <p className="text-sm text-text-secondary">{t("authFlows.signOutAll.body")}</p>
        <SignOutEverywhere />
      </section>

      {me.mfaGate === "ok" && (
        <p className="mt-8 text-center text-sm">
          <Link href={(next ?? "/") as never} className="section-link">{t("authFlows.security.back")}</Link>
        </p>
      )}
    </AuthShell>
  );
}
