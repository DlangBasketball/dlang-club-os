import * as React from "react";
import Link from "next/link";
import { cn } from "@/lib/utils";
import { dayKeyDate } from "./view";
import type { PlayerScheduleItem } from "./types";

/**
 * 7-day strip (spec §3.5 "This week"): one column per day in the club's
 * time zone with the short weekday, the day number and one dot per event
 * (max 3). Each day links to the schedule for that day. Fits 390 px: seven
 * columns of ~48 px with 44 px tap targets. Server component, no hooks.
 */
export function WeekStrip({
  dayKeys,
  byDay,
  locale,
  selected,
  hrefFor,
  todayKey,
  dayLabel,
}: {
  dayKeys: string[];
  byDay: Map<string, PlayerScheduleItem[]>;
  locale: string;
  selected?: string | null;
  hrefFor: (key: string) => string;
  todayKey: string;
  /** Screen-reader label: "Thursday 17 December, 2 events". */
  dayLabel: (full: string, count: number) => string;
}) {
  const wd = new Intl.DateTimeFormat(locale, { weekday: "short", timeZone: "UTC" });
  const dn = new Intl.DateTimeFormat(locale, { day: "numeric", timeZone: "UTC" });
  const full = new Intl.DateTimeFormat(locale, { weekday: "long", day: "numeric", month: "long", timeZone: "UTC" });
  return (
    <ol className="grid grid-cols-7 gap-1" data-testid="week-strip">
      {dayKeys.map((k) => {
        const d = dayKeyDate(k);
        const events = (byDay.get(k) ?? []).filter((e) => e.status !== "cancelled");
        const isSel = selected === k;
        const isToday = k === todayKey;
        return (
          <li key={k} className="flex">
            <Link
              href={hrefFor(k) as never}
              aria-current={isSel ? "date" : undefined}
              aria-label={dayLabel(full.format(d), events.length)}
              className={cn(
                "touch-target flex min-h-[4.25rem] flex-1 flex-col items-center justify-center gap-0.5 rounded-xl border text-center transition-colors focus-visible:outline-none focus-visible:shadow-focus",
                isSel ? "border-brand-primary bg-brand-primary text-on-brand" : isToday ? "border-brand-primary bg-surface text-text" : "border-border-soft bg-surface text-text hover:border-border-strong",
              )}
            >
              <span aria-hidden className={cn("text-[10.5px] font-bold uppercase tracking-wide", isSel ? "text-on-brand" : "text-text-muted")}>
                {wd.format(d).replace(/\.$/, "")}
              </span>
              <span aria-hidden className="athletic-num text-xl leading-none">{dn.format(d).replace(/\.$/, "")}</span>
              <span aria-hidden className="flex h-1.5 items-center gap-0.5">
                {events.slice(0, 3).map((e) => (
                  <span key={`${e.eventId ?? e.bookingId}:${e.startsAt}`} className={cn("h-1.5 w-1.5 rounded-full", isSel ? "bg-on-brand" : e.kind === "booked_session" ? "bg-brand-accent" : "bg-brand-primary")} />
                ))}
              </span>
            </Link>
          </li>
        );
      })}
    </ol>
  );
}
