import Link from "next/link";
import { CalendarClock, ChevronRight } from "lucide-react";
import { PageHeader, Badge, statusTone, EmptyState, ErrorState } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { DateBadge } from "@/components/athletic/date-badge";
import { EventList, EventRow } from "@/components/athletic/event-row";
import { listCoachSessions } from "@/lib/data/coach-sessions";
import { getI18n } from "@/lib/i18n/server";

export default async function CoachSessionListPage() {
  const { f, t, ctx } = await getI18n();
  const { data, error } = await listCoachSessions();
  if (error) return (<div className="animate-fade-up"><PageHeader title={t("smallForms.attendance.title")} /><ErrorState title={t("smallForms.attendance.loadError")} message={error} /></div>);
  const sessions = data!;
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const groups = new Map<string, typeof sessions>();
  for (const s of sessions) {
    const key = f.date(s.startsAt);
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key)!.push(s);
  }

  return (
    <div className="animate-fade-up">
      <PageHeader title={t("smallForms.attendance.title")} description={t("smallForms.attendance.description")} />
      {sessions.length === 0 ? (
        <EmptyState icon={<CalendarClock className="h-5 w-5" />} title={t("smallForms.attendance.empty")} />
      ) : (
        <div className="space-y-4">
          {Array.from(groups.entries()).map(([day, rows]) => (
            <SectionCard key={day} title={day}>
              <EventList>
                {rows.map((s) => (
                  <li key={s.programSessionId}>
                    <Link href={`/coach/attendance/${s.programSessionId}`}
                      className="-mx-2 block rounded-2xl px-2 py-1 transition-colors hover:bg-surface-elevated focus-visible:outline-none focus-visible:shadow-focus">
                      <EventRow
                        badge={<DateBadge date={s.startsAt} locale={ctx.intlLocale} timeZone={f.timeZone} tone={s.attendanceStatus === "not_started" ? "brand" : "muted"} />}
                        title={s.programName}
                        meta={<><span className="tnum">{f.time(s.startsAt)}</span>{s.location ? ` · ${s.location}` : ""}</>}
                        action={<span className="flex items-center gap-1.5">
                          <Badge tone={statusTone(s.attendanceStatus === "not_started" ? "open" : s.attendanceStatus)}>{t.dynamic(`smallForms.attendance.status.${s.attendanceStatus}`, undefined, s.attendanceStatus)}</Badge>
                          <ChevronRight className="h-5 w-5 text-text-subtle" aria-hidden />
                        </span>}
                      />
                    </Link>
                  </li>
                ))}
              </EventList>
            </SectionCard>
          ))}
        </div>
      )}
    </div>
  );
}
