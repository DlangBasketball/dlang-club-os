import Link from "next/link";
import { notFound } from "next/navigation";
import { ChevronLeft } from "lucide-react";
import { Card, CardBody, ErrorState, PageHeader } from "@/components/ui";
import { EventForm } from "@/components/schedule/event-form";
import { getEvent, getMyCoachTeams, listVenues } from "@/lib/sportsops/data";
import { localParts } from "@/lib/sportsops/time";
import { getLocaleContext, getTranslations } from "@/lib/i18n/server";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("weeklySchedule.editEvent") };
}

/** Coaches edit time, place and details of their own team's events (RLS: events_write = coach of the team). */
export default async function CoachEditEventPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const [ev, teams, venues, t] = await Promise.all([getEvent(id), getMyCoachTeams(), listVenues(), getTranslations()]);
  const error = ev.error ?? teams.error ?? venues.error;
  if (error) return <div className="animate-fade-up"><PageHeader title={t("weeklySchedule.editEvent")} /><ErrorState message={error} /></div>;
  const e = ev.data;
  if (!e || !e.teamId || !(teams.data ?? []).some((x) => x.id === e.teamId)) notFound();
  // The club's own time zone (org settings), same as EventForm (SCALE-17).
  const { timeZone } = await getLocaleContext();
  const s = localParts(e.startsAt, timeZone);
  const en = localParts(e.endsAt, timeZone);
  return (
    <div className="animate-fade-up max-w-2xl space-y-4">
      <Link href={`/coach/team/events/${e.id}`} className="inline-flex items-center gap-1 text-xs text-text-muted hover:text-text"><ChevronLeft className="h-3.5 w-3.5" aria-hidden /> {t("common.back")}</Link>
      <PageHeader title={t("weeklySchedule.editEvent")} />
      <Card><CardBody>
        <EventForm eventId={e.id} seriesId={e.seriesId} returnTo={`/coach/team/events/${e.id}`} allowClubWide={false}
          lockTeam={(teams.data ?? []).length === 1}
          initial={{
            teamId: e.teamId, type: e.type, title: e.title ?? "", venueId: e.venueId ?? "", spaceId: e.spaceId ?? "",
            locationText: e.locationText ?? "", locationName: e.locationName ?? "", date: s.date, start: s.time, end: en.time, opponent: e.opponent ?? "",
            homeAway: e.homeAway ?? "", notes: e.notes ?? "", status: e.status,
          }}
          teams={(teams.data ?? []).map((x) => ({ id: x.id, name: x.name }))}
          venues={venues.data!.filter((v) => v.isActive || v.id === e.venueId).map((v) => ({ id: v.id, name: v.name, spaces: v.spaces }))} />
      </CardBody></Card>
    </div>
  );
}
