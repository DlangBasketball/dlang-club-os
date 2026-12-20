import Link from "next/link";
import { UserPlus, Users, HandCoins, CalendarRange, ChevronRight } from "lucide-react";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { createClient } from "@/lib/supabase/server";
import { balancesFromFacts, loadFacts } from "@/lib/finance/data";
import { sumMoney } from "@/lib/finance/math";
import { getSponsorshipReport } from "@/lib/data/sponsorships";
import { staffDb } from "@/lib/staff/db";
import { loadCalendarItems, resolveScope } from "@/lib/calendar/data";
import { groupByDay, type CalendarItem } from "@/lib/calendar/aggregate";
import { addDayKey, zonedDayKey } from "@/lib/staff/hours";
import { NumberTile, dayLabel } from "@/components/athletic/home-header";
import { logError } from "@/lib/log";

/** Admin home: members, money in / out and sponsorship at a glance (admin + finance only). */
export async function ClubPulse() {
  const [me, { t, f, ctx }] = await Promise.all([getSessionUser(), getI18n()]);
  if (!me?.orgId || !(me.roles.includes("admin") || me.roles.includes("finance"))) return null;
  const supabase = await createClient();
  const [members, facts, sponsored] = await Promise.all([
    supabase.from("memberships").select("id", { count: "exact", head: true }).eq("org_id", me.orgId).eq("status", "active"),
    loadFacts(me.orgId, ctx.currency),
    getSponsorshipReport({ from: "2000-01-01", to: "2999-12-31" }),
  ]);
  if (members.error) logError("adminToday.members", members.error);
  const rows = facts.error === null ? balancesFromFacts(facts.data).filter((b) => b.currency === ctx.currency) : [];
  const paid = sumMoney(rows.map((r) => r.paid), ctx.currency);
  const outstanding = sumMoney(rows.map((r) => r.outstanding), ctx.currency);
  const sp = sponsored.data?.summary;
  const spTotal = sp?.totals.find((x) => x.currency === ctx.currency)?.amount ?? 0;
  const compact = (n: number) => f.number(n, { notation: "compact", maximumFractionDigits: 1 });
  return (
    <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
      <NumberTile label={t("adminToday.members")} value={f.number(members.count ?? 0)} hint={t("adminToday.membersHint")} href="/admin/memberships" />
      <NumberTile label={t("adminToday.collected")} value={compact(paid)} hint={ctx.currency} href="/admin/finance?tab=payments" />
      <NumberTile label={t("adminToday.outstanding")} value={compact(outstanding)} hint={ctx.currency} tone={outstanding > 0 ? "warning" : undefined} href="/admin/invoices?status=overdue" />
      <NumberTile label={t("adminToday.sponsored")} value={compact(spTotal)} hint={t("adminToday.sponsoredHint", { count: sp?.players ?? 0, currency: ctx.currency })} href="/admin/sponsorships" />
    </div>
  );
}

/** The four jobs admins do most, one tap each. */
export async function AdminQuickTiles() {
  const { t } = await getI18n();
  const tiles = [
    { href: "/admin/athletes/new", Icon: UserPlus, title: t("adminToday.quick.addPlayer"), hint: t("adminToday.quick.addPlayerHint") },
    { href: "/admin/teams", Icon: Users, title: t("adminToday.quick.placeOnTeam"), hint: t("adminToday.quick.placeOnTeamHint") },
    { href: "/admin/sponsorships", Icon: HandCoins, title: t("adminToday.quick.sponsor"), hint: t("adminToday.quick.sponsorHint") },
    { href: "/admin/schedule", Icon: CalendarRange, title: t("adminToday.quick.schedule"), hint: t("adminToday.quick.scheduleHint") },
  ];
  return (
    <section aria-labelledby="admin-quick" className="card-tile p-5">
      <h2 id="admin-quick" className="athletic-title text-[28px] text-text">{t("adminToday.quick.title")}</h2>
      <div className="mt-4 grid grid-cols-1 gap-2 sm:grid-cols-2">
        {tiles.map(({ href, Icon, title, hint }) => (
          <Link key={href} href={href} className="flex items-center gap-3 rounded-2xl bg-surface-elevated p-4 transition-colors hover:bg-bg-secondary">
            <Icon className="h-5 w-5 shrink-0 text-brand-primary" aria-hidden />
            <span className="min-w-0 flex-1"><span className="block font-extrabold text-text">{title}</span><span className="block text-xs text-text-muted">{hint}</span></span>
            <ChevronRight className="h-4 w-4 text-text-muted" aria-hidden />
          </Link>
        ))}
      </div>
    </section>
  );
}

/** Seven days at a glance: today glows, each day shows its first sessions and games. */
export async function WeekStrip() {
  const [me, { t, f, ctx }] = await Promise.all([getSessionUser(), getI18n()]);
  if (!me?.orgId) return null;
  const tz = f.timeZone;
  const today = zonedDayKey(new Date(), tz);
  const end = addDayKey(today, 6);
  let items: CalendarItem[] = [];
  try {
    const db = await staffDb();
    const scope = await resolveScope(db, me.orgId, me.id, "admin");
    items = await loadCalendarItems(db, scope, { from: today, to: end, timeZone: tz }, t);
  } catch (e) {
    logError("adminToday.week", e);
  }
  const days = groupByDay(items, today, end, tz);
  return (
    <section aria-labelledby="admin-week" className="card-tile p-5">
      <div className="flex items-center justify-between gap-3">
        <h2 id="admin-week" className="athletic-title text-[28px] text-text">{t("adminToday.week")}</h2>
        <Link href="/admin/calendar" className="inline-flex items-center gap-1 text-sm font-bold text-text hover:text-brand-primary">{t("adminToday.fullCalendar")} <ChevronRight className="h-4 w-4" aria-hidden /></Link>
      </div>
      <ol className="mt-4 grid grid-cols-2 gap-2 sm:grid-cols-4 lg:grid-cols-7">
        {Array.from(days.entries()).map(([day, list]) => {
          const shown = list.filter((i) => i.kind !== "shift" && i.status !== "cancelled");
          const isToday = day === today;
          return (
            <li key={day} className={isToday ? "card-hero rounded-2xl p-3" : "rounded-2xl border border-border p-3"}>
              <p className="athletic-eyebrow">{dayLabel(`${day}T12:00:00Z`, ctx.intlLocale, tz, "short")}</p>
              {shown.length === 0 ? (
                <p className="mt-2 text-sm text-text-muted">{t("adminToday.nothing")}</p>
              ) : (
                <ul className="mt-2 space-y-1.5">
                  {shown.slice(0, 2).map((i) => (
                    <li key={i.id} className="text-sm">
                      <Link href={i.href ?? "/admin/calendar"} className="block font-bold text-text hover:text-brand-primary">
                        <span className="line-clamp-2">{i.title}</span>
                        <span className="block text-xs font-medium text-text-secondary tnum">{i.allDay ? t("staff.calendar.allDay") : f.time(i.start)}</span>
                      </Link>
                    </li>
                  ))}
                  {shown.length > 2 && <li className="text-xs text-text-muted">{t("adminToday.more", { count: shown.length - 2 })}</li>}
                </ul>
              )}
            </li>
          );
        })}
      </ol>
    </section>
  );
}
