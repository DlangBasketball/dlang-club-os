import { notFound } from "next/navigation";
import { PageHeader, Card, CardBody, ErrorState } from "@/components/ui";
import { EventForm } from "@/components/schedule/event-form";
import { getEvent, listTeams, listVenues } from "@/lib/sportsops/data";
import { localParts } from "@/lib/sportsops/time";
import { getLocaleContext } from "@/lib/i18n/server";

export const metadata = { title: "Edit event" };

export default async function EditEventPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const [ev, teams, venues] = await Promise.all([getEvent(id), listTeams({ includeInactive: true }), listVenues()]);
  const error = ev.error ?? teams.error ?? venues.error;
  if (error) return <div className="animate-fade-up"><PageHeader title="Edit event" /><ErrorState message={error} /></div>;
  const e = ev.data;
  if (!e) notFound();
  // The club's own time zone (org settings), same as EventForm (SCALE-17).
  const { timeZone } = await getLocaleContext();
  const s = localParts(e.startsAt, timeZone);
  const en = localParts(e.endsAt, timeZone);
  return (
    <div className="animate-fade-up max-w-2xl">
      <PageHeader title="Edit event" />
      <Card><CardBody>
        <EventForm eventId={e.id} seriesId={e.seriesId} canCreateVenue returnTo={`/admin/schedule/${e.id}`}
          initial={{
            teamId: e.teamId ?? "", type: e.type, title: e.title ?? "", venueId: e.venueId ?? "", spaceId: e.spaceId ?? "",
            locationText: e.locationText ?? "", locationName: e.locationName ?? "", date: s.date, start: s.time, end: en.time, opponent: e.opponent ?? "",
            homeAway: e.homeAway ?? "", notes: e.notes ?? "", status: e.status,
          }}
          teams={teams.data!.map((t) => ({ id: t.id, name: t.name }))}
          venues={venues.data!.filter((v) => v.isActive || v.id === e.venueId).map((v) => ({ id: v.id, name: v.name, spaces: v.spaces }))} />
      </CardBody></Card>
    </div>
  );
}
