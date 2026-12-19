import { CalendarDays } from "lucide-react";
import { EventCancelNote, EventPlaceView } from "@/components/schedule/event-place";
import { PageHeader, Card, CardBody, Badge, EmptyState, ErrorState } from "@/components/ui";
import { RsvpButtons } from "@/components/schedule/event-controls";
import { getChildrenSchedule } from "@/lib/sportsops/data";
import { eventTitle, eventTone, eventTypeLabel } from "@/lib/sportsops/labels";
import { dayKey, fmtDayKey, fmtTime } from "@/lib/sportsops/time";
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
export default async function ParentSchedulePage({ searchParams }: { searchParams: Promise<{ athlete?: string }> }) {
  const sp = await searchParams;
  const [res, { t, ctx }, filter] = await Promise.all([getChildrenSchedule(), getI18n(), athleteFilterFor(sp.athlete, { allowAll: true })]);
  const loc = ctx.intlLocale;
  if (res.error !== null) return <div className="animate-fade-up"><PageHeader title={t("myAthletes.pages.schedule.title")} /><ErrorState message={res.error} /></div>;
  const { hasTeams } = res.data;
  const events = filter.mode === "all" ? res.data.events
    : res.data.events.map((e) => ({ ...e, children: e.children.filter((c) => c.athleteId === filter.athleteId) })).filter((e) => e.children.length > 0);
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
      {events.length === 0 ? (
        <EmptyState icon={<CalendarDays className="h-5 w-5" />} title={hasTeams ? t("myAthletes.pages.schedule.emptyTitle") : t("myAthletes.pages.schedule.noTeamTitle")}
          description={hasTeams ? t("myAthletes.pages.schedule.emptyHint") : t("myAthletes.pages.schedule.noTeamHint")} />
      ) : (
        <div className="space-y-3">
          {events.map((e) => {
            const closed = e.status === "cancelled" || e.status === "completed";
            return (
              <Card key={e.id} className={e.status === "cancelled" ? "opacity-60" : undefined} style={e.teamColor ? { borderLeft: `3px solid ${e.teamColor}` } : undefined}>
                <CardBody className="space-y-3">
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <div>
                      <div className="text-xs font-medium uppercase tracking-wide text-ink-3">{fmtDayKey(dayKey(e.startsAt), loc)} · {fmtTime(e.startsAt, undefined, loc)}–{fmtTime(e.endsAt, undefined, loc)}</div>
                      {e.teamName && <div className="mt-0.5 text-xs font-medium text-ink-2">{e.teamName}</div>}
                      <div className="mt-0.5 font-semibold text-ink">{eventTitle({ ...e, home_away: e.homeAway }, t)}</div>
                      <div className="mt-0.5 text-xs text-ink-3"><EventPlaceView e={e} withMap /></div>
                    </div>
                    <div className="flex gap-1.5">
                      <Badge tone={eventTone(e.type)}>{t.dynamic(`staff.calendar.eventTypes.${e.type}`, undefined, eventTypeLabel(e.type))}</Badge>
                      {e.status !== "scheduled" && <Badge tone={e.status === "cancelled" ? "danger" : "warning"}>{e.status === "cancelled" ? t("familyAttendance.upcoming.cancelled") : e.status === "postponed" ? t("familyAttendance.upcoming.postponed") : t.dynamic(`rsvpButtons.status.${e.status}`, undefined, e.status)}</Badge>}
                    </div>
                  </div>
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
                    <div className="space-y-2 border-t border-line-soft pt-3">
                      {e.children.map((c) => <RsvpButtons key={c.athleteId} eventId={e.id} athleteId={c.athleteId} current={c.rsvp} label={c.name} />)}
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
