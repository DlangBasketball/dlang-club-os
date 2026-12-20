import Link from "next/link";
import { UserCircle, Receipt, Bell, ChevronRight, CalendarClock, MapPin, FileText, ClipboardList } from "lucide-react";
import { PageHeader, Card, CardBody, Badge, EmptyState, ErrorState } from "@/components/ui";
import { getParentDashboard } from "@/lib/data/parent";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { InstallAppPrompt } from "@/components/pwa/install-app-prompt";
import { HomeHeader, NumberTile, dayLabel } from "@/components/athletic/home-header";
import { NextUpRsvp } from "@/components/schedule/next-up-rsvp";

export default async function ParentHomePage() {
  const [user, { data, error }, { t, f, ctx }] = await Promise.all([getSessionUser(), getParentDashboard(), getI18n()]);
  if (error) return (<div className="animate-fade-up"><PageHeader title={t("nav.home")} /><ErrorState title={t("dashboard.loadError")} message={error} /></div>);
  const d = data!;
  const first = user?.fullName?.split(" ")[0] ?? t("dashboard.greetingFallback");

  return (
    <div className="animate-fade-up space-y-6">
      <HomeHeader eyebrow={dayLabel(new Date(), ctx.intlLocale, f.timeZone)} title={t("dashboard.greeting", { name: first })} />

      <NextUpRsvp />

      <Link href="/parent/invoices" className="card-tile block p-5 transition-colors hover:border-border-strong">
        <div className="flex items-end justify-between gap-3">
          <div>
            <p className="athletic-eyebrow">{t("parentHome.balanceDue")}</p>
            <p className="athletic-num mt-2 text-[44px] text-text">{f.money(d.openInvoices.balance)}</p>
          </div>
          {d.openInvoices.balance > 0
            ? <span className="pill-tag bg-warning-soft text-warning">{t("parentHome.openInvoices", { count: d.openInvoices.count })}</span>
            : <span className="pill-tag bg-success-soft text-success">{t("parentHome.allSettled")}</span>}
        </div>
      </Link>

      <div className="grid grid-cols-2 gap-3">
        <NumberTile label={t("parentHome.notifications")} value={d.unreadNotifications} hint={t("parentHome.unread")} href="/parent/notifications" />
        <NumberTile label={t("parentHome.activeRegistrations")} value={d.activeRegistrations} hint={t("parentHome.documentsOnFile", { count: d.documentCount })} />
      </div>

      <InstallAppPrompt variant="banner" />

      <section>
        <h2 className="mb-2 text-sm font-semibold text-ink-2">{t("parentHome.myChildren")}</h2>
        {d.children.length === 0 ? (
          <EmptyState icon={<UserCircle className="h-5 w-5" />} title={t("parentHome.noChildren")} description={t("parentHome.noChildrenHint")} />
        ) : (
          <div className="space-y-2">
            {d.children.map((c) => (
              <Link key={c.id} href={`/parent/children/${c.id}`}>
                <Card className="transition active:scale-[0.99] hover:border-maroon/40">
                  <CardBody className="flex items-center gap-3">
                    <div className="flex h-10 w-10 items-center justify-center rounded-full bg-surface-elevated text-maroon"><UserCircle className="h-5 w-5" /></div>
                    <div className="flex-1"><div className="font-medium text-ink">{c.name}</div>{c.age !== null && <div className="text-xs text-ink-3">{t("common.ageYears", { age: c.age })}</div>}</div>
                    <ChevronRight className="h-4 w-4 text-ink-4" />
                  </CardBody>
                </Card>
              </Link>
            ))}
          </div>
        )}
      </section>

      <section>
        <h2 className="mb-2 flex items-center gap-2 text-sm font-semibold text-ink-2"><CalendarClock className="h-4 w-4" /> {t("parentHome.upcomingSessions")}</h2>
        {d.upcomingSessions.length === 0 ? (
          <Card><CardBody className="py-4 text-sm text-ink-3">{t("parentHome.noUpcomingSessions")}</CardBody></Card>
        ) : (
          <Card><CardBody className="p-0">
            {d.upcomingSessions.map((s) => (
              <div key={s.id} className="flex items-center justify-between border-b border-line-soft px-4 py-3 last:border-0">
                <div><div className="text-sm text-ink">{s.programName || t("dashboard.widgets.upcoming.untitled")}</div><div className="text-xs text-ink-3">{f.date(s.startsAt, { weekday: true })} · {f.time(s.startsAt)}{s.location ? ` · ${s.location}` : ""}</div></div>
              </div>
            ))}
          </CardBody></Card>
        )}
      </section>

      <section aria-label={t("parentHome.shortcuts")} className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        {[
          { href: "/parent/invoices", label: t("nav.invoices"), Icon: Receipt },
          { href: "/parent/documents", label: t("nav.documents"), Icon: FileText },
          { href: "/parent/bookings", label: t("nav.bookings"), Icon: ClipboardList },
          { href: "/parent/account", label: t("nav.account"), Icon: UserCircle },
        ].map((q) => (
          <Link key={q.href} href={q.href}>
            <Card className="transition active:scale-95 hover:border-maroon/40">
              <CardBody className="flex flex-col items-center gap-2 py-4 text-center">
                <q.Icon className="h-5 w-5 text-maroon" /><span className="text-xs text-ink-2">{q.label}</span>
              </CardBody>
            </Card>
          </Link>
        ))}
      </section>
    </div>
  );
}
