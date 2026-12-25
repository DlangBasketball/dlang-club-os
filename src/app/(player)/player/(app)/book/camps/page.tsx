import { notFound } from "next/navigation";
import { Tent } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { EmptyState, ErrorState } from "@/components/ui";
import { CampCard } from "@/components/player/camp-card";
import { CancellationTerms } from "@/components/camps/cancellation-terms";
import { getSessionUser } from "@/lib/auth/get-user";
import { getCancellationTerms } from "@/lib/camps/data";
import type { TermsByLocale } from "@/lib/camps/terms";
import { adultCampHref } from "@/components/player/home-sections";
import { bookingMode } from "@/components/player/view";
import { getI18n } from "@/lib/i18n/server";
import { requestCamp } from "../../../_lib/actions";
import { playerData } from "../../../_lib/data";
import { activePortalAccount, hasParentApp, safe } from "../../../_lib/load";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.camps.title") };
}

/**
 * Camps open for the player's age (spec S5). Minor: "Ask my parent" holds a
 * place for 48 h and asks every guardian (in-app + e-mail); the guardian
 * approves and pays. 18+: "Book" in the adult flow. Never a price.
 */
export default async function PlayerCampsPage() {
  const [{ t }, account, parentApp] = await Promise.all([getI18n(), activePortalAccount(), hasParentApp()]);
  if (!account) notFound();
  const camps = await safe(() => playerData.listPlayerCamps(), "camps");
  const self = await safe(() => playerData.getPlayerSelfBookingStatus(), "selfBooking");
  const mode = bookingMode(account, parentApp, self.data);
  const orgId = (await getSessionUser())?.orgId;
  const terms = orgId && !camps.error ? await getCancellationTerms(orgId, camps.data.map((c) => c.programId)) : new Map<string, TermsByLocale>();
  return (
    <div className="animate-fade-up space-y-4">
      <header>
        <p className="athletic-eyebrow text-text-muted">{t("playerPortal.book.eyebrow")}</p>
        <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.camps.title")}</h1>
        <p className="mt-2 text-sm text-text-muted">{mode === "ask" ? t("playerPortal.camps.introMinor") : mode === "self" ? t("playerPortal.selfBooking.campsIntro") : mode === "book" ? t("playerPortal.camps.introAdult") : t("playerPortal.camps.introOff")}</p>
      </header>
      {camps.error ? (
        <ErrorState title={t("playerPortal.camps.loadErrorTitle")} message={t("playerPortal.common.loadError")} />
      ) : camps.data.length === 0 ? (
        <EmptyState icon={<Tent className="h-5 w-5" />} title={t("playerPortal.camps.empty")} description={t("playerPortal.camps.emptyHint")} />
      ) : (
        <SectionCard>
          <ul className="divide-y divide-border-soft [&>li]:py-4 [&>li:first-child]:pt-0 [&>li:last-child]:pb-0">
            {camps.data.map((c) => (
              <li key={c.editionId}><CampCard camp={c} mode={mode} bookHref={adultCampHref(c.programId)} onRequest={requestCamp} />
                <CancellationTerms items={[{ name: c.programName, terms: terms.get(c.programId) }]} className="mt-3" /></li>
            ))}
          </ul>
        </SectionCard>
      )}
    </div>
  );
}
