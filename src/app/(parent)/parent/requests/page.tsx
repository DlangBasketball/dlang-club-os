import { notFound } from "next/navigation";
import { Inbox } from "lucide-react";
import { EmptyState, ErrorState } from "@/components/ui";
import { RequestCard, type RequestCardData } from "@/components/player-access/request-card";
import { loadGuardianRequests, playerPortalOn } from "@/components/player-access/load";
import { requestPayPath, requestTotal, sortRequests } from "@/components/player-access/rules";
import { getI18n } from "@/lib/i18n/server";
import type { GuardianRequest } from "@/lib/player/contract";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerAccess.requests.title") };
}

/**
 * Parent requests inbox (spec S5/S6): camps and personal training the
 * children asked for in the player app. Waiting ones first, with the price
 * (guardians only, record currency) and approve-and-pay / decline; then the
 * last 30 days. With the `player_portal` flag off the page does not exist.
 */
export default async function ParentRequestsPage() {
  if (!(await playerPortalOn())) notFound();
  const [{ t, f }, res] = await Promise.all([getI18n(), loadGuardianRequests()]);

  const toCard = (r: GuardianRequest): RequestCardData => {
    const total = requestTotal(r);
    return {
      id: r.consentRequestId,
      child: r.athleteFirstName,
      status: r.status,
      heldUntil: r.expiresAt ? f.dateTime(r.expiresAt) : null,
      items: r.items.map((i) => ({
        kind: i.kind,
        title: i.title,
        when: i.startsAt && i.endsAt
          ? (i.kind === "camp" ? f.dateRange(i.startsAt, i.endsAt) : `${f.dateTime(i.startsAt)}`)
          : i.startsAt ? f.dateTime(i.startsAt) : null,
        price: typeof i.amount === "number" && i.currency ? f.money(i.amount, i.currency) : null,
      })),
      total: total ? f.money(total.amount, total.currency) : null,
      forms: r.consentForms.map((x) => ({ key: x.key, title: x.title, version: x.version, required: x.required })),
      payPath: requestPayPath(r),
      selfBooked: Boolean(r.selfBookedAt),
      athleteId: r.athleteId,
    };
  };

  return (
    <div className="animate-fade-up mx-auto max-w-2xl space-y-4" data-testid="requests-page">
      <div>
        <h1 className="font-display text-2xl font-semibold text-text sm:text-3xl">{t("playerAccess.requests.title")}</h1>
        <p className="mt-2 text-sm text-text-muted">{t("playerAccess.requests.intro")}</p>
      </div>
      {!res.ok ? (
        <ErrorState title={t("playerAccess.common.loadError")} />
      ) : (() => {
        const { open, past } = sortRequests(res.data);
        if (!open.length && !past.length) {
          return <EmptyState icon={<Inbox />} title={t("playerAccess.requests.empty")} description={t("playerAccess.requests.emptyHint")} />;
        }
        return (
          <>
            {open.length > 0 ? (
              <div className="space-y-3">{open.map((r) => <RequestCard key={r.consentRequestId} r={toCard(r)} />)}</div>
            ) : (
              <EmptyState icon={<Inbox />} title={t("playerAccess.requests.empty")} />
            )}
            {past.length > 0 && (
              <section className="space-y-3" aria-labelledby="past-requests">
                <h2 id="past-requests" className="section-title">{t("playerAccess.requests.history")}</h2>
                {past.map((r) => <RequestCard key={r.consentRequestId} r={toCard(r)} />)}
              </section>
            )}
          </>
        );
      })()}
    </div>
  );
}
