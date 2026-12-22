import Link from "next/link";
import { ErrorState } from "@/components/ui";
import { PlayerAppSettingsForm } from "@/components/player-access/settings-form";
import { loadSettings, PLAYER_PORTAL_DEFAULTS } from "@/components/player-access/load";
import { getSessionUser } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("playerAccess.settings.title") };
}

/**
 * Admin > Settings > Player app (spec S8). Values come from the club's
 * settings through stream A (`getPlayerPortalSettings`, org from the session);
 * the floor (US 13, EU member-state age) is computed by the database.
 */
export default async function PlayerAppSettingsPage() {
  const t = await getTranslations();
  const me = await getSessionUser();
  if (!me?.orgId) return <ErrorState title={t("playerAccess.common.loadError")} />;
  const res = await loadSettings();
  if (!res.ok) return <ErrorState title={t("playerAccess.common.loadError")} />;
  const s = res.data;
  const floor = s?.approvalAgeFloor ?? 0;

  return (
    <div className="space-y-4" data-testid="player-app-settings-page">
      <div className="max-w-2xl">
        <h2 className="font-display text-xl font-semibold text-text">{t("playerAccess.settings.title")}</h2>
        <p className="mt-1 text-sm text-text-muted">{t("playerAccess.settings.intro")}</p>
        {me.roles.includes("admin") && (
          <Link href="/admin/settings/player-app/accounts" className="mt-2 inline-block text-sm text-brand-primary hover:underline" data-testid="player-accounts-link">
            {t("playerAccess.admin.followUpLink")}
          </Link>
        )}
        {s && !s.featureEnabled && (
          <p role="status" className="mt-3 rounded-md border border-info/30 bg-info-soft p-3 text-sm text-text">{t("playerAccess.settings.featureOff")}</p>
        )}
      </div>
      <PlayerAppSettingsForm
        floor={floor}
        canEdit={me.roles.includes("admin")}
        featureEnabled={s?.featureEnabled ?? false}
        initial={{
          portalEnabled: s?.portalEnabled ?? PLAYER_PORTAL_DEFAULTS.portalEnabled,
          approvalAge: s?.approvalAge ?? PLAYER_PORTAL_DEFAULTS.approvalAge,
          requestsEnabled: s?.requestsEnabled ?? PLAYER_PORTAL_DEFAULTS.requestsEnabled,
          messagingEnabled: s?.messagingEnabled ?? PLAYER_PORTAL_DEFAULTS.messagingEnabled,
          repliesInChannels: s?.repliesInChannels ?? PLAYER_PORTAL_DEFAULTS.repliesInChannels,
          quietStart: s?.quietStart ?? PLAYER_PORTAL_DEFAULTS.quietStart,
          quietEnd: s?.quietEnd ?? PLAYER_PORTAL_DEFAULTS.quietEnd,
          retentionMonths: s?.retentionMonths ?? PLAYER_PORTAL_DEFAULTS.retentionMonths,
          selfBookingEnabled: s?.selfBookingEnabled ?? PLAYER_PORTAL_DEFAULTS.selfBookingEnabled,
          selfBookingMinAge: s?.selfBookingMinAge ?? PLAYER_PORTAL_DEFAULTS.selfBookingMinAge,
        }}
      />
    </div>
  );
}
