import * as React from "react";
import { AlertTriangle } from "lucide-react";
import { Badge } from "@/components/ui";
import type { EventItem } from "@/lib/sportsops/data";
import { eventTitle, eventTypeLabel } from "@/lib/sportsops/labels";
import { eventPlace, eventPlaceLine } from "@/lib/sportsops/location";
import { getI18n } from "@/lib/i18n/server";
import { DateBadge } from "./date-badge";
import { EventList, EventRow } from "./event-row";

/**
 * Team events as athletic EventRows (coach team page): date badge (the next
 * one in brand colour), title, "Training 18:30–20:00 · Hall", the RSVP tally
 * and a clash warning. Same data as the schedule EventList; display only.
 */
export async function TeamEventRows({
  events,
  href,
  rsvp,
  empty,
}: {
  events: EventItem[];
  href: (id: string) => string;
  rsvp?: Map<string, { going: number; maybe: number; not_going: number }>;
  empty?: React.ReactNode;
}) {
  const { t, f, ctx } = await getI18n();
  if (!events.length) return <>{empty ?? null}</>;
  const firstLive = events.find((e) => e.status !== "cancelled")?.id;
  return (
    <EventList>
      {events.map((e) => {
        const c = rsvp?.get(e.id);
        const place = eventPlaceLine(eventPlace(e)) ?? t("editOps.events.locationTbc");
        const cancelled = e.status === "cancelled";
        return (
          <li key={e.id}>
            <EventRow
              badge={<DateBadge date={e.startsAt} locale={ctx.intlLocale} timeZone={f.timeZone} tone={e.id === firstLive ? "brand" : "muted"} />}
              title={eventTitle({ ...e, home_away: e.homeAway }, t)}
              href={href(e.id)}
              muted={cancelled}
              meta={<>{eventTypeLabel(e.type, t)} <span className="tnum">{f.time(e.startsAt)}–{f.time(e.endsAt)}</span> · {place}</>}
              action={e.status !== "scheduled"
                ? <Badge tone={cancelled ? "danger" : e.status === "postponed" ? "warning" : "neutral"}>{t.dynamic(`editOps.events.statuses.${e.status}`, undefined, e.status)}</Badge>
                : e.result
                  ? <Badge tone={e.result.outcome === "win" ? "success" : e.result.outcome === "loss" ? "danger" : "neutral"}>{e.result.scoreFor}–{e.result.scoreAgainst}</Badge>
                  : undefined}
            >
              {(c || e.conflictsWith.length > 0) && (
                <div className="flex flex-wrap items-center gap-x-3 gap-y-1 pl-[4.375rem] text-xs font-bold tnum">
                  {c && <>
                    <span className="text-success">{t("coachTeam.tallyGoing", { count: c.going })}</span>
                    <span className="text-text-muted">{t("coachTeam.tallyMaybe", { count: c.maybe })}</span>
                    <span className="text-danger">{t("coachTeam.tallyOut", { count: c.not_going })}</span>
                  </>}
                  {e.conflictsWith.length > 0 && (
                    <span className="inline-flex items-center gap-1 text-warning"><AlertTriangle className="h-3.5 w-3.5" aria-hidden />{t("coachTeam.clash", { venue: e.venueName ?? "" })}</span>
                  )}
                </div>
              )}
            </EventRow>
          </li>
        );
      })}
    </EventList>
  );
}
