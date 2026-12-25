import type { Metadata } from "next";
import Link from "next/link";
import { LockKeyhole } from "lucide-react";
import { AuthShell } from "@/components/auth/auth-shell";
import { buttonVariants } from "@/components/ui";
import { getSessionUser } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";
import { FORGOT_PASSWORD_PATH } from "@/lib/auth/auth-paths";
import { PasswordForm } from "@/components/auth/password-form";

export const metadata: Metadata = { robots: { index: false }, referrer: "no-referrer" };
export const dynamic = "force-dynamic";

/**
 * Landing of a password-reset link (AUTH-10): /auth/callback signed the
 * person in with the recovery token, they choose a new password here. Without
 * a session (link expired, opened elsewhere) they can ask for a new link.
 */
export default async function UpdatePasswordPage() {
  const [me, t] = await Promise.all([getSessionUser(), getTranslations()]);
  if (!me) {
    return (
      <AuthShell title={t("authFlows.update.expiredTitle")} icon={<LockKeyhole />} intro={t("authFlows.update.expiredBody")}>
        <Link href={FORGOT_PASSWORD_PATH} className={buttonVariants({ size: "lg", className: "w-full" })}>
          {t("authFlows.update.newLink")}
        </Link>
      </AuthShell>
    );
  }
  return (
    <AuthShell title={t("authFlows.update.title")} icon={<LockKeyhole />} intro={t("authFlows.update.intro", { email: me.email ?? "" })}>
      <PasswordForm doneHref="/" />
    </AuthShell>
  );
}
