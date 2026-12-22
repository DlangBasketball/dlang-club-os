import Link from "next/link";
import { ShieldCheck } from "lucide-react";
import { Badge, Card, CardBody, CardHeader, CardTitle, ErrorState } from "@/components/ui";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { getSessionUser } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";
import { listStaff } from "@/lib/data/staff";
import { aalFromAccessToken } from "@/lib/auth/mfa-gate";
import { logError } from "@/lib/log";
import { MfaRequirementToggle, ResetMfaButton } from "./security-settings";

export const dynamic = "force-dynamic";

/**
 * Settings -> Security (N10): require two-step sign-in (TOTP) for admin and
 * finance users, see who has it, and reset a lost device. Switching the
 * requirement on needs the admin's own verified factor (AAL2), checked again
 * in the database (set_require_mfa_for_staff). Coaches and parents are never
 * forced; they can still turn it on for themselves in their account.
 */
export default async function SecuritySettingsPage() {
  const [me, t] = await Promise.all([getSessionUser(), getTranslations()]);
  if (!me?.orgId) return <ErrorState title={t("settingsLayout.unavailable")} message={t("settingsLayout.loadFailed")} />;
  const supabase = await createClient();
  const [{ data: org }, { data: sess }, staff] = await Promise.all([
    supabase.from("organizations").select("require_mfa_for_staff").eq("id", me.orgId).maybeSingle(),
    supabase.auth.getSession(),
    listStaff(),
  ]);
  const required = Boolean((org as { require_mfa_for_staff?: boolean } | null)?.require_mfa_for_staff);
  const myAal = aalFromAccessToken(sess.session?.access_token);

  // Factor status per staff member (service role; staff of this club only).
  const admin = createAdminClient();
  const withMfa = await Promise.all(
    staff.map(async (s) => {
      try {
        const { data } = await admin.auth.admin.mfa.listFactors({ userId: s.profileId });
        return { ...s, mfa: (data?.factors ?? []).some((f) => f.status === "verified") };
      } catch (e) {
        logError("settings.security.factors", e);
        return { ...s, mfa: false };
      }
    }),
  );

  return (
    <div className="space-y-6">
      <Card>
        <CardHeader>
          <CardTitle className="flex items-center gap-2"><ShieldCheck className="h-5 w-5 text-brand-primary" aria-hidden /> {t("authFlows.security.settingTitle")}</CardTitle>
        </CardHeader>
        <CardBody className="space-y-4">
          <p className="text-sm text-text-secondary">{t("authFlows.security.settingBody")}</p>
          <MfaRequirementToggle on={required} canTurnOn={myAal === "aal2"} />
          {myAal !== "aal2" && !required && (
            <p className="text-sm text-text-muted">
              {t("authFlows.security.enrolFirst")}{" "}
              <Link href="/auth/security?next=/admin/settings/security" className="section-link">{t("authFlows.security.enrolLink")}</Link>
            </p>
          )}
        </CardBody>
      </Card>

      <Card>
        <CardHeader><CardTitle>{t("authFlows.security.staffTitle")}</CardTitle></CardHeader>
        <CardBody>
          <p className="mb-3 text-sm text-text-secondary">{t("authFlows.security.staffBody")}</p>
          <ul className="divide-y divide-border">
            {withMfa.map((s) => (
              <li key={s.profileId} className="flex flex-wrap items-center gap-3 py-3">
                <div className="min-w-0 flex-1">
                  <p className="truncate text-sm font-medium text-text">{s.name}</p>
                  <p className="truncate text-xs text-text-muted">
                    {s.email} · {s.roles.map((r) => t.dynamic(`roles.${r}`, undefined, r)).join(", ")}
                  </p>
                </div>
                <Badge tone={s.mfa ? "success" : "neutral"}>{t(s.mfa ? "authFlows.security.mfaOn" : "authFlows.security.mfaOff")}</Badge>
                {s.mfa && s.profileId !== me.id && <ResetMfaButton profileId={s.profileId} name={s.name} />}
              </li>
            ))}
          </ul>
        </CardBody>
      </Card>
    </div>
  );
}
