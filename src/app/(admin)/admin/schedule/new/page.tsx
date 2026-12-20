import { PageHeader, Card, CardBody, ErrorState } from "@/components/ui";
import { EventForm } from "@/components/schedule/event-form";
import { listTeams, listVenues } from "@/lib/sportsops/data";
import { teamTrainingEnds } from "@/lib/attendance/data";
import { dayKey, isDayKey } from "@/lib/sportsops/time";
import { getLocaleContext, getTranslations } from "@/lib/i18n/server";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("adminSchedule.newEventTitle") };
}

export default async function NewEventPage({ searchParams }: { searchParams: Promise<{ team?: string; date?: string }> }) {
  const sp = await searchParams;
  const [teams, venues, t] = await Promise.all([listTeams(), listVenues(), getTranslations()]);
  const error = teams.error ?? venues.error;
  if (error) return <div className="animate-fade-up"><PageHeader title={t("adminSchedule.newEventTitle")} /><ErrorState message={error} /></div>;
  const ends = await teamTrainingEnds(teams.data!.map((t) => ({ id: t.id, seasonId: t.seasonId })));
  const teamId = teams.data!.some((t) => t.id === sp.team) ? sp.team! : "";
  return (
    <div className="animate-fade-up max-w-2xl">
      <PageHeader title={t("adminSchedule.newEventTitle")} description={t("adminSchedule.newEventDescription")} />
      <Card><CardBody>
        <EventForm returnTo="/admin/schedule" canCreateVenue
          initial={{ teamId, date: isDayKey(sp.date) ? sp.date : dayKey(new Date(), (await getLocaleContext()).timeZone) }}
          teams={teams.data!.map((t) => ({ id: t.id, name: t.name, trainingEndsOn: ends.get(t.id) ?? null }))}
          venues={venues.data!.filter((v) => v.isActive).map((v) => ({ id: v.id, name: v.name, spaces: v.spaces }))} />
      </CardBody></Card>
    </div>
  );
}
