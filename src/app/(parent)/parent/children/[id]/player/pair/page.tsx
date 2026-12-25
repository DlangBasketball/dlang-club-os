import Link from "next/link";
import { notFound } from "next/navigation";
import { ChevronLeft } from "lucide-react";
import { ErrorState } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { AllowsList } from "@/components/player-access/allows-list";
import { PairingPanel } from "@/components/player-access/pairing-panel";
import { loadGuardianAccounts, playerPortalOn } from "@/components/player-access/load";
import { accountActions } from "@/components/player-access/rules";
import { getI18n } from "@/lib/i18n/server";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerAccess.pair.title") };
}

/**
 * "Set up my child's phone" (spec S1): approval + QR / 8-character code valid
 * 10 minutes. Only a guardian of the child, only when no login exists yet or
 * for re-pairing a phone-managed login.
 */
export default async function PairPage({ params }: { params: Promise<{ id: string }> }) {
  if (!(await playerPortalOn())) notFound();
  const { id } = await params;
  const { t } = await getI18n();
  const accounts = await loadGuardianAccounts();
  if (!accounts.ok) return <ErrorState title={t("playerAccess.common.loadError")} />;
  const a = accounts.data.find((x) => x.athleteId === id);
  if (!a) notFound();
  const can = accountActions(a);

  return (
    <div className="animate-fade-up mx-auto max-w-md space-y-4" data-testid="pair-page">
      <Link href={`/parent/children/${a.athleteId}/player`} className="inline-flex min-h-11 items-center gap-1 text-sm text-text-muted hover:text-text">
        <ChevronLeft className="h-4 w-4" aria-hidden /> {t("playerAccess.child.title", { child: a.firstName })}
      </Link>
      <div>
        <h1 className="font-display text-2xl font-semibold text-text">{t("playerAccess.pair.title")}</h1>
        <p className="mt-2 text-sm text-text-muted">{t("playerAccess.pair.intro", { child: a.firstName })}</p>
      </div>
      {can.pair ? (
        <SectionCard>
          <PairingPanel athleteId={a.athleteId} child={a.firstName} allows={<AllowsList />} />
        </SectionCard>
      ) : (
        <ErrorState title={t("playerAccess.pair.notAvailable", { child: a.firstName })} />
      )}
    </div>
  );
}
