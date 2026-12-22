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
import { cancelPlayerRequest } from "../../_lib/actions";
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
export default async function PlayerBookPage() {
  const [{ t, f }, account] = await Promise.all([getI18n(), activePortalAccount()]);
  if (!account) notFound();
  const [requests, bookings] = await Promise.all([safe(() => playerData.listPlayerRequests(), "requests"), getPlayerBookings()]);
  const tiles = [
    { href: "/player/book/camps", label: t("playerPortal.book.camps"), hint: t("playerPortal.book.campsHint"), Icon: Tent },
    { href: "/player/book/training", label: t("playerPortal.book.training"), hint: t("playerPortal.book.trainingHint"), Icon: Dumbbell },
  ];
  return (
    <div className="animate-fade-up space-y-4">
      <header>
        <p className="athletic-eyebrow text-text-muted">{t("playerPortal.book.eyebrow")}</p>
        <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.book.title")}</h1>
        <p className="mt-2 text-sm text-text-muted">{account.isAdult ? t("playerPortal.book.introAdult") : t("playerPortal.book.introMinor")}</p>
      </header>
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
          <RequestList requests={requests.data} onCancel={cancelPlayerRequest} />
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
