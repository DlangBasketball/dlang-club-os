import * as React from "react";
import { CalendarDays, Dumbbell, MessagesSquare, Tent } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { ErrorState } from "@/components/ui";
import type { Formatter } from "@/lib/format";
import type { Translator } from "@/lib/i18n/translator";
import type { PlayerAccountState, PlayerHome, RequestCampInput, RequestTrainingInput } from "@/lib/player/contract";
import { CampCard } from "./camp-card";
import { PtSlotRow } from "./pt-slot-row";
import { ThreadList } from "./messaging";
import { ScheduleList } from "./schedule-list";
import { WeekStrip } from "./week-strip";
import type { UiResult } from "./types";
import { bookingMode, groupByDay, slotKey, weekDayKeys } from "./view";

export const adultCampHref = (programId: string) => `/parent/camps/${programId}`;
export const ADULT_TRAINING_HREF = "/parent/bookings/new";

/**
 * Player home additions of the portal (spec §3.5, items 3-6): This week
 * (7-day strip + the week's events), Messages (latest 3 threads + unread),
 * Camps open for registration and PT slots. Rendered between NEXT UP and
 * Games on /player/home, only for an active account with the flag on.
 */
export function PortalHomeSections({
  account,
  home,
  failed,
  t,
  f,
  intlLocale,
  requestCamp,
  requestTraining,
  parentApp = false,
  selfBooking = null,
}: {
  /** May the player book and pay in the app (109900)? */
  selfBooking?: { allowed: boolean } | null;
  account: Extract<PlayerAccountState, { linked: true }>;
  /** The login also has the parent app (18+ "Myself" flow reachable). */
  parentApp?: boolean;
  home: PlayerHome | null;
  failed: boolean;
  t: Translator;
  f: Formatter;
  intlLocale: string;
  requestCamp: (input: RequestCampInput) => Promise<UiResult>;
  requestTraining: (input: RequestTrainingInput) => Promise<UiResult>;
}) {
  if (failed || !home) return <ErrorState compact title={t("playerPortal.home.loadErrorTitle")} message={t("playerPortal.common.loadError")} />;
  const tz = home.week.timezone || account.timezone;
  const now = new Date();
  const days = weekDayKeys(now, tz);
  const byDay = groupByDay(home.week.items, days, tz);
  const todayKey = days[0];
  const upcoming = home.week.items
    .filter((i) => i.status !== "cancelled" && Date.parse(i.endsAt ?? i.startsAt) >= now.getTime())
    .sort((a, b) => Date.parse(a.startsAt) - Date.parse(b.startsAt))
    .slice(0, 4);
  const mode = bookingMode(account, parentApp, selfBooking);

  return (
    <>
      <SectionCard title={t("playerPortal.home.thisWeek")} icon={<CalendarDays />} link={{ href: "/player/schedule", label: t("playerPortal.home.fullSchedule") }}>
        <div className="space-y-4">
          <WeekStrip
            dayKeys={days}
            byDay={byDay}
            locale={intlLocale}
            todayKey={todayKey}
            hrefFor={(k) => `/player/schedule?day=${k}`}
            dayLabel={(full, count) => t("playerPortal.schedule.dayLabel", { day: full, count })}
          />
          {upcoming.length === 0 ? (
            <p className="text-sm text-text-muted">{t("playerPortal.schedule.emptyWeek")}</p>
          ) : (
            <ScheduleList items={upcoming} t={t} f={f} intlLocale={intlLocale} timeZone={tz} athleteId={account.athleteId} withRsvp={false} />
          )}
        </div>
      </SectionCard>

      {account.messagingAllowed && (
        <SectionCard
          title={home.messages.unread > 0 ? t("playerPortal.home.messagesUnread", { count: home.messages.unread }) : t("playerPortal.home.messages")}
          icon={<MessagesSquare />}
          link={{ href: "/player/messages", label: t("playerPortal.home.allMessages") }}
        >
          {home.messages.threads.length === 0 ? (
            <p className="text-sm text-text-muted">{t("playerPortal.messages.empty")}</p>
          ) : (
            <ThreadList threads={home.messages.threads} t={t} f={f} limit={3} />
          )}
        </SectionCard>
      )}

      <SectionCard title={t("playerPortal.home.camps")} icon={<Tent />} link={{ href: "/player/book/camps", label: t("playerPortal.home.allCamps") }}>
        {home.camps.length === 0 ? (
          <p className="text-sm text-text-muted">{t("playerPortal.camps.empty")}</p>
        ) : (
          <ul className="divide-y divide-border-soft [&>li]:py-4 [&>li:first-child]:pt-1 [&>li:last-child]:pb-0">
            {home.camps.slice(0, 2).map((c) => (
              <li key={c.editionId}><CampCard camp={c} mode={mode} bookHref={adultCampHref(c.programId)} onRequest={requestCamp} /></li>
            ))}
          </ul>
        )}
      </SectionCard>

      <SectionCard title={t("playerPortal.home.training")} icon={<Dumbbell />} link={{ href: "/player/book/training", label: t("playerPortal.home.allSlots") }}>
        {home.trainingSlots.length === 0 ? (
          <p className="text-sm text-text-muted">{t("playerPortal.training.empty")}</p>
        ) : (
          <ul className="divide-y divide-border-soft [&>li]:py-3.5 [&>li:first-child]:pt-1 [&>li:last-child]:pb-0">
            {home.trainingSlots.slice(0, 3).map((s) => (
              <li key={slotKey(s)}><PtSlotRow slot={s} mode={mode} bookHref={ADULT_TRAINING_HREF} onRequest={requestTraining} timeZone={tz} /></li>
            ))}
          </ul>
        )}
      </SectionCard>
    </>
  );
}
