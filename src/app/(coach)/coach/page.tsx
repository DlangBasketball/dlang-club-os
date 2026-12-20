import Link from "next/link";
import { Bell, MessageSquare, CalendarPlus, CalendarRange, CalendarDays, CalendarClock, CheckSquare, ChevronRight, ClipboardCheck, ClipboardList, MapPin, NotebookPen, Timer } from "lucide-react";
import { Card, CardHeader, CardTitle, CardBody, Badge, EmptyState, statusTone } from "@/components/ui";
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

/**
 * Employee dashboard (coach app home): clock-in, today's classes with the
 * roll-call and lesson-plan shortcuts, the next days, notifications and links
 * to the calendar and roll-call history.
 */
export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("staff.dashboard.title") };
}

export default async function CoachHomePage() {
  const [{ t, f, ctx }, me] = await Promise.all([getI18n(), getSessionUser()]);
  if (!me?.orgId) return null;
  const tz = f.timeZone;
  const today = zonedDayKey(new Date(), tz);
  const db = await staffDb();
  const scope = await resolveScope(db, me.orgId, me.id, "coach");
  const [items, clock, sessions, notifs] = await Promise.all([
    loadCalendarItems(db, scope, { from: today, to: addDayKey(today, 6), timeZone: tz }, t).catch(() => [] as CalendarItem[]),
    getMyClockState(me.orgId, me.id, tz),
    listCoachSessions({ todayOnly: true }),
    getNavNotifications(),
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
    return booked ? `/coach/trainings/${i.sourceId}/attendance`
      : i.kind === "session" ? `/coach/attendance/${i.sourceId}` : i.kind === "team_event" ? `/coach/team/events/${i.sourceId}` : null;
  };
  // Hero: the next thing the coach runs (today first, else the coming days).
  const hero = [...todays, ...upcoming].find((i) => i.status !== "cancelled" && (i.kind === "session" || i.kind === "team_event")) ?? null;
  const heroIsToday = !!hero && todays.includes(hero);
  const counts = hero && hero.kind === "team_event" && !hero.bookedSessionId ? await getReplyCounts(hero.sourceId, hero.teamId) : null;
  const heroHref = hero ? rollCallHref(hero) ?? hero.href ?? "/coach/calendar" : null;

  const links = [
    { href: "/coach/trainings", icon: ClipboardCheck, title: t("nav.todaysTrainings"), hint: t("coachTrainings.homeHint") },
    { href: "/coach/calendar", icon: CalendarDays, title: t("staff.dashboard.calendar"), hint: t("staff.dashboard.calendarHint") },
    { href: "/coach/roll-calls", icon: ClipboardCheck, title: t("staff.dashboard.rollCalls"), hint: t("staff.dashboard.rollCallsHint") },
    ...(COACH_EVALUATIONS_HREF ? [{ href: COACH_EVALUATIONS_HREF, icon: ClipboardList, title: t("staff.dashboard.evaluations"), hint: t("staff.dashboard.evaluationsHint") }] : []),
    { href: "/coach/attendance", icon: CheckSquare, title: t("staff.dashboard.allSessions"), hint: t("staff.dashboard.allSessionsHint") },
  ];

  return (
    <div className="animate-fade-up space-y-5">
      <HomeHeader eyebrow={dayLabel(new Date(), ctx.intlLocale, tz)} title={first ? t("staff.dashboard.greeting", { name: first }) : t("staff.dashboard.greetingAnon")} />

      {hero && heroHref && (
        <section aria-label={t("coachHome.nextUp")} className="card-hero space-y-4 p-5">
          <div className="flex items-center justify-between gap-3">
            <p className="athletic-eyebrow">{heroIsToday ? t("staff.dashboard.today") : dayLabel(hero.start, ctx.intlLocale, tz)}</p>
            <span className={heroIsToday ? "pill-tag pill-tag-solid" : "pill-tag"}>{t.dynamic(`staff.calendar.kinds.${hero.kind}`)}</span>
          </div>
          <div>
            <h2 className="athletic-title text-[38px] text-text">{hero.title}</h2>
            <p className="mt-1 text-sm text-text-secondary tnum">
              {hero.allDay ? t("staff.calendar.allDay") : `${f.time(hero.start)}–${f.time(hero.end)}`}{hero.location ? ` · ${hero.location}` : ""}
            </p>
          </div>
          {counts && (
            <dl className="grid grid-cols-3 gap-2">
              <div><dt className="sr-only">{t("rsvpButtons.going")}</dt><dd className="athletic-num text-[36px] text-success">{counts.going}</dd><p className="text-xs text-text-secondary">{t("rsvpButtons.going")}</p></div>
              <div><dt className="sr-only">{t("rsvpButtons.notGoing")}</dt><dd className="athletic-num text-[36px] text-danger">{counts.out}</dd><p className="text-xs text-text-secondary">{t("rsvpButtons.notGoing")}</p></div>
              <div><dt className="sr-only">{t("coachHome.noReply")}</dt><dd className="athletic-num text-[36px] text-text-muted">{counts.noReply + counts.maybe}</dd><p className="text-xs text-text-secondary">{t("coachHome.noReply")}</p></div>
            </dl>
          )}
          <Link href={heroHref} className="btn-pill btn-pill-solid w-full">
            <CheckSquare className="h-4 w-4" aria-hidden /> {heroIsToday ? t("staff.dashboard.rollCall") : t("coachHome.open")}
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
      <Suspense fallback={null}><NeedsYouCard href="/coach/approvals#needs-you" /></Suspense>

      <Card>
        <CardHeader>
          <CardTitle className="flex items-center gap-2"><Timer className="h-4 w-4" /> {t("staff.dashboard.clockCard")}</CardTitle>
          <Link href="/coach/clock" className="text-sm text-brand-primary hover:underline">{t("staff.dashboard.openClock")}</Link>
        </CardHeader>
        <CardBody>
          {(clock.data?.missed.length ?? 0) > 0 && (
            <p role="alert" className="mb-3 text-sm text-warning">{t("staff.clock.missedTitle")}</p>
          )}
          <ClockWidget compact venues={[]}
            open={open ? { clockInAt: open.clockInAt, breaks: open.breaks, linkedTitle: open.linkedTitle, venueName: open.venueName } : null} />
        </CardBody>
      </Card>

      <section className="space-y-2">
        <h2 className="text-xs font-medium uppercase tracking-wide text-text-muted">{t("staff.dashboard.today")}</h2>
        {todays.length === 0 ? (
          <EmptyState icon={<CalendarClock />} title={t("staff.dashboard.noToday")} />
        ) : (
          todays.map((i) => {
            // A booked private / group session: attendance on the trainings sheet (roster = its bookings).
            const booked = i.kind === "team_event" && !!i.bookedSessionId;
            const rollCall = rollCallHref(i);
            const planKind = booked ? null : i.kind === "session" ? "session" : i.kind === "team_event" ? "event" : null;
            const status = i.kind === "session" ? attendance.get(i.sourceId) : undefined;
            const hasPlan = plans.has(i.sourceId);
            return (
              <Card key={i.id} className={i.status === "cancelled" ? "opacity-60" : undefined}>
                <CardBody className="flex flex-col gap-3 py-4 sm:flex-row sm:items-center sm:justify-between">
                  <div className="min-w-0">
                    <div className="font-medium text-text">{i.title}</div>
                    <div className="mt-1 flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-text-muted">
                      <span className="tnum flex items-center gap-1"><CalendarClock className="h-3.5 w-3.5" />{i.allDay ? t("staff.calendar.allDay") : `${f.time(i.start)}–${f.time(i.end)}`}</span>
                      {i.location && <span className="flex items-center gap-1"><MapPin className="h-3.5 w-3.5" />{i.location}</span>}
                      <span>{booked ? t("bookingPortal.bookedSession") : t.dynamic(`staff.calendar.kinds.${i.kind}`)}</span>
                    </div>
                  </div>
                  <div className="flex flex-wrap items-center gap-2">
                    {status && <Badge tone={statusTone(status === "not_started" ? "open" : status)}>{t.dynamic(`staff.dashboard.attendance.${status}`)}</Badge>}
                    {planKind && (
                      <Link href={`/coach/lesson-plans/${planKind}/${i.sourceId}`} className="inline-flex h-10 items-center gap-1.5 rounded border border-border px-3 text-sm text-text hover:border-brand-primary">
                        <NotebookPen className="h-4 w-4" /> {hasPlan ? t("staff.dashboard.lessonPlan") : t("staff.dashboard.lessonPlanAdd")}
                      </Link>
                    )}
                    {rollCall && (
                      <Link href={rollCall} className="inline-flex h-10 items-center gap-1.5 rounded border border-brand-primary bg-brand-primary px-3 text-sm text-on-brand">
                        <CheckSquare className="h-4 w-4" /> {t("staff.dashboard.rollCall")}
                      </Link>
                    )}
                  </div>
                </CardBody>
              </Card>
            );
          })
        )}
      </section>

      {upcoming.length > 0 && (
        <Card>
          <CardHeader><CardTitle>{t("staff.dashboard.upcoming")}</CardTitle></CardHeader>
          <CardBody>
            <ul className="space-y-2 text-sm">
              {upcoming.map((i) => (
                <li key={i.id}>
                  <Link href={i.href ?? "/coach/calendar"} className="flex items-center justify-between gap-2 hover:text-brand-primary">
                    <span className="min-w-0 truncate text-text">{i.title}</span>
                    <span className="tnum shrink-0 text-text-muted">{f.date(i.start, { weekday: true })}{i.allDay ? "" : ` · ${f.time(i.start)}`}</span>
                  </Link>
                </li>
              ))}
            </ul>
          </CardBody>
        </Card>
      )}

      <div className="grid gap-3 sm:grid-cols-2">
        {links.map((l) => (
          <Link key={l.href} href={l.href} className="block">
            <Card className="h-full transition hover:border-brand-primary/40">
              <CardBody className="flex items-center gap-3 py-4">
                <div className="flex h-10 w-10 items-center justify-center rounded-md bg-brand-primary-soft text-brand-primary"><l.icon className="h-5 w-5" /></div>
                <div className="min-w-0 flex-1">
                  <div className="font-medium text-text">{l.title}</div>
                  <div className="text-xs text-text-muted">{l.hint}</div>
                </div>
                <ChevronRight className="h-4 w-4 text-text-muted" />
              </CardBody>
            </Card>
          </Link>
        ))}
      </div>

      <Card>
        <CardHeader><CardTitle className="flex items-center gap-2"><Bell className="h-4 w-4" /> {t("staff.dashboard.notifications")}</CardTitle></CardHeader>
        <CardBody>
          {notifs.items.length === 0 ? (
            <p className="text-sm text-text-muted">{t("staff.dashboard.noNotifications")}</p>
          ) : (
            <ul className="space-y-2.5">
              {notifs.items.slice(0, 5).map((n) => {
                const body = (
                  <div className="text-sm">
                    <div className={n.readAt ? "text-text-muted" : "font-medium text-text"}>{n.title}</div>
                    {n.body && <div className="line-clamp-2 text-xs text-text-muted">{n.body}</div>}
                    <div className="text-[11px] text-text-muted">{f.relative(n.createdAt)}</div>
                  </div>
                );
                return <li key={n.id}>{n.link && n.link.startsWith("/") ? <Link href={n.link} className="block hover:opacity-80">{body}</Link> : body}</li>;
              })}
            </ul>
          )}
        </CardBody>
      </Card>
    </div>
  );
}
