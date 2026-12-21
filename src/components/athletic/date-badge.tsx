import * as React from "react";
import { cn } from "@/lib/utils";

/**
 * Rounded-square date badge: short weekday ("THU") over the big condensed day
 * ("17"), in the club's locale and time zone. `brand` = filled brand colour
 * (the next event), `muted` = elevated surface (lists).
 */
export function DateBadge({
  date,
  locale,
  timeZone,
  tone = "muted",
  className,
}: {
  date: Date | string;
  locale: string;
  timeZone: string;
  tone?: "brand" | "muted";
  className?: string;
}) {
  const d = typeof date === "string" ? new Date(date) : date;
  if (Number.isNaN(d.getTime())) return null;
  const weekday = new Intl.DateTimeFormat(locale, { weekday: "short", timeZone }).format(d).replace(/\.$/, "");
  const day = new Intl.DateTimeFormat(locale, { day: "numeric", timeZone }).format(d).replace(/\.$/, "");
  const full = new Intl.DateTimeFormat(locale, { weekday: "long", day: "numeric", month: "long", timeZone }).format(d);
  return (
    <span className={cn("date-badge", tone === "brand" ? "date-badge-brand" : "date-badge-muted", className)}>
      <span className="sr-only">{full}</span>
      <span aria-hidden className="date-badge-weekday">{weekday}</span>
      <span aria-hidden className="date-badge-day">{day}</span>
    </span>
  );
}
