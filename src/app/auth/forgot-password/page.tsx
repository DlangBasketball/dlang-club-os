import type { Metadata } from "next";
import { KeyRound } from "lucide-react";
import { AuthShell } from "@/components/auth/auth-shell";
import { getTranslations } from "@/lib/i18n/server";
import { ForgotForm } from "./forgot-form";

export const metadata: Metadata = { robots: { index: false } };

/**
 * "Forgot password" (AUTH-10): the address gets a reset link when it has an
 * account; the page says the same thing either way. A failed reset link comes
 * back here with ?error=expired|used|invalid.
 */
export default async function ForgotPasswordPage({ searchParams }: { searchParams: Promise<{ error?: string }> }) {
  const sp = await searchParams;
  const t = await getTranslations();
  const failed = sp.error === "expired" || sp.error === "used" || sp.error === "invalid" ? sp.error : null;
  return (
    <AuthShell title={t("authFlows.forgot.title")} icon={<KeyRound />} intro={t("authFlows.forgot.intro")}>
      {failed && (
        <p role="alert" className="mb-4 rounded-md border border-warning/30 bg-warning-soft px-3 py-2 text-sm text-warning">
          {t.dynamic(`authFlows.forgot.linkFailed.${failed}`, undefined, t("authFlows.forgot.linkFailed.invalid"))}
        </p>
      )}
      <ForgotForm />
    </AuthShell>
  );
}
