import { notFound } from "next/navigation";
import { Shield, Users } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { EmptyState, ErrorState } from "@/components/ui";
import { TeammatesList } from "@/components/player/teammates-list";
import { getPlayerMe } from "@/lib/attendance/data";
import { getI18n } from "@/lib/i18n/server";
import { signAthletePhotos } from "@/lib/people/server";
import { playerData } from "../../_lib/data";
import { activePortalAccount, safe } from "../../_lib/load";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.team.title") };
}

/**
 * Teammates (spec §3.6): per team, first name + last initial, jersey number
 * and position (player_team_roster). A photo only for teammates with media
 * consent (the RPC returns no path otherwise). Nothing else.
 */
export default async function PlayerTeamPage() {
  const [{ t }, account, me] = await Promise.all([getI18n(), activePortalAccount(), getPlayerMe()]);
  if (!account) notFound();
  const teams = me.data?.teams ?? [];
  const rosters = await Promise.all(teams.map(async (tm) => ({ team: tm, read: await safe(() => playerData.getPlayerTeamRoster(tm.team_id), "roster") })));
  const photoRows = rosters.flatMap((r) => (r.read.data ?? []).filter((p) => p.photoPath).map((p) => ({ id: p.athleteId, photoPath: p.photoPath })));
  const photos = photoRows.length ? await signAthletePhotos(photoRows) : new Map<string, string>();
  return (
    <div className="animate-fade-up space-y-4">
      <header>
        <p className="athletic-eyebrow text-text-muted">{t("playerPortal.team.eyebrow")}</p>
        <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.team.title")}</h1>
      </header>
      {me.error ? (
        <ErrorState title={t("playerPortal.team.loadErrorTitle")} message={t("playerPortal.common.loadError")} />
      ) : teams.length === 0 ? (
        <EmptyState icon={<Users className="h-5 w-5" />} title={t("playerPortal.team.noTeams")} description={t("playerPortal.team.noTeamsHint")} />
      ) : (
        rosters.map(({ team, read }) => (
          <SectionCard key={team.team_id} title={team.name} icon={<Shield />}>
            {read.error ? (
              <p className="text-sm text-text-muted">{t("playerPortal.common.loadError")}</p>
            ) : read.data.length === 0 ? (
              <p className="text-sm text-text-muted">{t("playerPortal.team.emptyRoster")}</p>
            ) : (
              <TeammatesList rows={read.data} photos={photos} t={t} />
            )}
          </SectionCard>
        ))
      )}
    </div>
  );
}
