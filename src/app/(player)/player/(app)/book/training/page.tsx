import { notFound } from "next/navigation";
import { Dumbbell } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { EmptyState, ErrorState } from "@/components/ui";
import { PtSlotRow } from "@/components/player/pt-slot-row";
import { ADULT_TRAINING_HREF } from "@/components/player/home-sections";
import { bookingMode, slotKey } from "@/components/player/view";
import { getI18n } from "@/lib/i18n/server";
import { requestTraining } from "../../../_lib/actions";
import { playerData } from "../../../_lib/data";
import { activePortalAccount, hasParentApp, safe } from "../../../_lib/load";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.training.title") };
}

/**
 * Personal training (spec S6): free slots of the player's own coaches,
 * grouped per coach. Minor: "Request" (guardian consent, then the coach's
 * approval). 18+: "Book" in the adult flow. Never a price.
 */
export default async function PlayerTrainingPage() {
  const [{ t }, account, parentApp] = await Promise.all([getI18n(), activePortalAccount(), hasParentApp()]);
  if (!account) notFound();
  const read = await safe(() => playerData.getPlayerTrainingCatalog(), "training");
  const mode = bookingMode(account, parentApp);
  const catalog = read.data;
  const tz = catalog?.timezone || account.timezone;
  const byCoach = new Map<string, { name: string; slots: NonNullable<typeof catalog>["slots"] }>();
  for (const s of catalog?.slots ?? []) {
    const g = byCoach.get(s.coachId) ?? { name: s.coachName ?? t("playerPortal.training.yourCoach"), slots: [] };
    g.slots.push(s);
    byCoach.set(s.coachId, g);
  }
  return (
    <div className="animate-fade-up space-y-4">
      <header>
        <p className="athletic-eyebrow text-text-muted">{t("playerPortal.book.eyebrow")}</p>
        <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.training.title")}</h1>
        <p className="mt-2 text-sm text-text-muted">{mode === "ask" ? t("playerPortal.training.introMinor") : mode === "book" ? t("playerPortal.training.introAdult") : t("playerPortal.camps.introOff")}</p>
      </header>
      {read.error ? (
        <ErrorState title={t("playerPortal.training.loadErrorTitle")} message={t("playerPortal.common.loadError")} />
      ) : !catalog || !catalog.enabled || catalog.slots.length === 0 ? (
        <EmptyState icon={<Dumbbell className="h-5 w-5" />} title={t("playerPortal.training.empty")} description={t("playerPortal.training.emptyHint")} />
      ) : (
        [...byCoach.entries()].map(([coachId, { name, slots }]) => (
          <SectionCard key={coachId} title={name} icon={<Dumbbell />}>
            <ul className="divide-y divide-border-soft [&>li]:py-3.5 [&>li:first-child]:pt-1 [&>li:last-child]:pb-0">
              {slots.sort((a, b) => Date.parse(a.startsAt) - Date.parse(b.startsAt)).map((s) => (
                <li key={slotKey(s)}><PtSlotRow slot={s} mode={mode} bookHref={ADULT_TRAINING_HREF} onRequest={requestTraining} timeZone={tz} /></li>
              ))}
            </ul>
          </SectionCard>
        ))
      )}
    </div>
  );
}
