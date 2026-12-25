import Link from "next/link";
import { PageHeader, Button, StatCard, ErrorState } from "@/components/ui";
import { Input } from "@/components/ui";
import { RateBar, ReportCard } from "@/components/reports/report-card";
import { attendanceReport, defaultRange, outstandingReceivables, registrationsByProgram, revenueByProgram, type Range } from "@/lib/sportsops/reports";
import { isDayKey } from "@/lib/sportsops/time";
import { getFormatter, getTranslations } from "@/lib/i18n/server";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("adminReports.title") };
}

export default async function ReportsPage({ searchParams }: { searchParams: Promise<{ from?: string; to?: string }> }) {
  const [f, t] = await Promise.all([getFormatter(), getTranslations()]);
  const sp = await searchParams;
  const def = await defaultRange();
  const range: Range = {
    from: isDayKey(sp.from) ? sp.from : def.from,
    to: isDayKey(sp.to) ? sp.to : def.to,
  };
  if (range.to < range.from) [range.from, range.to] = [range.to, range.from];

  const [att, rev, ar, reg] = await Promise.all([attendanceReport(range), revenueByProgram(range), outstandingReceivables(), registrationsByProgram(range)]);
  const firstErr = att.error ?? rev.error ?? ar.error ?? reg.error;
  if (firstErr) return <div className="animate-fade-up"><PageHeader title={t("adminReports.title")} /><ErrorState message={firstErr} /></div>;

  const empty = t("adminReports.empty");
  const qs = `from=${range.from}&to=${range.to}`;
  const exp = (type: string) => `/admin/reports/export?type=${type}&${qs}`;
  const totals = {
    invoiced: rev.data!.reduce((s, r) => s + r.invoiced, 0),
    collected: rev.data!.reduce((s, r) => s + r.collected, 0),
    outstanding: ar.data!.reduce((s, r) => s + r.balance, 0),
    overdue: ar.data!.filter((r) => r.daysOverdue > 0).reduce((s, r) => s + r.balance, 0),
    marks: att.data!.byTeam.reduce((s, r) => s + r.marks, 0),
    attended: att.data!.byTeam.reduce((s, r) => s + r.present + r.late, 0),
    registrations: reg.data!.reduce((s, r) => s + r.total, 0),
  };
  const overallRate = totals.marks ? Math.round((totals.attended / totals.marks) * 1000) / 10 : null;
  const lowAttendance = att.data!.byAthlete.filter((a) => a.rate != null && a.rate < 70 && a.marks >= 4);

  return (
    <div className="animate-fade-up space-y-6">
      <PageHeader title={t("adminReports.title")} description={t("adminReports.description", { from: f.date(range.from), to: f.date(range.to) })}
        actions={<Link href={`/admin/finance/reports?from=${range.from}&to=${range.to}`}><Button size="sm" variant="secondary">{t("finance.reports.title")}</Button></Link>} />

      <form method="get" className="flex flex-wrap items-end gap-3">
        <div><label htmlFor="from" className="mb-1.5 block text-xs font-medium text-ink-2">{t("adminReports.from")}</label><Input id="from" name="from" type="date" defaultValue={range.from} className="w-44" /></div>
        <div><label htmlFor="to" className="mb-1.5 block text-xs font-medium text-ink-2">{t("adminReports.to")}</label><Input id="to" name="to" type="date" defaultValue={range.to} className="w-44" /></div>
        <Button type="submit" size="sm" variant="secondary" className="h-10">{t("adminReports.update")}</Button>
        <Link href="/admin/reports" className="pb-2.5 text-xs text-ink-3 hover:text-ink">{t("adminReports.reset")}</Link>
      </form>

      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4">
        <StatCard label={t("adminReports.attendanceRate")} value={overallRate == null ? "—" : f.percent(overallRate / 100, 1)} hint={t("adminReports.checkIns", { count: totals.marks })} />
        <StatCard label={t("adminReports.invoiced")} value={f.money(totals.invoiced)} hint={t("adminReports.collectedHint", { amount: f.money(totals.collected) })} />
        <StatCard label={t("adminReports.outstanding")} value={f.money(totals.outstanding)} hint={t("adminReports.overdueHint", { amount: f.money(totals.overdue) })} accent={totals.overdue > 0} />
        <StatCard label={t("adminReports.registrations")} value={String(totals.registrations)} hint={t("adminReports.programsHint", { count: reg.data!.length })} />
      </div>

      <div className="grid grid-cols-1 gap-6 xl:grid-cols-2">
        <ReportCard title={t("adminReports.byTeamTitle")} subtitle={t("adminReports.byTeamSubtitle")} empty={empty}
          exportHref={exp("attendance-teams")} rows={att.data!.byTeam} rowKey={(r) => r.key}
          cols={[
            { header: t("adminReports.colTeamProgram"), cell: (r) => <span className="text-ink">{r.group}</span> },
            { header: t("adminReports.colSessions"), align: "right", cell: (r) => r.sessions },
            { header: t("adminReports.colAbsent"), align: "right", cell: (r) => r.absent },
            { header: t("adminReports.colRate"), align: "right", cell: (r) => <RateBar rate={r.rate} /> },
          ]} />
        <ReportCard title={t("adminReports.revenueTitle")} subtitle={t("adminReports.revenueSubtitle")} empty={empty}
          exportHref={exp("revenue")} rows={rev.data!} rowKey={(r) => r.programId ?? "none"}
          cols={[
            { header: t("adminReports.colProgram"), cell: (r) => <span className="text-ink">{r.programId ? r.program : t("adminReports.unassigned")}</span> },
            { header: t("adminReports.colInvoices"), align: "right", cell: (r) => r.invoices },
            { header: t("adminReports.invoiced"), align: "right", cell: (r) => f.money(r.invoiced) },
            { header: t("adminReports.colCollected"), align: "right", cell: (r) => f.money(r.collected) },
            { header: t("adminReports.colOpen"), align: "right", cell: (r) => f.money(r.outstanding) },
          ]} />
      </div>

      <ReportCard title={t("adminReports.receivablesTitle")} subtitle={t("adminReports.receivablesSubtitle")} empty={empty}
        exportHref={exp("receivables")} rows={ar.data!} rowKey={(r) => r.invoiceId}
        cols={[
          { header: t("adminReports.colInvoice"), cell: (r) => <Link href={`/admin/invoices/${r.invoiceId}`} className="font-mono text-ink hover:text-maroon">{r.number}</Link> },
          { header: t("adminReports.colFamily"), cell: (r) => r.family },
          { header: t("adminReports.colProgram"), cell: (r) => r.program },
          { header: t("adminReports.colDue"), cell: (r) => (r.dueDate ? f.date(r.dueDate) : "—") },
          { header: t("adminReports.colAging"), cell: (r) => <span className={r.daysOverdue > 30 ? "text-danger" : r.daysOverdue > 0 ? "text-warning" : ""}>{r.bucket === "current" ? t("adminReports.agingCurrent") : t("adminReports.agingDays", { bucket: r.bucket })}</span> },
          { header: t("adminReports.colBalance"), align: "right", cell: (r) => <span className="text-ink">{f.money(r.balance, r.currency)}</span> },
        ]} />

      <div className="grid grid-cols-1 gap-6 xl:grid-cols-2">
        <ReportCard title={t("adminReports.registrationsTitle")} subtitle={t("adminReports.registrationsSubtitle")} empty={empty}
          exportHref={exp("registrations")} rows={reg.data!} rowKey={(r) => r.programId}
          cols={[
            { header: t("adminReports.colProgram"), cell: (r) => <span className="text-ink">{r.program}</span> },
            { header: t("adminReports.colConfirmed"), align: "right", cell: (r) => r.confirmed + r.completed },
            { header: t("adminReports.colPending"), align: "right", cell: (r) => r.pending },
            { header: t("adminReports.colWaitlist"), align: "right", cell: (r) => r.waitlist },
            { header: t("adminReports.colFill"), align: "right", cell: (r) => <RateBar rate={r.fill} /> },
          ]} />
        <ReportCard title={t("adminReports.byAthleteTitle")} subtitle={lowAttendance.length ? t("adminReports.byAthleteLow", { count: lowAttendance.length }) : t("adminReports.byAthleteLowest")} empty={empty}
          exportHref={exp("attendance-athletes")} rows={att.data!.byAthlete.slice(0, 25)} rowKey={(r) => r.athleteId}
          cols={[
            { header: t("adminReports.colAthlete"), cell: (r) => <Link href={`/admin/athletes/${r.athleteId}`} className="text-ink hover:text-maroon">{r.name}</Link> },
            { header: t("adminReports.colTeam"), cell: (r) => r.teams || "—" },
            { header: t("adminReports.colSessions"), align: "right", cell: (r) => r.marks },
            { header: t("adminReports.colRate"), align: "right", cell: (r) => <RateBar rate={r.rate} /> },
          ]} />
      </div>
    </div>
  );
}
