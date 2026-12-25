import Link from "next/link";
import { notFound } from "next/navigation";
import { CalendarDays, CalendarPlus, ChevronLeft, ChevronRight, List } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { EmptyState, ErrorState } from "@/components/ui";
import { ScheduleList } from "@/components/player/schedule-list";
import { WeekStrip } from "@/components/player/week-strip";
import { dayKeyDate, groupByDay } from "@/components/player/view";
import { getI18n } from "@/lib/i18n/server";
import { createFormatter } from "@/lib/format";
import { playerData } from "../../_lib/data";
import { addDayKey, zonedDayKey } from "@/lib/staff/hours";
import { cn } from "@/lib/utils";
import { activePortalAccount, safe } from "../../_lib/load";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.schedule.title") };
}

const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const LIST_DAYS = 28;

/**
 * Player schedule (spec S4): week view for the phone (7-day strip, the
 * chosen day's events with RSVP), a list view (next 4 weeks), and "Add to
 * calendar" (.ics of the shown range or of one event). Club time zone.
 * Player portal only: with the flag off this page does not exist.
 */
export default async function PlayerSchedulePage({ searchParams }: { searchParams: Promise<{ day?: string; week?: string; view?: string }> }) {
  const [{ t, f: baseF, ctx }, sp, account] = await Promise.all([getI18n(), searchParams, activePortalAccount()]);
  if (!account) notFound();
  const tz = account.timezone || baseF.timeZone;
  const f = createFormatter({ locale: baseF.locale, timeZone: tz });
  const today = zonedDayKey(new Date(), tz);
  const list = sp.view === "list";
  const weekOffset = Math.max(-8, Math.min(26, Number.parseInt(sp.week ?? "0", 10) || 0));
  const requested = typeof sp.day === "string" && DAY_RE.test(sp.day) ? sp.day : null;
  // A ?day= link (home strip) opens the week starting today that contains it.
  const from = list ? today : addDayKey(today, weekOffset * 7);
  const days = list ? LIST_DAYS : 7;
  const dayKeys = Array.from({ length: days }, (_, i) => addDayKey(from, i));
  const selected = !list ? (requested && dayKeys.includes(requested) ? requested : dayKeys[0]) : null;
  const read = await safe(() => playerData.getPlayerWeek(from, days), "week");
  const title = t("playerPortal.schedule.title");
  const qs = (o: Record<string, string | number | null>) => {
    const p = new URLSearchParams();
    for (const [k, v] of Object.entries(o)) if (v !== null && v !== "" && v !== 0) p.set(k, String(v));
    const s = p.toString();
    return s ? `/player/schedule?${s}` : "/player/schedule";
  };
  const icsHref = `/player/schedule/calendar.ics?from=${from}&days=${days}`;

  const header = (
    <header className="flex items-end justify-between gap-3">
      <div>
        <p className="athletic-eyebrow text-text-muted">{t("playerPortal.schedule.eyebrow")}</p>
        <h1 className="athletic-title text-[40px] leading-none text-text">{title}</h1>
      </div>
      <div role="group" aria-label={t("playerPortal.schedule.viewToggle")} className="flex rounded-full border border-border p-0.5">
        <Link href={qs({ week: weekOffset })} aria-current={!list ? "page" : undefined}
          className={cn("touch-target inline-flex items-center gap-1 rounded-full px-3 text-xs font-bold", !list ? "bg-brand-primary text-on-brand" : "text-text-muted")}>
          <CalendarDays className="h-4 w-4" aria-hidden />{t("playerPortal.schedule.week")}
        </Link>
        <Link href={qs({ view: "list" })} aria-current={list ? "page" : undefined}
          className={cn("touch-target inline-flex items-center gap-1 rounded-full px-3 text-xs font-bold", list ? "bg-brand-primary text-on-brand" : "text-text-muted")}>
          <List className="h-4 w-4" aria-hidden />{t("playerPortal.schedule.list")}
        </Link>
      </div>
    </header>
  );

  if (read.error || !read.data) {
    return (
      <div className="animate-fade-up space-y-4">
        {header}
        <ErrorState title={t("playerPortal.schedule.loadErrorTitle")} message={t("playerPortal.common.loadError")} />
      </div>
    );
  }
  const byDay = groupByDay(read.data.items, dayKeys, tz);
  const dayHeading = new Intl.DateTimeFormat(ctx.intlLocale, { weekday: "long", day: "numeric", month: "long", timeZone: "UTC" });
  const addAll = (
    <a href={icsHref} download className="btn-pill btn-pill-sm btn-pill-outline w-full">
      <CalendarPlus className="h-4 w-4" aria-hidden />{t("playerPortal.schedule.addAll")}
    </a>
  );

  if (list) {
    const withEvents = dayKeys.filter((k) => (byDay.get(k) ?? []).length > 0);
    return (
      <div className="animate-fade-up space-y-4">
        {header}
        {withEvents.length === 0 ? (
          <EmptyState icon={<CalendarDays className="h-5 w-5" />} title={t("playerPortal.schedule.emptyList")} description={t("playerPortal.schedule.emptyHint")} />
        ) : (
          withEvents.map((k) => (
            <SectionCard key={k} title={dayHeading.format(dayKeyDate(k))}>
              <ScheduleList items={byDay.get(k) ?? []} t={t} f={f} intlLocale={ctx.intlLocale} timeZone={tz} athleteId={account.athleteId} withRsvp />
            </SectionCard>
          ))
        )}
        {addAll}
      </div>
    );
  }

  const dayItems = selected ? byDay.get(selected) ?? [] : [];
  const weekEmpty = dayKeys.every((k) => (byDay.get(k) ?? []).length === 0);
  return (
    <div className="animate-fade-up space-y-4">
      {header}
      <nav aria-label={t("playerPortal.schedule.weekNav")} className="flex items-center justify-between gap-2">
        <Link href={qs({ week: weekOffset - 1 })} className="touch-target inline-flex items-center gap-1 rounded-full px-2 text-sm font-bold text-text-muted hover:text-text"
          aria-label={t("playerPortal.schedule.prevWeek")}>
          <ChevronLeft className="h-5 w-5" aria-hidden />
        </Link>
        <p className="text-sm font-bold text-text" aria-live="polite">{f.dateRange(dayKeyDate(dayKeys[0]), dayKeyDate(dayKeys[6]))}</p>
        <Link href={qs({ week: weekOffset + 1 })} className="touch-target inline-flex items-center gap-1 rounded-full px-2 text-sm font-bold text-text-muted hover:text-text"
          aria-label={t("playerPortal.schedule.nextWeek")}>
          <ChevronRight className="h-5 w-5" aria-hidden />
        </Link>
      </nav>
      <WeekStrip
        dayKeys={dayKeys}
        byDay={byDay}
        locale={ctx.intlLocale}
        todayKey={today}
        selected={selected}
        hrefFor={(k) => qs({ week: weekOffset, day: k })}
        dayLabel={(full, count) => t("playerPortal.schedule.dayLabel", { day: full, count })}
      />
      <SectionCard title={selected ? dayHeading.format(dayKeyDate(selected)) : title}>
        {dayItems.length === 0 ? (
          <p className="text-sm text-text-muted">{weekEmpty ? t("playerPortal.schedule.emptyWeek") : t("playerPortal.schedule.emptyDay")}</p>
        ) : (
          <ScheduleList items={dayItems} t={t} f={f} intlLocale={ctx.intlLocale} timeZone={tz} athleteId={account.athleteId} withRsvp />
        )}
      </SectionCard>
      {addAll}
    </div>
  );
}
