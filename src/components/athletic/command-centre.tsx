import * as React from "react";
import Link from "next/link";
import { Gauge } from "lucide-react";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { getTenant } from "@/lib/tenant/server";
import { labelsFor } from "@/lib/sportsops/labels";
import { localizeTerminology } from "@/lib/tenant/terms";
import { balancesFromFacts, loadFacts, todayKey } from "@/lib/finance/data";
import { monthBounds, reconciledEarnings, sumMoney } from "@/lib/finance/math";
import { formatMonth } from "@/lib/finance/params";
import { getConfirmedNoShows, getKpis, getRecentRegistrations } from "@/lib/data/dashboard";
import { listPrograms } from "@/lib/data/programs-admin";
import { Skeleton } from "@/components/ui";
import { cn } from "@/lib/utils";
import { SectionCard } from "./section-card";

type Tone = "warning" | "danger" | "success" | undefined;

/** One KPI tile: eyebrow label, big condensed number, hint (and an optional meter). */
export function KpiTile({ label, value, hint, tone, href, meter }: {
  label: string; value: React.ReactNode; hint?: React.ReactNode; tone?: Tone; href?: string;
  /** 0..1: a thin fill bar under the number (capacity). */
  meter?: number | null;
}) {
  const color = tone === "warning" ? "text-warning" : tone === "danger" ? "text-danger" : tone === "success" ? "text-success" : "text-text";
  const body = (
    <>
      <p className="athletic-eyebrow">{label}</p>
      <div>
        <p className={cn("kpi-tile-value", color)}>{value}</p>
        {meter != null && (
          <span className="kpi-meter mt-2 block" aria-hidden><span style={{ width: `${Math.round(Math.min(1, Math.max(0, meter)) * 100)}%` }} /></span>
        )}
        {hint && <p className="mt-1.5 text-xs text-text-muted">{hint}</p>}
      </div>
    </>
  );
  const cls = cn("kpi-tile", tone === "warning" && "kpi-tile-warning", tone === "danger" && "kpi-tile-danger");
  return href ? <Link href={href as never} className={cls}>{body}</Link> : <div className={cls}>{body}</div>;
}

const DASH = "—";

/**
 * Admin command centre: revenue this month, unpaid, registrations, capacity
 * and attendance risk as big condensed KPI tiles in one SectionCard. Reads
 * only existing data functions (RLS as the signed-in user). Attendance risk
 * is admin only (finance does not see attendance), like the attendance cards.
 */
export async function CommandCentre() {
  const [me, { t, f, ctx }, tenant] = await Promise.all([getSessionUser(), getI18n(), getTenant()]);
  if (!me?.orgId) return null;
  const isAdmin = me.roles.includes("admin");
  const isFinance = me.roles.includes("finance");
  if (!isAdmin && !isFinance) return null;
  const cur = ctx.currency;
  const today = todayKey();
  const month = monthBounds(today);
  const weekAgo = new Date(Date.now() - 7 * 864e5).toISOString();

  const [facts, kpis, programs, recent, noShows] = await Promise.all([
    loadFacts(me.orgId, cur),
    getKpis(f.timeZone),
    listPrograms(me.orgId),
    getRecentRegistrations(100),
    isAdmin ? getConfirmedNoShows(14, 500) : Promise.resolve(null),
  ]);

  const compact = (n: number) => f.number(n, { notation: "compact", maximumFractionDigits: 1 });
  const labels = labelsFor(localizeTerminology(tenant.terminology, t));

  // Money (club currency).
  const revenue = facts.error === null ? reconciledEarnings(facts.data.payments, { from: month.from, to: today }, cur).amount : null;
  const unpaid = facts.error === null
    ? sumMoney(balancesFromFacts(facts.data).filter((b) => b.currency === cur).map((b) => b.outstanding), cur)
    : null;
  const overdue = kpis.error === null ? kpis.data.overdueInvoices : null;

  // Registrations and capacity (active, published programmes).
  const live = programs.error === null ? programs.data.filter((p) => p.isActive && p.status !== "archived") : [];
  const enrolled = live.reduce((n, p) => n + p.enrolled, 0);
  const capped = live.filter((p) => p.capacity !== null && p.capacity > 0);
  const capTotal = capped.reduce((n, p) => n + (p.capacity ?? 0), 0);
  const capUsed = capped.reduce((n, p) => n + Math.min(p.enrolled, p.capacity ?? 0), 0);
  const full = capped.filter((p) => p.enrolled >= (p.capacity ?? 0)).length;
  const fill = capTotal > 0 ? capUsed / capTotal : null;
  const newThisWeek = recent.error === null ? recent.data.filter((r) => r.createdAt >= weekAgo).length : null;

  // Attendance risk: players with unexcused absences on finalized sheets (14 days).
  const atRisk = noShows && noShows.error === null ? new Set(noShows.data.map((n) => n.athleteId)).size : null;

  return (
    <SectionCard title={t("commandCentre.title")} icon={<Gauge />} link={{ href: "/admin/finance/reports", label: t("commandCentre.reports") }}>
      <div className={cn("grid grid-cols-2 gap-2.5 sm:grid-cols-3", isAdmin ? "xl:grid-cols-6" : "xl:grid-cols-5")}>
        <KpiTile label={t("commandCentre.revenue")} value={revenue === null ? DASH : compact(revenue)}
          hint={t("commandCentre.revenueHint", { currency: cur, month: formatMonth(f.locale, month.from.slice(0, 7)) })}
          tone={revenue && revenue > 0 ? "success" : undefined} href="/admin/finance/reports" />
        <KpiTile label={t("commandCentre.unpaid")} value={unpaid === null ? DASH : compact(unpaid)}
          hint={overdue === null ? cur : t("commandCentre.unpaidHint", { currency: cur, count: overdue })}
          tone={overdue ? "danger" : unpaid ? "warning" : undefined} href="/admin/invoices?status=overdue" />
        <KpiTile label={t("commandCentre.registrations")} value={programs.error === null ? f.number(enrolled) : DASH}
          hint={newThisWeek === null ? undefined : t("commandCentre.registrationsHint", { count: newThisWeek })}
          href="/admin/registrations" />
        <KpiTile label={t("commandCentre.capacity")} value={fill === null ? DASH : f.percent(fill)}
          meter={fill}
          hint={fill === null ? t("commandCentre.capacityNone") : t("commandCentre.capacityHint", { used: f.number(capUsed), total: f.number(capTotal), full })}
          tone={fill !== null && fill >= 0.95 ? "warning" : undefined} href="/admin/programs" />
        {isAdmin && (
          <KpiTile label={t("commandCentre.attendanceRisk")} value={atRisk === null ? DASH : f.number(atRisk)}
            hint={t("commandCentre.attendanceRiskHint")}
            tone={atRisk ? "danger" : "success"} href="/admin/attendance" />
        )}
        <KpiTile label={labels.athletes} value={kpis.error === null ? f.number(kpis.data.activeAthletes) : DASH}
          hint={kpis.error === null ? t("commandCentre.familiesHint", { count: kpis.data.activeFamilies }) : undefined}
          href="/admin/athletes" />
      </div>
    </SectionCard>
  );
}

export function CommandCentreSkeleton() {
  return (
    <div className="section-card p-5">
      <Skeleton className="h-6 w-48" />
      <div className="mt-4 grid grid-cols-2 gap-2.5 sm:grid-cols-3 xl:grid-cols-6">
        {Array.from({ length: 6 }).map((_, i) => (
          <div key={i} className="kpi-tile"><Skeleton className="h-3 w-20" /><Skeleton className="h-10 w-16" /></div>
        ))}
      </div>
    </div>
  );
}
