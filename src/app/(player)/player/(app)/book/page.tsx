import Link from "next/link";
import { notFound } from "next/navigation";
import { ClipboardList, Dumbbell, Inbox, Tent } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { ErrorState } from "@/components/ui";
import { UpcomingBookings } from "@/components/booking/portal/family-bookings";
import { RequestList } from "@/components/player/request-list";
import { getPlayerBookings } from "@/lib/booking/data";
import { flattenUpcoming } from "@/lib/booking/portal";
import { getI18n } from "@/lib/i18n/server";
import { cancelPlayerRequest, payMyInvoice } from "../../_lib/actions";
import { playerData } from "../../_lib/data";
import { activePortalAccount, safe } from "../../_lib/load";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.book.title") };
}

/**
 * Book (spec §3.5 nav): camps and personal training (request for minors,
 * the adult flow for 18+), the player's requests with their status, and the
 * booked sessions (the former /player/bookings). Never a price.
 */
export default async function PlayerBookPage({ searchParams }: { searchParams?: Promise<{ paid?: string }> }) {
  const paid = (await searchParams)?.paid === "1";
  const [{ t, f }, account] = await Promise.all([getI18n(), activePortalAccount()]);
  if (!account) notFound();
  const [requests, bookings, self] = await Promise.all([
    safe(() => playerData.listPlayerRequests(), "requests"),
    getPlayerBookings(),
    safe(() => playerData.getPlayerSelfBookingStatus(), "selfBooking"),
  ]);
  const selfOn = Boolean(self.data?.allowed);
  const tiles = [
    { href: "/player/book/camps", label: t("playerPortal.book.camps"), hint: t("playerPortal.book.campsHint"), Icon: Tent },
    { href: "/player/book/training", label: t("playerPortal.book.training"), hint: t("playerPortal.book.trainingHint"), Icon: Dumbbell },
  ];
  return (
    <div className="animate-fade-up space-y-4">
      <header>
        <p className="athletic-eyebrow text-text-muted">{t("playerPortal.book.eyebrow")}</p>
        <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.book.title")}</h1>
        <p className="mt-2 text-sm text-text-muted">{account.isAdult ? t("playerPortal.book.introAdult") : selfOn ? t("playerPortal.selfBooking.introMinor") : t("playerPortal.book.introMinor")}</p>
        {!account.isAdult && selfOn && self.data?.hasLimit && (
          <p className="mt-1 text-xs text-text-muted" data-testid="self-limit-note">
            {self.data.limitLeft ? t("playerPortal.selfBooking.limitNote") : t("playerPortal.selfBooking.limitReached")}
          </p>
        )}
      </header>
      {paid && <p role="status" className="rounded-md border border-success/30 bg-success-soft p-3 text-sm text-success" data-testid="paid-banner">{t("playerPortal.selfBooking.paidBanner")}</p>}
      <nav aria-label={t("playerPortal.book.title")} className="grid grid-cols-2 gap-3">
        {tiles.map((q) => (
          <Link key={q.href} href={q.href as never} className="card-tile flex flex-col items-center gap-2 px-3 py-4 text-center transition active:scale-95 hover:border-border-strong">
            <q.Icon className="h-6 w-6 text-brand-primary" aria-hidden />
            <span className="text-base font-bold text-text">{q.label}</span>
            <span className="text-xs text-text-muted">{q.hint}</span>
          </Link>
        ))}
      </nav>

      <SectionCard title={t("playerPortal.requests.title")} icon={<Inbox />}>
        {requests.error ? (
          <p className="text-sm text-text-muted">{t("playerPortal.common.loadError")}</p>
        ) : requests.data.length === 0 ? (
          <p className="text-sm text-text-muted">{t("playerPortal.requests.empty")}</p>
        ) : (
          <RequestList requests={requests.data} onCancel={cancelPlayerRequest} onPay={payMyInvoice} />
        )}
      </SectionCard>

      <SectionCard title={t("playerPortal.book.booked")} icon={<ClipboardList />}>
        {bookings.error || !bookings.data ? (
          <ErrorState compact title={t("bookingPortal.family.loadError")} message={t("bookingPortal.family.loadErrorHint")} />
        ) : (
          <UpcomingBookings rows={flattenUpcoming([bookings.data])} t={t} f={f} showChild={false} />
        )}
      </SectionCard>
    </div>
  );
}
