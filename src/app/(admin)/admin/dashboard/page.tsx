import { Suspense } from "react";
import { Plus } from "lucide-react";
import Link from "next/link";
import { getSessionUser } from "@/lib/auth/get-user";
import { KpiCards, KpiCardsSkeleton } from "@/components/dashboard/kpi-cards";
import { QuickActions } from "@/components/dashboard/quick-actions";
import { DashboardShortcuts } from "@/components/dashboard/shortcuts";
import { ActivityFeed, ActivityFeedSkeleton } from "@/components/dashboard/activity-feed";
import { InvoiceSummary, InvoiceSummarySkeleton } from "@/components/dashboard/invoice-summary";
import { TodaysAttendance, TodaysAttendanceSkeleton } from "@/components/dashboard/todays-attendance";
import { UpcomingSessions, UpcomingSessionsSkeleton } from "@/components/dashboard/upcoming-sessions";
import { RegistrationSummary, RegistrationSummarySkeleton } from "@/components/dashboard/registration-summary";
import { RecentPayments, RecentPaymentsSkeleton } from "@/components/dashboard/recent-payments";
import { FinanceOverview, FinanceOverviewSkeleton } from "@/components/dashboard/finance-overview";
import { getI18n } from "@/lib/i18n/server";
import { HomeHeader, dayLabel } from "@/components/athletic/home-header";
import { AdminQuickTiles, WeekStrip } from "@/components/athletic/admin-today";
import { CommandCentre, CommandCentreSkeleton } from "@/components/athletic/command-centre";
import { SelectionRevenueCard } from "@/components/selection/revenue-card";
import { PlacementsDashboardCard } from "@/components/alumni/placements-card";
import { TeamAttendanceDashboard } from "@/components/attendance/admin/dashboard-cards";
import { BookingDashboardCard } from "@/components/booking/admin/dashboard-card";
import { NeedsYouCard } from "@/components/teams/needs-you-card";

export default async function DashboardPage() {
  const [user, { t, f, ctx }] = await Promise.all([getSessionUser(), getI18n()]);
  const isAdmin = !!user?.roles.includes("admin");

  return (
    <div className="animate-fade-up space-y-6">
      <HomeHeader
        eyebrow={dayLabel(new Date(), ctx.intlLocale, f.timeZone)}
        title={t("adminToday.title")}
        actions={<>
          <Link href="/admin/families" className="btn-pill btn-pill-outline min-h-[44px]">{t("media.dashboard.addFamily")}</Link>
          {isAdmin && <Link href="/admin/athletes/new" className="btn-pill btn-pill-brand min-h-[44px]"><Plus className="h-4 w-4" aria-hidden /> {t("adminToday.quick.addPlayer")}</Link>}
        </>}
      />

      {/* Command centre: revenue, unpaid, registrations, capacity, attendance risk */}
      <Suspense fallback={<CommandCentreSkeleton />}><CommandCentre /></Suspense>

      <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
        {isAdmin && <Suspense fallback={null}><NeedsYouCard href="/admin/approvals#needs-you" /></Suspense>}
        {isAdmin && <AdminQuickTiles />}
      </div>

      <Suspense fallback={null}><WeekStrip /></Suspense>

      {/* Shortcuts: everyday jumps, filtered by role and plan */}
      <Suspense fallback={null}>
        <DashboardShortcuts />
      </Suspense>

      {/* Students & money: KPI tiles + charts */}
      <Suspense fallback={<FinanceOverviewSkeleton />}>
        <FinanceOverview />
      </Suspense>

      {/* Revenue straight from selection programmes (e.g. an international team) */}
      <Suspense fallback={null}>
        <SelectionRevenueCard />
      </Suspense>

      {/* Where former players went (alumni & placements) */}
      <Suspense fallback={null}>
        <PlacementsDashboardCard />
      </Suspense>

      {/* KPIs */}
      <Suspense fallback={<KpiCardsSkeleton />}>
        <KpiCards />
      </Suspense>

      {/* Quick actions */}
      <QuickActions />

      {/* Activity + right rail */}
      <div className="grid grid-cols-1 gap-6 lg:grid-cols-3">
        <div className="lg:col-span-2">
          <Suspense fallback={<ActivityFeedSkeleton rows={6} />}>
            <ActivityFeed />
          </Suspense>
        </div>
        <div className="space-y-6">
          <Suspense fallback={<InvoiceSummarySkeleton rows={2} />}>
            <InvoiceSummary />
          </Suspense>
          <Suspense fallback={<TodaysAttendanceSkeleton rows={1} />}>
            <TodaysAttendance />
          </Suspense>
        </div>
      </div>

      {/* Team attendance (admin): today's sessions, awaiting sheets, no-shows, follow-ups */}
      <Suspense fallback={<UpcomingSessionsSkeleton rows={3} />}>
        <TeamAttendanceDashboard />
      </Suspense>

      {/* Bookings: today, awaiting invoice, outstanding, delivery follow-ups (admin / finance) */}
      <Suspense fallback={null}>
        <BookingDashboardCard />
      </Suspense>

      {/* Operational lists */}
      <div className="grid grid-cols-1 gap-6 lg:grid-cols-3">
        <Suspense fallback={<UpcomingSessionsSkeleton rows={4} />}>
          <UpcomingSessions />
        </Suspense>
        <Suspense fallback={<RegistrationSummarySkeleton rows={4} />}>
          <RegistrationSummary />
        </Suspense>
        <Suspense fallback={<RecentPaymentsSkeleton rows={4} />}>
          <RecentPayments />
        </Suspense>
      </div>
    </div>
  );
}
