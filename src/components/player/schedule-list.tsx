import * as React from "react";
import { CalendarPlus } from "lucide-react";
import { DateBadge } from "@/components/athletic/date-badge";
import { EventList, EventRow } from "@/components/athletic/event-row";
import { RsvpPills } from "@/components/athletic/rsvp-pills";
import { Badge } from "@/components/ui";
import type { Formatter } from "@/lib/format";
import type { Translator } from "@/lib/i18n/translator";
import { rsvpLabel } from "@/lib/sportsops/labels";
import { cn } from "@/lib/utils";
import type { PlayerScheduleItem } from "./types";

/** Calendar file of one event (route handler next to the schedule page). */
export const eventIcsHref = (eventId: string) => `/player/schedule/calendar.ics?event=${encodeURIComponent(eventId)}`;

function itemKey(i: PlayerScheduleItem) {
  return `${i.eventId ?? i.bookingId ?? i.title}:${i.startsAt}`;
}

/**
 * Events of the player's schedule as athletic rows: date badge, title, type +
 * time + place, RSVP pills on open team / club events (the setRsvp action
 * re-checks that the caller is this athlete), "Add to calendar" per event.
 * Times in the club's time zone. No money, no other players.
 */
export function ScheduleList({
  items,
  t,
  f,
  intlLocale,
  timeZone,
  athleteId,
  withRsvp,
}: {
  items: PlayerScheduleItem[];
  t: Translator;
  f: Formatter;
  intlLocale: string;
  timeZone: string;
  athleteId: string;
  withRsvp: boolean;
}) {
  const time = new Intl.DateTimeFormat(intlLocale, { hour: "2-digit", minute: "2-digit", timeZone });
  const typeLabel = (i: PlayerScheduleItem) =>
    i.kind === "booked_session" ? t("playerPortal.schedule.booked") : t.dynamic(`familyAttendance.upcoming.types.${i.type}`, undefined, i.type);
  return (
    <EventList>
      {items.map((i) => {
        const cancelled = i.status === "cancelled";
        const when = i.endsAt ? `${time.format(new Date(i.startsAt))}–${time.format(new Date(i.endsAt))}` : time.format(new Date(i.startsAt));
        return (
          <li key={itemKey(i)} data-testid="schedule-item" data-kind={i.kind}>
            <EventRow
              badge={<DateBadge date={i.startsAt} locale={intlLocale} timeZone={timeZone} />}
              title={i.title || i.teamName || typeLabel(i)}
              meta={[`${typeLabel(i)} ${when}`, i.location].filter(Boolean).join(" · ")}
              muted={cancelled}
              action={
                cancelled ? <Badge tone="danger">{t("playerPortal.schedule.cancelled")}</Badge>
                  : i.eventId ? (
                    <a href={eventIcsHref(i.eventId)} download className="touch-target inline-flex h-11 w-11 items-center justify-center rounded-full text-text-muted hover:text-brand-primary focus-visible:outline-none focus-visible:shadow-focus"
                      aria-label={t("playerPortal.schedule.addOne", { title: i.title || typeLabel(i) })} title={t("playerPortal.schedule.addToCalendar")}>
                      <CalendarPlus className="h-5 w-5" aria-hidden />
                    </a>
                  ) : null
              }
            >
              {!withRsvp && i.rsvp && (
                <p className={cn("text-xs", i.rsvp === "going" ? "text-success" : i.rsvp === "not_going" ? "text-danger" : "text-warning")}>{rsvpLabel(i.rsvp, t)}</p>
              )}
              {withRsvp && i.rsvpOpen && i.eventId && !cancelled && (
                <RsvpPills eventId={i.eventId} athleteId={athleteId} current={i.rsvp} />
              )}
            </EventRow>
          </li>
        );
      })}
    </EventList>
  );
}
