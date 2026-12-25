import { UserX, Shield, CalendarClock, Trophy, ClipboardList, History } from "lucide-react";
import Link from "next/link";
import { Badge, EmptyState, ErrorState } from "@/components/ui";
import { getI18n } from "@/lib/i18n/server";
import { getPlayerMe } from "@/lib/attendance/data";
import { getPlayerFamilyOverview, type UpcomingSession } from "@/lib/attendance/family-data";
import { isBookedSession } from "@/lib/attendance/family";
import { UpcomingSessions } from "@/components/attendance/family/sections";
import { CourtsideCardSection } from "@/components/member-card/courtside-section";
import { signAthletePhotos } from "@/lib/people/server";
import { sportsDb } from "@/lib/sportsops/db";
import { createFormatter } from "@/lib/format";
import { rsvpLabel } from "@/lib/sportsops/labels";
import { PlayerHero } from "@/components/athletic/player-hero";
import { SectionCard } from "@/components/athletic/section-card";
import { DateBadge } from "@/components/athletic/date-badge";
import { EventRow, EventList } from "@/components/athletic/event-row";
import { RsvpPills, EventReplyRow } from "@/components/athletic/rsvp-pills";
import { PortalHomeSections } from "@/components/player/home-sections";
import { activePortalAccount, hasParentApp, safe } from "../../_lib/load";
import { playerData } from "../../_lib/data";
import { requestCamp, requestTraining } from "../../_lib/actions";

type Rsvp = "going" | "maybe" | "not_going";
const isGame = (s: { type: string }) => s.type === "game" || s.type === "tournament";

/**
 * Player home (athletic template, same flow as the parent home): the
 * player's own hero card, NEXT UP with Going / Can't make it, GAMES, teams,
 * member card, then the full upcoming list with absence reports. Reads only
 * player_me / player_attendance_overview and the player's own RSVPs: no
 * guardian contacts, medical data, staff notes or money. With the
 * `player_portal` flag on (active account) the portal sections follow NEXT UP:
 * This week, Messages, Camps, PT slots; with it off the page is unchanged.
 */
export default async function PlayerHomePage() {
  const { t, f: baseF, ctx } = await getI18n();
  const [me, overview, portal, parentApp] = await Promise.all([getPlayerMe(), getPlayerFamilyOverview(), activePortalAccount(), hasParentApp()]);
  // Player portal (flag on, account active): This week, Messages, Camps, PT slots (spec §3.5).
  const [home, selfBooking] = portal
    ? await Promise.all([safe(() => playerData.getPlayerHome(), "home"), safe(() => playerData.getPlayerSelfBookingStatus(), "selfBooking")])
    : [null, null];

  if (!me.data) {
    return (
      <div className="animate-fade-up space-y-5">
        <EmptyState icon={<UserX className="h-5 w-5" />} title={t("familyAttendance.player.notLinked.title")} description={t("familyAttendance.player.notLinked.body")} />
      </div>
    );
  }
  const p = me.data;
  const name = `${p.firstName} ${p.lastName}`;
  const team = p.teams.find((x) => x.jersey_number !== null) ?? p.teams[0] ?? null;
  // Times in the club's time zone (overview.timezone), like the upcoming list.
  const f = overview.data?.timezone ? createFormatter({ locale: baseF.locale, currency: baseF.currency, timeZone: overview.data.timezone }) : baseF;

  // Only sessions that have not started yet, team events only for RSVP.
  const now = Date.now();
  const future = (overview.data?.upcoming ?? []).filter((s) => s.status === "scheduled" && Date.parse(s.starts_at) >= now && !s.today_state);
  const teamEvents = future.filter((s) => !isBookedSession(s));
  const [photos, rsvps] = await Promise.all([
    signAthletePhotos([{ id: p.athleteId, photoPath: p.photoPath }]),
    (async () => {
      const m = new Map<string, Rsvp>();
      if (!teamEvents.length) return m;
      // RLS: the player reads only their own replies.
      const db = await sportsDb();
      const { data } = await db.from("event_rsvps").select("event_id,status").eq("athlete_id", p.athleteId).in("event_id", teamEvents.map((s) => s.event_id));
      for (const r of data ?? []) m.set(r.event_id, r.status as Rsvp);
      return m;
    })(),
  ]);
  const until = now + 14 * 864e5;
  const next = future.find((s) => Date.parse(s.starts_at) <= until) ?? null;
  const games = teamEvents.filter((s) => isGame(s) && s.event_id !== next?.event_id).slice(0, 4);
  const typeLabel = (s: UpcomingSession) => isBookedSession(s) ? t("bookingPortal.bookedSession") : t.dynamic(`familyAttendance.upcoming.types.${s.type}`, undefined, s.type);
  const title = (s: UpcomingSession) => s.title || s.team_name;

  return (
    <div className="animate-fade-up space-y-4">
      <h1 className="sr-only">{t("familyAttendance.player.greeting", { name: p.firstName })}</h1>
      <PlayerHero
        name={name}
        photoUrl={photos.get(p.athleteId) ?? null}
        photoAlt={t("athletePhoto.alt", { name })}
        teamName={team?.name ?? null}
        jerseyNumber={team?.jersey_number ?? null}
      />

      <SectionCard title={t("nextUp.title")} icon={<CalendarClock />} link={{ href: "/player/bookings", label: t("bookingPortal.player.title") }}>
        {overview.error || !overview.data ? (
          <p className="text-sm text-text-muted">{t("familyAttendance.loadError")}</p>
        ) : next ? (
          <EventRow
            badge={<DateBadge date={next.starts_at} locale={ctx.intlLocale} timeZone={f.timeZone} tone="brand" />}
            title={title(next)}
            meta={[`${typeLabel(next)} ${f.time(next.starts_at)}–${f.time(next.ends_at)}`, next.location].filter(Boolean).join(" · ")}
          >
            {!isBookedSession(next) && (
              <div className="pt-2"><RsvpPills eventId={next.event_id} athleteId={p.athleteId} current={rsvps.get(next.event_id) ?? null} /></div>
            )}
          </EventRow>
        ) : (
          <p className="text-sm text-text-muted">{t("nextUp.empty")}</p>
        )}
      </SectionCard>

      {portal && home && (
        <PortalHomeSections account={portal} home={home.data} failed={home.error} t={t} f={f} intlLocale={ctx.intlLocale} requestCamp={requestCamp} requestTraining={requestTraining} parentApp={parentApp} selfBooking={selfBooking?.data ?? null} />
      )}

      <SectionCard title={t("athletic.games.title")} icon={<Trophy />}>
        {games.length === 0 ? (
          <p className="text-sm text-text-muted">{t("athletic.games.empty")}</p>
        ) : (
          <EventList>
            {games.map((s) => {
              const r = rsvps.get(s.event_id) ?? null;
              return (
                <li key={s.event_id}>
                  <EventReplyRow
                    badge={<DateBadge date={s.starts_at} locale={ctx.intlLocale} timeZone={f.timeZone} />}
                    title={title(s)}
                    meta={[`${f.date(s.starts_at)} · ${f.time(s.starts_at)}`, s.location].filter(Boolean).join(" · ")}
                    summary={
                      <p className={r === "going" ? "text-xs text-success" : r === "not_going" ? "text-xs text-danger" : r === "maybe" ? "text-xs text-warning" : "text-xs text-text-muted"}>
                        {r ? rsvpLabel(r, t) : t("athletic.noReply")}
                      </p>
                    }
                  >
                    <RsvpPills eventId={s.event_id} athleteId={p.athleteId} current={r} />
                  </EventReplyRow>
                </li>
              );
            })}
          </EventList>
        )}
      </SectionCard>

      <SectionCard title={t("familyAttendance.player.teams")} icon={<Shield />}>
        {p.teams.length === 0 ? (
          <p className="text-sm text-text-muted">{t("familyAttendance.player.noTeams")}</p>
        ) : (
          <ul className="divide-y divide-border-soft">
            {p.teams.map((tm) => (
              <li key={tm.team_id} className="flex items-center justify-between gap-3 py-3 first:pt-0 last:pb-0">
                <span className="text-base font-bold text-text">{tm.name}</span>
                <span className="flex items-center gap-1.5">
                  {tm.position && <Badge>{tm.position}</Badge>}
                  {tm.jersey_number !== null && <Badge tone="accent">{t("familyAttendance.player.jersey", { number: tm.jersey_number })}</Badge>}
                </span>
              </li>
            ))}
          </ul>
        )}
      </SectionCard>

      <nav aria-label={t("parentHome.shortcuts")} className="grid grid-cols-2 gap-3">
        {[
          { href: "/player/bookings", label: t("bookingPortal.player.title"), Icon: ClipboardList },
          { href: "/player/attendance", label: t("familyAttendance.player.seeHistory"), Icon: History },
        ].map((q) => (
          <Link key={q.href} href={q.href} className="card-tile flex flex-col items-center gap-2 px-3 py-4 text-center transition active:scale-95 hover:border-border-strong">
            <q.Icon className="h-5 w-5 text-brand-primary" aria-hidden /><span className="nav-label text-text-secondary">{q.label}</span>
          </Link>
        ))}
      </nav>

      <CourtsideCardSection athleteId={p.athleteId} name={name} readOnly cardTitle={t("memberCard.playerTitle")} />

      {overview.error || !overview.data ? (
        <ErrorState title={t("familyAttendance.upcoming.title")} message={t("familyAttendance.loadError")} />
      ) : (
        <UpcomingSessions overview={overview.data} athleteId={p.athleteId} />
      )}
    </div>
  );
}
