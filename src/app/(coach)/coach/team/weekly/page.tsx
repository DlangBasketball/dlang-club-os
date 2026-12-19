import Link from "next/link";
import { ChevronLeft } from "lucide-react";
import { Card, CardBody, EmptyState, ErrorState, PageHeader } from "@/components/ui";
import { WeeklyScheduleBuilder } from "@/components/schedule/weekly-schedule-builder";
import { getMyCoachTeams, listVenues } from "@/lib/sportsops/data";
import { teamTrainingEnds } from "@/lib/attendance/data";
import { dayKey } from "@/lib/sportsops/time";
import { getTranslations } from "@/lib/i18n/server";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("weeklySchedule.pageTitle") };
}

export default async function CoachTeamWeeklyPage({ searchParams }: { searchParams: Promise<{ team?: string }> }) {
  const sp = await searchParams;
  const [teams, venues, t] = await Promise.all([getMyCoachTeams(), listVenues(), getTranslations()]);
  const error = teams.error ?? venues.error;
  if (error) return <div className="animate-fade-up"><PageHeader title={t("weeklySchedule.pageTitle")} /><ErrorState message={error} /></div>;
  if (!teams.data!.length) return <div className="animate-fade-up"><PageHeader title={t("weeklySchedule.pageTitle")} /><EmptyState title={t("weeklySchedule.noTeam")} /></div>;
  const team = teams.data!.find((x) => x.id === sp.team) ?? teams.data![0];
  const ends = await teamTrainingEnds([{ id: team.id, seasonId: team.seasonId }]);
  const back = `/coach/team?team=${team.id}`;
  return (
    <div className="animate-fade-up max-w-3xl space-y-4">
      <Link href={back} className="inline-flex items-center gap-1 text-xs text-text-muted hover:text-text"><ChevronLeft className="h-3.5 w-3.5" aria-hidden /> {team.name}</Link>
      <PageHeader title={t("weeklySchedule.pageTitle")} description={team.name} />
      <Card><CardBody>
        <WeeklyScheduleBuilder teamId={team.id} teamName={team.name} returnTo={back}
          defaultFrom={dayKey(new Date())} defaultUntil={ends.get(team.id) ?? null}
          venues={venues.data!.filter((v) => v.isActive).map((v) => ({ id: v.id, name: v.name, spaces: v.spaces }))} />
      </CardBody></Card>
    </div>
  );
}
