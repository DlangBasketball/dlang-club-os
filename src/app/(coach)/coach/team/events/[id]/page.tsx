import Link from "next/link";
import { notFound } from "next/navigation";
import { ChevronLeft, NotebookPen, Pencil } from "lucide-react";
import { getI18n } from "@/lib/i18n/server";
import { EventCancelNote, EventPlaceView } from "@/components/schedule/event-place";
import { PageHeader, Card, CardHeader, CardTitle, CardBody, Badge, ErrorState } from "@/components/ui";
import { EventStatusControl, ResultForm, RsvpButtons } from "@/components/schedule/event-controls";
import { getEvent, getMyCoachTeams } from "@/lib/sportsops/data";
import { eventTitle, eventTone, eventTypeLabel, rsvpLabel } from "@/lib/sportsops/labels";
import { fmtRange } from "@/lib/sportsops/time";
import { RequestAccessPanel } from "@/components/attendance/coach/request-access";
import { getMySessionAccess } from "@/lib/attendance/coach-data";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("coachTeam.event") };
}

export default async function CoachEventPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const [ev, mine, { t, ctx }] = await Promise.all([getEvent(id), getMyCoachTeams(), getI18n()]);
  if (ev.error !== null) return <div className="animate-fade-up"><PageHeader title={t("coachTeam.event")} /><ErrorState message={ev.error} /></div>;
  const e = ev.data;
  if (!e) notFound();
  const manages = !!e.teamId && (mine.data ?? []).some((t) => t.id === e.teamId);
  const isGame = e.type === "game" || e.type === "tournament";
  const open = e.status !== "cancelled" && e.status !== "completed" && Date.parse(e.endsAt) > Date.now();
  // Another team's event: the coach may offer to stand in (admin confirms).
  const access = !manages && open && e.teamId ? await getMySessionAccess(e.id) : null;
  const tally = { going: 0, maybe: 0, not_going: 0, none: 0 };
  for (const r of e.rsvps) tally[r.status ?? "none"] += 1;

  return (
    <div className="animate-fade-up space-y-5">
      <Link href={e.teamId ? `/coach/team?team=${e.teamId}` : "/coach/team"} className="inline-flex items-center gap-1 text-xs text-ink-3 hover:text-ink"><ChevronLeft className="h-3.5 w-3.5" /> {t("nav.myTeam")}</Link>
      <PageHeader title={eventTitle({ ...e, home_away: e.homeAway }, t)} description={fmtRange(e.startsAt, e.endsAt, undefined, ctx.intlLocale)} />
      <div className="flex flex-wrap items-center gap-2">
        <Badge tone={eventTone(e.type)}>{eventTypeLabel(e.type, t)}</Badge>
        <EventPlaceView e={e} withMap className="text-sm text-ink-2" iconClassName="h-3.5 w-3.5" />
        {manages && <span className="ml-auto"><EventStatusControl eventId={e.id} status={e.status} seriesId={e.seriesId} /></span>}
      </div>
      {manages && (
        <div className="flex flex-wrap items-center gap-4">
          <Link href={`/coach/lesson-plans/event/${e.id}`} className="inline-flex items-center gap-1.5 text-sm text-brand-primary hover:underline">
            <NotebookPen className="h-4 w-4" /> {t("staff.dashboard.lessonPlan")}
          </Link>
          <Link href={`/coach/team/events/${e.id}/edit`} className="inline-flex items-center gap-1.5 text-sm text-brand-primary hover:underline">
            <Pencil className="h-4 w-4" aria-hidden /> {t("weeklySchedule.editEvent")}
          </Link>
        </div>
      )}
      {!manages && e.teamId && open && (
        <RequestAccessPanel eventId={e.id} access={access} cancelled={false} variant="cover" runHref={`/coach/trainings/${e.id}`} />
      )}
      {e.status === "cancelled" && <EventCancelNote reason={e.cancelReason} />}
      {e.notes && <p className="whitespace-pre-wrap text-sm text-ink-2">{e.notes}</p>}

      <Card>
        <CardHeader>
          <CardTitle>{t("rsvpButtons.group")}</CardTitle>
          <span className="text-xs text-ink-3 tnum"><span className="text-success">{t("coachTeam.tallyGoing", { count: tally.going })}</span> · {t("coachTeam.tallyMaybe", { count: tally.maybe })} · {t("coachTeam.tallyOut", { count: tally.not_going })} · {t("coachTeam.tallyNone", { count: tally.none })}</span>
        </CardHeader>
        <CardBody className="space-y-2.5">
          {e.rsvps.length === 0 && <p className="text-sm text-ink-3">{t("coachTeam.noRoster")}</p>}
          {e.rsvps.map((r) => (
            <div key={r.athleteId} className="flex flex-wrap items-center justify-between gap-2 border-b border-line-soft pb-2 last:border-0">
              <div><span className="font-mono text-xs text-ink-3">{r.jerseyNumber ?? ""}</span> <span className="text-sm text-ink">{r.name}</span>{r.note && <p className="text-xs text-ink-3">“{r.note}”</p>}</div>
              {manages && open ? <RsvpButtons eventId={e.id} athleteId={r.athleteId} current={r.status} compact />
                : <Badge tone={r.status === "going" ? "success" : r.status === "not_going" ? "danger" : r.status === "maybe" ? "warning" : "neutral"}>{r.status ? rsvpLabel(r.status, t) : t("coachTeam.noReply")}</Badge>}
            </div>
          ))}
        </CardBody>
      </Card>

      {isGame && (
        <Card>
          <CardHeader><CardTitle>{t("coachTeam.result")}</CardTitle></CardHeader>
          <CardBody>
            {manages ? <ResultForm eventId={e.id} scoreFor={e.result?.scoreFor} scoreAgainst={e.result?.scoreAgainst} notes={e.resultNotes} />
              : e.result ? <p className="text-2xl font-semibold tnum">{e.result.scoreFor} – {e.result.scoreAgainst}</p> : <p className="text-sm text-ink-3">{t("coachTeam.notRecorded")}</p>}
          </CardBody>
        </Card>
      )}
    </div>
  );
}
