import Link from "next/link";
import { UserCircle, Receipt, CalendarClock, FileText, ClipboardList, Wallet } from "lucide-react";
import { PageHeader, EmptyState, ErrorState } from "@/components/ui";
import { getParentDashboard } from "@/lib/data/parent";
import { getI18n } from "@/lib/i18n/server";
import { InstallAppPrompt } from "@/components/pwa/install-app-prompt";
import { NumberTile } from "@/components/athletic/home-header";
import { PlayerHero } from "@/components/athletic/player-hero";
import { SectionCard } from "@/components/athletic/section-card";
import { DateBadge } from "@/components/athletic/date-badge";
import { EventRow, EventList } from "@/components/athletic/event-row";
import { NextUpRsvp } from "@/components/schedule/next-up-rsvp";
import { getActiveAthleteState, type MyAthlete } from "@/lib/participants/my-athletes";
import { ALL_ATHLETES } from "@/lib/participants/active-athlete";
import { photoUrlsForAthletes } from "@/lib/people/server";
import { PlayerAccessHomeCard } from "@/components/player-access/home-card";

/** The team shown on the hero: the first team with a jersey number, else the first team. */
function heroTeam(a: MyAthlete) {
  return a.teams.find((x) => x.jerseyNumber !== null) ?? a.teams[0] ?? null;
}

/**
 * Parent home (athletic template, founder reference screen): the athlete
 * switcher sits in the layout; then the player hero (the active athlete, or
 * a swipeable strip of every athlete in "All" mode), NEXT UP with RSVP
 * pills, GAMES, then money, notifications and shortcuts as section cards.
 */
export default async function ParentHomePage() {
  const [{ data, error }, { t, f, ctx }, state] = await Promise.all([getParentDashboard(), getI18n(), getActiveAthleteState()]);
  if (error) return (<div className="animate-fade-up"><PageHeader title={t("nav.home")} /><ErrorState title={t("dashboard.loadError")} message={error} /></div>);
  const d = data!;
  const athletes = state.athletes.filter((a) => a.status !== "inactive");
  const activeId = state.active && state.active !== ALL_ATHLETES && athletes.some((a) => a.id === state.active) ? state.active : null;
  const shown = activeId ? athletes.filter((a) => a.id === activeId) : athletes;
  const photos = await photoUrlsForAthletes(shown.map((a) => a.id));
  const onTeams = athletes.some((a) => a.teams.length > 0);

  const hero = (a: MyAthlete, compact: boolean) => {
    const team = heroTeam(a);
    return (
      <PlayerHero
        name={a.name}
        photoUrl={photos[a.id] ?? null}
        photoAlt={t("athletePhoto.alt", { name: a.name })}
        teamName={team?.name ?? null}
        jerseyNumber={team?.jerseyNumber ?? null}
        href={`/parent/children/${a.id}`}
        compact={compact}
      />
    );
  };

  return (
    <div className="animate-fade-up space-y-4">
      <h1 className="sr-only">{t("nav.home")}</h1>

      {shown.length === 0 ? (
        <EmptyState icon={<UserCircle className="h-5 w-5" />} title={t("parentHome.noChildren")} description={t("parentHome.noChildrenHint")} />
      ) : shown.length === 1 ? (
        hero(shown[0], false)
      ) : (
        <section aria-label={t("parentHome.myChildren")}>
          <ul className="-mx-4 flex snap-x snap-mandatory scroll-px-4 gap-3 overflow-x-auto px-4 pb-1 [scrollbar-width:none]">
            {shown.map((a) => (
              <li key={a.id} className="w-[86%] max-w-[26rem] shrink-0 snap-start">{hero(a, true)}</li>
            ))}
          </ul>
        </section>
      )}

      {/* Player portal: approvals, new-login notices, children's requests (renders nothing with the flag off). */}
      <PlayerAccessHomeCard />

      <NextUpRsvp athleteId={activeId} />

      <SectionCard title={t("parentHome.balanceDue")} icon={<Wallet />} link={{ href: "/parent/invoices", label: t("nav.invoices") }}>
        <div className="flex items-end justify-between gap-3">
          <p className="athletic-num text-[44px] text-text">{f.money(d.openInvoices.balance)}</p>
          {d.openInvoices.balance > 0
            ? <span className="pill-tag bg-warning-soft text-warning">{t("parentHome.openInvoices", { count: d.openInvoices.count })}</span>
            : <span className="pill-tag bg-success-soft text-success">{t("parentHome.allSettled")}</span>}
        </div>
      </SectionCard>

      <div className="grid grid-cols-2 gap-3">
        <NumberTile label={t("parentHome.notifications")} value={d.unreadNotifications} hint={t("parentHome.unread")} href="/parent/notifications" />
        <NumberTile label={t("parentHome.activeRegistrations")} value={d.activeRegistrations} hint={t("parentHome.documentsOnFile", { count: d.documentCount })} />
      </div>

      <InstallAppPrompt variant="banner" />

      {/* Programme sessions for families without a team (team events are in NEXT UP / GAMES). */}
      {!onTeams && (
        <SectionCard title={t("parentHome.upcomingSessions")} icon={<CalendarClock />} link={{ href: "/parent/calendar", label: t("nav.calendar") }}>
          {d.upcomingSessions.length === 0 ? (
            <p className="text-sm text-text-muted">{t("parentHome.noUpcomingSessions")}</p>
          ) : (
            <EventList>
              {d.upcomingSessions.map((s) => (
                <li key={s.id}>
                  <EventRow
                    badge={<DateBadge date={s.startsAt} locale={ctx.intlLocale} timeZone={f.timeZone} />}
                    title={s.programName || t("dashboard.widgets.upcoming.untitled")}
                    meta={[f.time(s.startsAt), s.location].filter(Boolean).join(" · ")}
                  />
                </li>
              ))}
            </EventList>
          )}
        </SectionCard>
      )}

      <nav aria-label={t("parentHome.shortcuts")} className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        {[
          { href: "/parent/invoices", label: t("nav.invoices"), Icon: Receipt },
          { href: "/parent/documents", label: t("nav.documents"), Icon: FileText },
          { href: "/parent/bookings", label: t("nav.bookings"), Icon: ClipboardList },
          { href: "/parent/account", label: t("nav.account"), Icon: UserCircle },
        ].map((q) => (
          <Link key={q.href} href={q.href} className="card-tile flex flex-col items-center gap-2 px-3 py-4 text-center transition active:scale-95 hover:border-border-strong">
            <q.Icon className="h-5 w-5 text-brand-primary" aria-hidden /><span className="nav-label text-text-secondary">{q.label}</span>
          </Link>
        ))}
      </nav>
    </div>
  );
}
