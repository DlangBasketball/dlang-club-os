import Link from "next/link";
import { CalendarCheck, ChevronRight } from "lucide-react";
import { Card, CardBody, CardHeader, CardTitle, Badge } from "@/components/ui";
import { RsvpButtons } from "@/components/schedule/event-controls";
import { EventPlaceView } from "@/components/schedule/event-place";
import { getChildrenSchedule } from "@/lib/sportsops/data";
import { eventTitle, eventTone, eventTypeLabel } from "@/lib/sportsops/labels";
import { fmtRange } from "@/lib/sportsops/time";
import { getI18n } from "@/lib/i18n/server";

/**
 * Parent home: the next trainings and games of the family's children, with
 * one-tap Going / Maybe / Not going per child. Hidden when no child is on a team.
 */
export async function NextUpRsvp({ days = 14, max = 4 }: { days?: number; max?: number }) {
  const [res, { t, ctx }] = await Promise.all([getChildrenSchedule(max * 3), getI18n()]);
  if (res.error !== null || !res.data.hasTeams) return null;
  const until = Date.now() + days * 864e5;
  const events = res.data.events.filter((e) => e.status === "scheduled" && Date.parse(e.startsAt) <= until).slice(0, max);
  const open = events.reduce((n, e) => n + e.children.filter((c) => !c.rsvp).length, 0);
  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center gap-2"><CalendarCheck className="h-4 w-4 text-maroon" aria-hidden /> {t("nextUp.title")}</CardTitle>
        {open > 0 && <Badge tone="warning" dot>{t("nextUp.needReply", { count: open })}</Badge>}
      </CardHeader>
      <CardBody className="space-y-4">
        {events.length === 0 && <p className="text-sm text-ink-3">{t("nextUp.empty")}</p>}
        {events.map((e) => (
          <div key={e.id} className="space-y-2 border-b border-line-soft pb-4 last:border-0 last:pb-0">
            <div className="flex flex-wrap items-center gap-2">
              <Badge tone={eventTone(e.type)}>{eventTypeLabel(e.type, t)}</Badge>
              <span className="font-semibold text-ink">{eventTitle({ ...e, home_away: e.homeAway }, t)}</span>
            </div>
            <p className="text-sm text-ink-2 tnum">{fmtRange(e.startsAt, e.endsAt, undefined, ctx.intlLocale)}</p>
            <EventPlaceView e={e} className="text-xs text-ink-3" iconClassName="h-3 w-3" />
            <div className="space-y-2 pt-1">
              {e.children.map((c) => <RsvpButtons key={c.athleteId} eventId={e.id} athleteId={c.athleteId} current={c.rsvp} label={c.name} large />)}
            </div>
          </div>
        ))}
        <Link href="/parent/schedule" className="inline-flex items-center gap-1 text-sm font-semibold text-brand-primary hover:underline">
          {t("nextUp.fullSchedule")} <ChevronRight className="h-4 w-4" aria-hidden />
        </Link>
      </CardBody>
    </Card>
  );
}
