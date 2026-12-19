import Link from "next/link";
import { AlertTriangle } from "lucide-react";
import { Badge, Card, EmptyState } from "@/components/ui";
import type { EventItem } from "@/lib/sportsops/data";
import { eventTitle, eventTone, eventTypeLabel } from "@/lib/sportsops/labels";
import { dayKey, fmtDayKey, fmtTime, weekDays } from "@/lib/sportsops/time";
import { cn } from "@/lib/utils";
import { getI18n } from "@/lib/i18n/server";
import type { Translator } from "@/lib/i18n/translator";
import { EventPlaceView } from "./event-place";


function ConflictNote({ e, all, t }: { e: EventItem; all: Map<string, EventItem>; t: Translator }) {
  if (!e.conflictsWith.length) return null;
  const other = e.conflictsWith.map((id) => all.get(id)).filter(Boolean) as EventItem[];
  const names = other.map((o) => o.teamName ?? eventTitle(o, t)).slice(0, 2).join(", ");
  return (
    <p className="mt-1 flex items-start gap-1 text-[11px] leading-tight text-warning">
      <AlertTriangle className="mt-px h-3 w-3 shrink-0" />
      <span>{names ? t("coachTeam.clashWith", { venue: e.venueName ?? "", names }) : t("coachTeam.clash", { venue: e.venueName ?? "" })}</span>
    </p>
  );
}

function EventChip({ e, href, all, t, loc }: { e: EventItem; href: (id: string) => string; all: Map<string, EventItem>; t: Translator; loc: string }) {
  return (
    <Link href={href(e.id)} className={cn(
      "block rounded-md border border-line bg-surface-elevated p-2 text-xs transition-colors hover:border-maroon",
      e.conflictsWith.length > 0 && "border-warning",
      e.status === "cancelled" && "opacity-50 line-through",
    )} style={e.teamColor ? { borderLeft: `3px solid ${e.teamColor}` } : undefined}>
      <div className="font-mono text-[11px] text-ink-3">{fmtTime(e.startsAt, undefined, loc)}–{fmtTime(e.endsAt, undefined, loc)}</div>
      <div className="mt-0.5 font-medium text-ink">{eventTitle({ ...e, home_away: e.homeAway }, t)}</div>
      <div className="mt-0.5 truncate text-ink-3"><EventPlaceView e={e} /></div>
      <ConflictNote e={e} all={all} t={t} />
    </Link>
  );
}

export async function WeekView({ start, events, href }: { start: string; events: EventItem[]; href: (id: string) => string }) {
  const { t, ctx } = await getI18n();
  const loc = ctx.intlLocale;
  const days = weekDays(start);
  const all = new Map(events.map((e) => [e.id, e]));
  const today = dayKey(new Date());
  return (
    <div className="grid grid-cols-1 gap-3 md:grid-cols-7">
      {days.map((d) => {
        const list = events.filter((e) => dayKey(e.startsAt) === d);
        return (
          <Card key={d} className={cn("min-h-[140px] p-2", d === today && "border-maroon")}>
            <div className={cn("mb-2 px-1 text-xs font-medium uppercase tracking-wide", d === today ? "text-maroon" : "text-ink-3")}>{fmtDayKey(d, loc)}</div>
            <div className="space-y-2">
              {list.length === 0 && <p className="px-1 text-xs text-ink-4">—</p>}
              {list.map((e) => <EventChip key={e.id} e={e} href={href} all={all} t={t} loc={loc} />)}
            </div>
          </Card>
        );
      })}
    </div>
  );
}

export async function EventList({ events, href, rsvp, empty, coachLine }: {
  events: EventItem[]; href: (id: string) => string; rsvp?: Map<string, { going: number; maybe: number; not_going: number }>; empty?: React.ReactNode;
  /** Coaches with roles per event ("Led by X · Assistant: Y"), from the shared coverage helper. */
  coachLine?: Map<string, string>;
}) {
  const { t, ctx } = await getI18n();
  const loc = ctx.intlLocale;
  if (!events.length) return <>{empty ?? <EmptyState title={t("coachTeam.nothingTitle")} description={t("coachTeam.nothingHint")} />}</>;
  const all = new Map(events.map((e) => [e.id, e]));
  const groups = new Map<string, EventItem[]>();
  for (const e of events) {
    const k = dayKey(e.startsAt);
    groups.set(k, [...(groups.get(k) ?? []), e]);
  }
  return (
    <div className="space-y-5">
      {Array.from(groups.entries()).map(([day, list]) => (
        <section key={day}>
          <h3 className="mb-2 text-xs font-medium uppercase tracking-wide text-ink-3">{fmtDayKey(day, loc)}</h3>
          <div className="space-y-2">
            {list.map((e) => {
              const c = rsvp?.get(e.id);
              return (
                <Link key={e.id} href={href(e.id)} className="block">
                  <Card className={cn("flex flex-wrap items-center gap-3 p-4 transition-colors hover:border-maroon", e.conflictsWith.length > 0 && "border-warning")}
                    style={e.teamColor ? { borderLeft: `3px solid ${e.teamColor}` } : undefined}>
                    <div className="w-24 shrink-0 font-mono text-sm text-ink-2">{fmtTime(e.startsAt, undefined, loc)}–{fmtTime(e.endsAt, undefined, loc)}</div>
                    <div className="min-w-0 flex-1">
                      <div className="flex flex-wrap items-center gap-2">
                        <span className="font-medium text-ink">{eventTitle({ ...e, home_away: e.homeAway }, t)}</span>
                        <Badge tone={eventTone(e.type)}>{eventTypeLabel(e.type, t)}</Badge>
                        {e.status !== "scheduled" && <Badge tone={e.status === "cancelled" ? "danger" : e.status === "postponed" ? "warning" : "neutral"}>{t.dynamic(`editOps.events.statuses.${e.status}`, undefined, e.status)}</Badge>}
                        {e.result && <Badge tone={e.result.outcome === "win" ? "success" : e.result.outcome === "loss" ? "danger" : "neutral"}>{e.result.scoreFor}–{e.result.scoreAgainst}</Badge>}
                      </div>
                      <div className="mt-0.5 text-xs text-ink-3"><EventPlaceView e={e} /></div>
                      {coachLine?.get(e.id) && <div className="mt-0.5 text-xs text-ink-2">{coachLine.get(e.id)}</div>}
                      <ConflictNote e={e} all={all} t={t} />
                    </div>
                    {c && <div className="text-xs text-ink-3 tnum"><span className="text-success">{t("coachTeam.tallyGoing", { count: c.going })}</span> · {t("coachTeam.tallyMaybe", { count: c.maybe })} · {t("coachTeam.tallyOut", { count: c.not_going })}</div>}
                  </Card>
                </Link>
              );
            })}
          </div>
        </section>
      ))}
    </div>
  );
}
