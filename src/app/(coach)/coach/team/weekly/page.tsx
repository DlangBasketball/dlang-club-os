import Link from "next/link";
import { ChevronLeft } from "lucide-react";
import { Card, CardBody, EmptyState, ErrorState, PageHeader } from "@/components/ui";
import { AddSessionForm } from "@/components/schedule/add-session-form";
import { getMyCoachTeams, listVenues } from "@/lib/sportsops/data";
import { teamTrainingEnds } from "@/lib/attendance/data";
import { dayKey } from "@/lib/sportsops/time";
import { getTranslations } from "@/lib/i18n/server";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("weeklySchedule.pageTitle") };
}

/** Coach "Add session": the teams this coach coaches. */
export default async function CoachAddSessionPage({ searchParams }: { searchParams: Promise<{ team?: string }> }) {
  const sp = await searchParams;
  const [teams, venues, t] = await Promise.all([getMyCoachTeams(), listVenues(), getTranslations()]);
  const error = teams.error ?? venues.error;
  if (error) return <div className="animate-fade-up"><PageHeader title={t("weeklySchedule.pageTitle")} /><ErrorState message={error} /></div>;
  const mine = teams.data!.filter((x) => x.isActive);
  if (!mine.length) return <div className="animate-fade-up"><PageHeader title={t("weeklySchedule.pageTitle")} /><EmptyState title={t("weeklySchedule.noTeam")} /></div>;
  const team = mine.find((x) => x.id === sp.team) ?? mine[0];
  const ends = await teamTrainingEnds(mine.map((x) => ({ id: x.id, seasonId: x.seasonId })));
  const back = `/coach/team?team=${team.id}`;
  return (
    <div className="animate-fade-up max-w-3xl space-y-4">
      <Link href={back} className="inline-flex items-center gap-1 text-xs text-text-muted hover:text-text"><ChevronLeft className="h-3.5 w-3.5" aria-hidden /> {team.name}</Link>
      <PageHeader title={t("weeklySchedule.pageTitle")} />
      <Card><CardBody>
        <AddSessionForm initialTeamId={team.id} returnTo={back} defaultFrom={dayKey(new Date())}
          teams={mine.map((x) => ({ id: x.id, name: x.name, defaultUntil: ends.get(x.id) ?? null }))}
          venues={venues.data!.filter((v) => v.isActive).map((v) => ({ id: v.id, name: v.name, spaces: v.spaces }))} />
      </CardBody></Card>
    </div>
  );
}
