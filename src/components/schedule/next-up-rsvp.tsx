import Link from "next/link";
import { CalendarClock, Trophy } from "lucide-react";
import { getChildrenSchedule, type ChildEvent } from "@/lib/sportsops/data";
import { eventTitle, eventTypeLabel, rsvpLabel } from "@/lib/sportsops/labels";
import { getI18n } from "@/lib/i18n/server";
import { SectionCard } from "@/components/athletic/section-card";
import { DateBadge } from "@/components/athletic/date-badge";
import { EventRow, EventList } from "@/components/athletic/event-row";
import { RsvpPills, EventReplyRow } from "@/components/athletic/rsvp-pills";
import { cn } from "@/lib/utils";

const isGame = (e: { type: string }) => e.type === "game" || e.type === "tournament";
const place = (e: ChildEvent) => e.locationName ?? e.venueName ?? e.locationText ?? null;

/**
 * Parent home (athletic template): the NEXT UP card (the next training or
 * game in the coming `days`, with big Going / Can't make it pills per
 * child) and the GAMES card (upcoming games, each with a "Reply" pill that
 * opens the RSVP). Only events that have not started yet are shown; the
 * query itself starts at "now" (events.ends_at >= now(), a UTC instant, so
 * it is time-zone safe) and times are shown in the club's time zone.
 * `athleteId`: only that athlete's reply lines (active athlete of the switcher).
 * Hidden when no child is on a team.
 */
export async function NextUpRsvp({ athleteId = null, days = 14, maxGames = 4 }: { athleteId?: string | null; days?: number; maxGames?: number }) {
  const [res, { t, f, ctx }] = await Promise.all([getChildrenSchedule(40), getI18n()]);
  if (res.error !== null || !res.data.hasTeams) return null;
  const now = Date.now();
  const until = now + days * 864e5;
  const upcoming = res.data.events
    .filter((e) => e.status === "scheduled" && Date.parse(e.startsAt) >= now)
    .map((e) => (athleteId ? { ...e, children: e.children.filter((c) => c.athleteId === athleteId) } : e))
    .filter((e) => e.children.length > 0);
  const next = upcoming.find((e) => Date.parse(e.startsAt) <= until) ?? null;
  const games = upcoming.filter((e) => isGame(e) && e.id !== next?.id).slice(0, maxGames);
  const loc = ctx.intlLocale;
  const tz = f.timeZone;
  const title = (e: ChildEvent) => eventTitle({ ...e, home_away: e.homeAway }, t);
  const range = (e: ChildEvent) => `${f.time(e.startsAt)}–${f.time(e.endsAt)}`;
  const many = (e: ChildEvent) => e.children.length > 1;

  return (
    <>
      <SectionCard title={t("nextUp.title")} icon={<CalendarClock />} link={{ href: "/parent/calendar", label: t("nav.calendar") }}>
        {next ? (
          <EventRow
            badge={<DateBadge date={next.startsAt} locale={loc} timeZone={tz} tone="brand" />}
            title={title(next)}
            meta={[`${eventTypeLabel(next.type, t)} ${range(next)}`, place(next)].filter(Boolean).join(" · ")}
          >
            <div className={cn("space-y-4 pt-2")}>
              {next.children.map((c) => (
                <RsvpPills key={c.athleteId} eventId={next.id} athleteId={c.athleteId} current={c.rsvp} label={many(next) ? c.name : undefined} />
              ))}
            </div>
          </EventRow>
        ) : (
          <div className="space-y-2">
            <p className="text-sm text-text-muted">{t("nextUp.empty")}</p>
            <Link href="/parent/schedule" className="section-link">{t("nextUp.fullSchedule")}</Link>
          </div>
        )}
      </SectionCard>

      <SectionCard title={t("athletic.games.title")} icon={<Trophy />} link={{ href: "/parent/schedule?type=game", label: t("athletic.games.all") }}>
        {games.length === 0 ? (
          <p className="text-sm text-text-muted">{t("athletic.games.empty")}</p>
        ) : (
          <EventList>
            {games.map((e) => (
              <li key={e.id}>
                <EventReplyRow
                  badge={<DateBadge date={e.startsAt} locale={loc} timeZone={tz} />}
                  title={title(e)}
                  meta={[`${f.date(e.startsAt)} · ${f.time(e.startsAt)}`, place(e)].filter(Boolean).join(" · ")}
                  summary={
                    <p className="flex flex-wrap gap-x-3 gap-y-1 text-xs text-text-muted">
                      {e.children.map((c) => (
                        <span key={c.athleteId}>
                          <span className="font-semibold text-text-secondary">{c.name}</span>{" · "}
                          <span className={c.rsvp === "going" ? "text-success" : c.rsvp === "not_going" ? "text-danger" : c.rsvp === "maybe" ? "text-warning" : undefined}>
                            {c.rsvp ? rsvpLabel(c.rsvp, t) : t("athletic.noReply")}
                          </span>
                        </span>
                      ))}
                    </p>
                  }
                >
                  {e.children.map((c) => (
                    <RsvpPills key={c.athleteId} eventId={e.id} athleteId={c.athleteId} current={c.rsvp} label={many(e) ? c.name : undefined} />
                  ))}
                </EventReplyRow>
              </li>
            ))}
          </EventList>
        )}
      </SectionCard>
    </>
  );
}
