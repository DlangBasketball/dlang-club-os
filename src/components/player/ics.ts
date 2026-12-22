/**
 * Player schedule -> calendar items for the .ics download (pure). Only what
 * the player already sees: title, time, place, cancelled flag. No names of
 * other people, no notes.
 */
import type { CalendarItem } from "@/lib/calendar/aggregate";
import type { PlayerScheduleItem } from "./types";

export function scheduleToCalendarItems(items: PlayerScheduleItem[], fallbackTitle: (i: PlayerScheduleItem) => string): CalendarItem[] {
  return items.map((i) => {
    const kind = i.kind === "booked_session" ? "booking" : i.kind;
    const sourceId = i.eventId ?? i.bookingId ?? i.startsAt;
    return {
      id: `player:${kind}:${sourceId}`,
      kind,
      sourceId,
      title: i.title || i.teamName || fallbackTitle(i),
      subtype: i.type,
      start: i.startsAt,
      end: i.endsAt ?? i.startsAt,
      allDay: false,
      location: i.location,
      venueId: null,
      teamId: i.teamId,
      coachIds: [],
      profileId: null,
      status: i.status,
      href: "/player/schedule",
      color: null,
      description: null,
    };
  });
}
