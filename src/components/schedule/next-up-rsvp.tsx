import Link from "next/link";
import { ChevronRight } from "lucide-react";
import { Card, CardBody, CardHeader, CardTitle, Badge } from "@/components/ui";
import { RsvpButtons } from "@/components/schedule/event-controls";
import { EventPlaceView } from "@/components/schedule/event-place";
import { getChildrenSchedule } from "@/lib/sportsops/data";
import { eventTitle, eventTone, eventTypeLabel } from "@/lib/sportsops/labels";
import { fmtRange } from "@/lib/sportsops/time";
import { getI18n } from "@/lib/i18n/server";
import { dayLabel } from "@/components/athletic/home-header";

/**
 * Parent home: the next training or game as the big glow card with one-tap
 * Going / Maybe / Can't make it per child, then the following ones.
 * Hidden when no child is on a team.
 */
export async function NextUpRsvp({ days = 14, max = 4 }: { days?: number; max?: number }) {
  const [res, { t, f, ctx }] = await Promise.all([getChildrenSchedule(max * 3), getI18n()]);
  if (res.error !== null || !res.data.hasTeams) return null;
  const until = Date.now() + days * 864e5;
  const events = res.data.events.filter((e) => e.status === "scheduled" && Date.parse(e.startsAt) <= until).slice(0, max);
  const open = events.reduce((n, e) => n + e.children.filter((c) => !c.rsvp).length, 0);
  const [next, ...rest] = events;

  if (!next) {
    return (
      <div className="card-tile p-5">
        <p className="athletic-eyebrow">{t("nextUp.title")}</p>
        <p className="mt-2 text-sm text-text-muted">{t("nextUp.empty")}</p>
        <Link href="/parent/schedule" className="mt-3 inline-flex items-center gap-1 text-sm font-bold text-brand-primary hover:underline">
          {t("nextUp.fullSchedule")} <ChevronRight className="h-4 w-4" aria-hidden />
        </Link>
      </div>
    );
  }

  return (
    <div className="space-y-3">
      <section aria-label={t("nextUp.title")} className="card-hero space-y-4 p-5">
        <div className="flex items-center justify-between gap-3">
          <p className="athletic-eyebrow">{t("nextUp.title")} · {dayLabel(next.startsAt, ctx.intlLocale, f.timeZone)}</p>
          <span className="pill-tag">{eventTypeLabel(next.type, t)}</span>
        </div>
        <div>
          <h2 className="athletic-title text-[38px] text-text">{eventTitle({ ...next, home_away: next.homeAway }, t)}</h2>
          <p className="mt-1 text-sm text-text-secondary tnum">{fmtRange(next.startsAt, next.endsAt, undefined, ctx.intlLocale)}</p>
          <EventPlaceView e={next} className="mt-0.5 text-sm text-text-secondary" iconClassName="h-3.5 w-3.5" />
        </div>
        <div className="space-y-4">
          {next.children.map((c) => <RsvpButtons key={c.athleteId} eventId={next.id} athleteId={c.athleteId} current={c.rsvp} label={c.name} hero />)}
        </div>
      </section>

      {rest.length > 0 && (
        <Card>
          <CardHeader>
            <CardTitle>{t("nextUp.later")}</CardTitle>
            {open > 0 && <Badge tone="warning" dot>{t("nextUp.needReply", { count: open })}</Badge>}
          </CardHeader>
          <CardBody className="space-y-4">
            {rest.map((e) => (
              <div key={e.id} className="space-y-2 border-b border-line-soft pb-4 last:border-0 last:pb-0">
                <div className="flex flex-wrap items-center gap-2">
                  <Badge tone={eventTone(e.type)}>{eventTypeLabel(e.type, t)}</Badge>
                  <span className="font-bold text-ink">{eventTitle({ ...e, home_away: e.homeAway }, t)}</span>
                </div>
                <p className="text-sm text-ink-2 tnum">{fmtRange(e.startsAt, e.endsAt, undefined, ctx.intlLocale)}</p>
                <div className="space-y-2 pt-1">
                  {e.children.map((c) => <RsvpButtons key={c.athleteId} eventId={e.id} athleteId={c.athleteId} current={c.rsvp} label={c.name} />)}
                </div>
              </div>
            ))}
          </CardBody>
        </Card>
      )}
      <Link href="/parent/schedule" className="inline-flex items-center gap-1 text-sm font-bold text-brand-primary hover:underline">
        {t("nextUp.fullSchedule")} <ChevronRight className="h-4 w-4" aria-hidden />
      </Link>
    </div>
  );
}
