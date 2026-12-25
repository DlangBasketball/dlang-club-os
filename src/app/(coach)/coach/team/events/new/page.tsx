import { getLocaleContext, getTranslations } from "@/lib/i18n/server";
import { PageHeader, Card, CardBody, EmptyState, ErrorState } from "@/components/ui";
import { EventForm } from "@/components/schedule/event-form";
import { getMyCoachTeams, listVenues } from "@/lib/sportsops/data";
import { teamTrainingEnds } from "@/lib/attendance/data";
import { dayKey } from "@/lib/sportsops/time";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("coachTeam.newEvent") };
}

export default async function CoachNewEventPage({ searchParams }: { searchParams: Promise<{ team?: string }> }) {
  const sp = await searchParams;
  const t = await getTranslations();
  const [teams, venues] = await Promise.all([getMyCoachTeams(), listVenues()]);
  const error = teams.error ?? venues.error;
  if (error) return <div className="animate-fade-up"><PageHeader title={t("coachTeam.newEvent")} /><ErrorState message={error} /></div>;
  if (!teams.data!.length) return <div className="animate-fade-up"><PageHeader title={t("coachTeam.newEvent")} /><EmptyState title={t("coachTeam.noTeamTitle")} /></div>;
  const ends = await teamTrainingEnds(teams.data!.map((t) => ({ id: t.id, seasonId: t.seasonId })));
  const teamId = teams.data!.find((t) => t.id === sp.team)?.id ?? teams.data![0].id;
  return (
    <div className="animate-fade-up max-w-2xl">
      <PageHeader title={t("coachTeam.newEvent")} />
      <Card><CardBody>
        <EventForm returnTo={`/coach/team?team=${teamId}`} lockTeam={teams.data!.length === 1} allowClubWide={false}
          initial={{ teamId, date: dayKey(new Date(), (await getLocaleContext()).timeZone) }}
          teams={teams.data!.map((t) => ({ id: t.id, name: t.name, trainingEndsOn: ends.get(t.id) ?? null }))}
          venues={venues.data!.filter((v) => v.isActive).map((v) => ({ id: v.id, name: v.name, spaces: v.spaces }))} />
      </CardBody></Card>
    </div>
  );
}
