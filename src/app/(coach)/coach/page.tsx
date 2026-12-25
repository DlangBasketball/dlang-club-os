import Link from "next/link";
import { Bell, MessageSquare, CalendarPlus, CalendarRange, CalendarDays, CalendarClock, CheckSquare, ChevronRight, ClipboardCheck, ClipboardList, MapPin, NotebookPen, Timer } from "lucide-react";
import { Card, CardBody, Badge, EmptyState, statusTone } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { DateBadge } from "@/components/athletic/date-badge";
import { EventRow, EventList } from "@/components/athletic/event-row";
import { ClockWidget } from "@/components/staff/clock-widget";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { getNavNotifications } from "@/lib/data/notifications";
import { listCoachSessions } from "@/lib/data/coach-sessions";
import { staffDb } from "@/lib/staff/db";
import { getMyClockState, lessonPlansFor } from "@/lib/staff/data";
import { addDayKey, zonedDayKey } from "@/lib/staff/hours";
import { loadCalendarItems, resolveScope } from "@/lib/calendar/data";
import { groupByDay, type CalendarItem } from "@/lib/calendar/aggregate";
import { COACH_EVALUATIONS_HREF } from "@/lib/staff/features";
import { Suspense } from "react";
import { NeedsYouCard } from "@/components/teams/needs-you-card";
import { HomeHeader, dayLabel } from "@/components/athletic/home-header";
import { getReplyCounts } from "@/lib/sportsops/reply-counts";
import { OfflinePrecache } from "@/components/attendance/offline/offline-precache";
import { SyncChip } from "@/components/attendance/offline/sync-chip";
import { isOfflineSnapshotRequest } from "@/lib/attendance/offline/snapshot-server";
import { OFFLINE_SNAPSHOT_MARKER } from "@/lib/attendance/offline/snapshot";

/**
 * Employee dashboard (coach app home): clock-in, today's classes with the
 * roll-call and lesson-plan shortcuts, the next days, notifications and links
 * to the calendar and roll-call history.
 */
export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("staff.dashboard.title") };
}

/** Team event types that keep an attendance sheet. */
const SHEET_SUBTYPES = new Set(["training", "game", "tournament"]);

export default async function CoachHomePage() {
  const [{ t, f, ctx }, me] = await Promise.all([getI18n(), getSessionUser()]);
  if (!me?.orgId) return null;
  const tz = f.timeZone;
  const today = zonedDayKey(new Date(), tz);
  const db = await staffDb();
  const scope = await resolveScope(db, me.orgId, me.id, "coach");
  // Offline copy (N20): no notifications, no "needs you" list.
  const snapshot = await isOfflineSnapshotRequest();
  const [items, clock, sessions, notifs] = await Promise.all([
    loadCalendarItems(db, scope, { from: today, to: addDayKey(today, 6), timeZone: tz }, t).catch(() => [] as CalendarItem[]),
    getMyClockState(me.orgId, me.id, tz),
    listCoachSessions({ todayOnly: true }),
    snapshot ? Promise.resolve({ items: [], unread: 0 }) : getNavNotifications(),
  ]);
  const days = groupByDay(items, today, addDayKey(today, 6), tz);
  const todays = (days.get(today) ?? []).filter((i) => i.kind !== "shift");
  const upcoming = Array.from(days.entries()).filter(([d]) => d !== today).flatMap(([, list]) => list).filter((i) => i.kind !== "shift" && i.kind !== "club_event").slice(0, 6);
  const attendance = new Map((sessions.data ?? []).map((s) => [s.programSessionId, s.attendanceStatus]));
  const plans = await lessonPlansFor(me.orgId, {
    sessionIds: todays.filter((i) => i.kind === "session").map((i) => i.sourceId),
    eventIds: todays.filter((i) => i.kind === "team_event").map((i) => i.sourceId),
  });
  const first = me.fullName?.split(" ")[0];
  const open = clock.data?.open ?? null;
  /** Where the roll call for a calendar item lives (null = nothing to take). */
  const rollCallHref = (i: CalendarItem) => {
    const booked = i.kind === "team_event" && !!i.bookedSessionId;
    // Team trainings, games and tournaments take the team attendance sheet (it shows "request access" when needed).
    const sheet = booked || (i.kind === "team_event" && SHEET_SUBTYPES.has(i.subtype ?? ""));
    return sheet ? `/coach/trainings/${i.sourceId}/attendance`
      : i.kind === "session" ? `/coach/attendance/${i.sourceId}` : null;
  };
  // Hero: the next thing the coach runs (today first, else the coming days).
  const hero = [...todays, ...upcoming].find((i) => i.status !== "cancelled" && (i.kind === "session" || i.kind === "team_event")) ?? null;
  const heroIsToday = !!hero && todays.includes(hero);
  const counts = hero && hero.kind === "team_event" && !hero.bookedSessionId ? await getReplyCounts(hero.sourceId, hero.teamId) : null;
  /** Team sheets of today and tomorrow, kept on the device for offline roll calls. */
  const sheetEventId = (i: CalendarItem) => {
    const href = i.status !== "cancelled" ? rollCallHref(i) : null;
    return href && href.startsWith("/coach/trainings/") ? i.sourceId : null;
  };
  const offlineSheets = [...(days.get(today) ?? []), ...(days.get(addDayKey(today, 1)) ?? [])]
    .map(sheetEventId).filter((id): id is string => !!id);
  const offlinePaths = ["/coach", ...Array.from(new Set(offlineSheets)).slice(0, 12).map((id) => `/coach/trainings/${id}/attendance`)];
  const heroHref = hero ? rollCallHref(hero) ?? (hero.kind === "team_event" ? `/coach/team/events/${hero.sourceId}` : hero.href) ?? "/coach/calendar" : null;

  const links = [
    { href: "/coach/trainings", icon: ClipboardCheck, title: t("nav.todaysTrainings"), hint: t("coachTrainings.homeHint") },
    { href: "/coach/calendar", icon: CalendarDays, title: t("staff.dashboard.calendar"), hint: t("staff.dashboard.calendarHint") },
    { href: "/coach/roll-calls", icon: ClipboardCheck, title: t("staff.dashboard.rollCalls"), hint: t("staff.dashboard.rollCallsHint") },
    ...(COACH_EVALUATIONS_HREF ? [{ href: COACH_EVALUATIONS_HREF, icon: ClipboardList, title: t("staff.dashboard.evaluations"), hint: t("staff.dashboard.evaluationsHint") }] : []),
    { href: "/coach/attendance", icon: CheckSquare, title: t("staff.dashboard.allSessions"), hint: t("staff.dashboard.allSessionsHint") },
  ];

  return (
    <div className="animate-fade-up space-y-5" {...(snapshot ? { [OFFLINE_SNAPSHOT_MARKER]: "home", "data-snapshot-at": new Date().toISOString() } : {})}>
      {!snapshot && <OfflinePrecache userId={me.id} paths={offlinePaths} />}
      <HomeHeader eyebrow={dayLabel(new Date(), ctx.intlLocale, tz)} title={first ? t("staff.dashboard.greeting", { name: first }) : t("staff.dashboard.greetingAnon")} />

      {hero && heroHref && (
        <section aria-label={t("coachHome.nextUp")} className="card-hero space-y-4 p-5">
          <div className="flex items-center gap-3.5">
            <DateBadge date={hero.start} locale={ctx.intlLocale} timeZone={tz} tone="brand" className="h-16 w-16" />
            <div className="min-w-0 flex-1">
              <div className="flex flex-wrap items-center gap-2">
                <p className="athletic-eyebrow">{heroIsToday ? t("staff.dashboard.today") : t("coachHome.nextUp")}</p>
                <span className={heroIsToday ? "pill-tag pill-tag-solid" : "pill-tag"}>{t.dynamic(`staff.calendar.kinds.${hero.kind}`)}</span>
              </div>
              <h2 className="athletic-title mt-1.5 line-clamp-2 text-[34px] text-text">{hero.title}</h2>
            </div>
          </div>
          <p className="flex flex-wrap items-center gap-x-4 gap-y-1 text-sm font-medium text-text-secondary">
            <span className="tnum inline-flex items-center gap-1.5"><CalendarClock className="h-4 w-4" aria-hidden />{hero.allDay ? t("staff.calendar.allDay") : `${f.time(hero.start)}–${f.time(hero.end)}`}</span>
            {hero.location && <span className="inline-flex items-center gap-1.5"><MapPin className="h-4 w-4" aria-hidden />{hero.location}</span>}
          </p>
          {counts && (
            <dl className="grid grid-cols-3 gap-2">
              <div><dt className="sr-only">{t("rsvpButtons.going")}</dt><dd className="athletic-num text-[36px] text-success">{counts.going}</dd><p className="text-xs text-text-secondary">{t("rsvpButtons.going")}</p></div>
              <div><dt className="sr-only">{t("rsvpButtons.notGoing")}</dt><dd className="athletic-num text-[36px] text-danger">{counts.out}</dd><p className="text-xs text-text-secondary">{t("rsvpButtons.notGoing")}</p></div>
              <div><dt className="sr-only">{t("coachHome.noReply")}</dt><dd className="athletic-num text-[36px] text-text-muted">{counts.noReply + counts.maybe}</dd><p className="text-xs text-text-secondary">{t("coachHome.noReply")}</p></div>
            </dl>
          )}
          {sheetEventId(hero) && <SyncChip userId={me.id} eventId={hero.sourceId} />}
          <Link href={heroHref} className={heroIsToday ? "btn-pill btn-pill-brand min-h-[3.75rem] w-full text-lg" : "btn-pill btn-pill-solid w-full"}>
            <CheckSquare className="h-5 w-5" aria-hidden /> {heroIsToday && rollCallHref(hero) ? t("coachHome.takeAttendance") : t("coachHome.open")}
          </Link>
        </section>
      )}

      <div className="space-y-2">
        <Link href="/coach/team/weekly" className="btn-pill btn-pill-brand w-full"><CalendarRange className="h-5 w-5" aria-hidden /> {t("coachHome.schedulePractice")}</Link>
        <div className="grid grid-cols-2 gap-2">
          <Link href="/coach/team/events/new" className="btn-pill btn-pill-outline"><CalendarPlus className="h-4 w-4" aria-hidden /> {t("coachHome.addEvent")}</Link>
          <Link href="/coach/messages" className="btn-pill btn-pill-outline"><MessageSquare className="h-4 w-4" aria-hidden /> {t("coachHome.messageTeam")}</Link>
        </div>
      </div>
      {!snapshot && <Suspense fallback={null}><NeedsYouCard href="/coach/approvals#needs-you" /></Suspense>}

      <SectionCard title={t("staff.dashboard.clockCard")} icon={<Timer />} link={{ href: "/coach/clock", label: t("staff.dashboard.openClock") }}>
        {(clock.data?.missed.length ?? 0) > 0 && (
          <p role="alert" className="mb-3 text-sm text-warning">{t("staff.clock.missedTitle")}</p>
        )}
        <ClockWidget compact venues={[]}
          open={open ? { clockInAt: open.clockInAt, breaks: open.breaks, linkedTitle: open.linkedTitle, venueName: open.venueName } : null} />
      </SectionCard>

      <SectionCard title={t("staff.dashboard.today")} link={{ href: "/coach/calendar", label: t("staff.dashboard.calendar") }}>
        {todays.length === 0 ? (
          <EmptyState icon={<CalendarClock />} title={t("staff.dashboard.noToday")} />
        ) : (
          <EventList>
            {todays.map((i) => {
              // A booked private / group session: attendance on the trainings sheet (roster = its bookings).
              const booked = i.kind === "team_event" && !!i.bookedSessionId;
              const rollCall = rollCallHref(i);
              const planKind = booked ? null : i.kind === "session" ? "session" : i.kind === "team_event" ? "event" : null;
              const status = i.kind === "session" ? attendance.get(i.sourceId) : undefined;
              const hasPlan = plans.has(i.sourceId);
              const cancelled = i.status === "cancelled";
              return (
                <li key={i.id}>
                  <EventRow
                    badge={<DateBadge date={i.start} locale={ctx.intlLocale} timeZone={tz} tone={cancelled ? "muted" : "brand"} />}
                    title={i.title}
                    href={i.href ?? undefined}
                    muted={cancelled}
                    meta={<>
                      <span className="tnum">{i.allDay ? t("staff.calendar.allDay") : `${f.time(i.start)}–${f.time(i.end)}`}</span>
                      {i.location ? ` · ${i.location}` : ""}
                      {` · ${booked ? t("bookingPortal.bookedSession") : t.dynamic(`staff.calendar.kinds.${i.kind}`)}`}
                    </>}
                    action={status ? <Badge tone={statusTone(status === "not_started" ? "open" : status)}>{t.dynamic(`staff.dashboard.attendance.${status}`)}</Badge>
                      : sheetEventId(i) ? <SyncChip userId={me.id} eventId={i.sourceId} /> : undefined}
                  >
                    {!cancelled && (rollCall || planKind) && (
                      <div className="grid grid-cols-1 gap-2 min-[420px]:grid-cols-2">
                        {rollCall && (
                          <Link href={rollCall} className={planKind ? "btn-pill btn-pill-brand btn-pill-sm whitespace-nowrap" : "btn-pill btn-pill-brand btn-pill-sm whitespace-nowrap min-[420px]:col-span-2"}>
                            <CheckSquare className="h-4 w-4" aria-hidden /> {t("coachHome.takeAttendance")}
                          </Link>
                        )}
                        {planKind && (
                          <Link href={`/coach/lesson-plans/${planKind}/${i.sourceId}`} className={rollCall ? "btn-pill btn-pill-outline btn-pill-sm whitespace-nowrap" : "btn-pill btn-pill-outline btn-pill-sm whitespace-nowrap min-[420px]:col-span-2"}>
                            <NotebookPen className="h-4 w-4" aria-hidden /> {hasPlan ? t("staff.dashboard.lessonPlan") : t("staff.dashboard.lessonPlanAdd")}
                          </Link>
                        )}
                      </div>
                    )}
                  </EventRow>
                </li>
              );
            })}
          </EventList>
        )}
      </SectionCard>

      {upcoming.length > 0 && (
        <SectionCard title={t("staff.dashboard.upcoming")} link={{ href: "/coach/calendar", label: t("staff.dashboard.calendar") }}>
          <EventList>
            {upcoming.map((i) => (
              <li key={i.id}>
                <EventRow
                  badge={<DateBadge date={i.start} locale={ctx.intlLocale} timeZone={tz} />}
                  title={i.title}
                  href={i.href ?? "/coach/calendar"}
                  muted={i.status === "cancelled"}
                  meta={<>
                    <span className="tnum">{i.allDay ? t("staff.calendar.allDay") : `${f.time(i.start)}–${f.time(i.end)}`}</span>
                    {i.location ? ` · ${i.location}` : ""}
                  </>}
                />
              </li>
            ))}
          </EventList>
        </SectionCard>
      )}

      <div className="grid gap-3 sm:grid-cols-2">
        {links.map((l) => (
          <Link key={l.href} href={l.href} className="block rounded-[var(--radius-card)] focus-visible:outline-none focus-visible:shadow-focus">
            <Card className="h-full transition hover:border-brand-primary/40">
              <CardBody className="flex min-h-[4.5rem] items-center gap-3 py-4">
                <div className="flex h-10 w-10 items-center justify-center rounded-md bg-brand-primary-soft text-brand-primary"><l.icon className="h-5 w-5" /></div>
                <div className="min-w-0 flex-1">
                  <div className="font-bold text-text">{l.title}</div>
                  <div className="text-xs text-text-muted">{l.hint}</div>
                </div>
                <ChevronRight className="h-4 w-4 text-text-muted" />
              </CardBody>
            </Card>
          </Link>
        ))}
      </div>

      {!snapshot && <SectionCard title={t("staff.dashboard.notifications")} icon={<Bell />}>
        {notifs.items.length === 0 ? (
          <p className="text-sm text-text-muted">{t("staff.dashboard.noNotifications")}</p>
        ) : (
          <ul className="divide-y divide-border-soft [&>li]:py-2.5 [&>li:first-child]:pt-0 [&>li:last-child]:pb-0">
            {notifs.items.slice(0, 5).map((n) => {
              const body = (
                <div className="text-sm">
                  <div className={n.readAt ? "text-text-muted" : "font-bold text-text"}>{n.title}</div>
                  {n.body && <div className="line-clamp-2 text-xs text-text-muted">{n.body}</div>}
                  <div className="text-[11px] text-text-muted">{f.relative(n.createdAt)}</div>
                </div>
              );
              return <li key={n.id}>{n.link && n.link.startsWith("/") ? <Link href={n.link} className="block hover:opacity-80">{body}</Link> : body}</li>;
            })}
          </ul>
        )}
      </SectionCard>}
    </div>
  );
}
