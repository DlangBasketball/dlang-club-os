import { CalendarDays } from "lucide-react";
import { EventCancelNote, EventPlaceView } from "@/components/schedule/event-place";
import Link from "next/link";
import { PageHeader, Card, CardBody, Badge, EmptyState, ErrorState } from "@/components/ui";
import { RsvpPills } from "@/components/athletic/rsvp-pills";
import { DateBadge } from "@/components/athletic/date-badge";
import { EventRow } from "@/components/athletic/event-row";
import { cn } from "@/lib/utils";
import { getChildrenSchedule } from "@/lib/sportsops/data";
import { eventTitle, eventTone, eventTypeLabel } from "@/lib/sportsops/labels";
import { fmtTime } from "@/lib/sportsops/time";
import { LessonPlanReadOnly } from "@/components/staff/lesson-plan";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { lessonPlanAttachmentUrls, lessonPlansFor, type LessonPlanView } from "@/lib/staff/data";
import { athleteFilterFor } from "@/lib/participants/my-athletes";
import { AthleteFilterBar } from "@/components/participants/athlete-filter-bar";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("myAthletes.pages.schedule.title") };
}

/**
 * Upcoming trainings and games of the family's athletes. Default: the active
 * athlete of the switcher (an event shows only that athlete's reply line);
 * "All" shows every child.
 */
export default async function ParentSchedulePage({ searchParams }: { searchParams: Promise<{ athlete?: string; type?: string }> }) {
  const sp = await searchParams;
  // ?type=game: games and tournaments only (the "All games" link of the home GAMES card).
  const gamesOnly = sp.type === "game";
  const [res, { t, f, ctx }, filter] = await Promise.all([getChildrenSchedule(), getI18n(), athleteFilterFor(sp.athlete, { allowAll: true })]);
  const loc = ctx.intlLocale;
  if (res.error !== null) return <div className="animate-fade-up"><PageHeader title={t("myAthletes.pages.schedule.title")} /><ErrorState message={res.error} /></div>;
  const { hasTeams } = res.data;
  const byAthlete = filter.mode === "all" ? res.data.events
    : res.data.events.map((e) => ({ ...e, children: e.children.filter((c) => c.athleteId === filter.athleteId) })).filter((e) => e.children.length > 0);
  const events = gamesOnly ? byAthlete.filter((e) => e.type === "game" || e.type === "tournament") : byAthlete;
  const typeHref = (games: boolean) => {
    const q = new URLSearchParams();
    if (sp.athlete) q.set("athlete", sp.athlete);
    if (games) q.set("type", "game");
    const s = q.toString();
    return s ? `/parent/schedule?${s}` : "/parent/schedule";
  };
  // Lesson plans the coaches shared with parents (RLS: own children's events only).
  const me = await getSessionUser();
  const plans: Map<string, LessonPlanView> = me?.orgId ? await lessonPlansFor(me.orgId, { eventIds: events.map((e) => e.id) }) : new Map();
  const planUrls = await lessonPlanAttachmentUrls(Array.from(plans.values()).map((p) => p.attachmentPath));
  const needsReply = events.filter((e) => e.status === "scheduled" && e.children.some((c) => !c.rsvp)).length;

  return (
    <div className="animate-fade-up space-y-5">
      <PageHeader title={t("myAthletes.pages.schedule.title")}
        description={needsReply ? t("myAthletes.pages.schedule.needsReply", { count: needsReply }) : t("myAthletes.pages.schedule.description")} />
      <AthleteFilterBar athletes={filter.athletes} filter={filter} basePath="/parent/schedule" t={t} />
      <nav aria-label={t("athletic.games.title")} className="flex gap-2">
        {[{ games: false, label: t("athletic.schedule.allEvents") }, { games: true, label: t("athletic.schedule.gamesOnly") }].map((o) => (
          <Link key={String(o.games)} href={typeHref(o.games)} aria-current={gamesOnly === o.games ? "page" : undefined}
            className={cn("touch-target inline-flex items-center rounded-full border px-4 text-sm font-bold transition-colors",
              gamesOnly === o.games ? "border-text bg-text text-bg" : "border-border bg-surface text-text-secondary hover:text-text")}>
            {o.label}
          </Link>
        ))}
      </nav>
      {events.length === 0 ? (
        <EmptyState icon={<CalendarDays className="h-5 w-5" />} title={hasTeams ? t("myAthletes.pages.schedule.emptyTitle") : t("myAthletes.pages.schedule.noTeamTitle")}
          description={hasTeams ? t("myAthletes.pages.schedule.emptyHint") : t("myAthletes.pages.schedule.noTeamHint")} />
      ) : (
        <div className="space-y-3">
          {events.map((e, i) => {
            const closed = e.status === "cancelled" || e.status === "completed";
            return (
              <Card key={e.id} className={e.status === "cancelled" ? "opacity-60" : undefined} style={e.teamColor ? { borderLeft: `3px solid ${e.teamColor}` } : undefined}>
                <CardBody className="space-y-3">
                  <EventRow
                    badge={<DateBadge date={e.startsAt} locale={loc} timeZone={f.timeZone} tone={i === 0 && !closed ? "brand" : "muted"} />}
                    title={eventTitle({ ...e, home_away: e.homeAway }, t)}
                    meta={[`${fmtTime(e.startsAt, undefined, loc)}–${fmtTime(e.endsAt, undefined, loc)}`, e.teamName].filter(Boolean).join(" · ")}
                    muted={e.status === "cancelled"}
                  >
                    <div className="text-xs text-text-muted"><EventPlaceView e={e} withMap /></div>
                    <div className="flex flex-wrap gap-1.5">
                      <Badge tone={eventTone(e.type)}>{t.dynamic(`staff.calendar.eventTypes.${e.type}`, undefined, eventTypeLabel(e.type))}</Badge>
                      {e.status !== "scheduled" && <Badge tone={e.status === "cancelled" ? "danger" : "warning"}>{e.status === "cancelled" ? t("familyAttendance.upcoming.cancelled") : e.status === "postponed" ? t("familyAttendance.upcoming.postponed") : t.dynamic(`rsvpButtons.status.${e.status}`, undefined, e.status)}</Badge>}
                    </div>
                  </EventRow>
                  {e.status === "cancelled" && <EventCancelNote reason={e.cancelReason} />}
                  {e.notes && <p className="whitespace-pre-wrap text-sm text-ink-2">{e.notes}</p>}
                  {(() => {
                    const plan = plans.get(e.id);
                    if (!plan?.sharedWithParents) return null;
                    return (
                      <details className="rounded border border-line-soft p-3">
                        <summary className="cursor-pointer text-sm font-medium text-ink">{t("staff.lessonPlans.sharedPlan")}</summary>
                        <div className="mt-2">
                          <LessonPlanReadOnly plan={plan} attachmentUrl={plan.attachmentPath ? planUrls.get(plan.attachmentPath) ?? null : null} />
                        </div>
                      </details>
                    );
                  })()}
                  {!closed && (
                    <div className="space-y-4 border-t border-line-soft pt-3">
                      {e.children.map((c) => <RsvpPills key={c.athleteId} eventId={e.id} athleteId={c.athleteId} current={c.rsvp} label={c.name} />)}
                    </div>
                  )}
                </CardBody>
              </Card>
            );
          })}
        </div>
      )}
    </div>
  );
}
