import Link from "next/link";
import { notFound } from "next/navigation";
import { ChevronLeft, KeyRound, Mail, ShieldCheck, ShieldOff, Smartphone } from "lucide-react";
import { Badge, Button, EmptyState, ErrorState } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { AllowsList } from "@/components/player-access/allows-list";
import { ApproveAccountButton, InviteByEmailForm, RevokeAccountForm, SignOutDevicesButton } from "@/components/player-access/account-actions";
import { loadDevices, loadGuardianAccounts, loadSelfBooking, playerPortalOn } from "@/components/player-access/load";
import { SelfBookingCard } from "@/components/player-access/self-booking-card";
import { accountActions, deviceLabel } from "@/components/player-access/rules";
import { getI18n } from "@/lib/i18n/server";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerAccess.common.playerApp") };
}

const TONE = { none: "neutral", pending: "warning", active: "success", revoked: "danger" } as const;

/**
 * Parent app: one child's player login (spec S1-S3, guardian side). Shows the
 * status, then only the actions that status allows: set up the phone (QR
 * code), invite by e-mail, approve, revoke, and the signed-in phones. A child
 * that is not the signed-in guardian's gives 404 (no data leak). With the
 * `player_portal` flag off the page does not exist.
 */
export default async function ChildPlayerPage({ params }: { params: Promise<{ id: string }> }) {
  if (!(await playerPortalOn())) notFound();
  const { id } = await params;
  const { t, f } = await getI18n();
  const accounts = await loadGuardianAccounts();
  if (!accounts.ok) return <ErrorState title={t("playerAccess.common.loadError")} />;
  const a = accounts.data.find((x) => x.athleteId === id);
  if (!a) notFound();
  const child = a.firstName;
  const can = accountActions(a);
  const [devices, selfBooking] = await Promise.all([
    can.devices ? loadDevices(a.athleteId) : Promise.resolve(null),
    a.status === "active" ? loadSelfBooking(a.athleteId) : Promise.resolve(null),
  ]);

  return (
    <div className="animate-fade-up mx-auto max-w-2xl space-y-4" data-testid="child-player-page">
      <Link href={`/parent/children/${a.athleteId}`} className="inline-flex min-h-11 items-center gap-1 text-sm text-text-muted hover:text-text">
        <ChevronLeft className="h-4 w-4" aria-hidden /> {t("playerAccess.child.back", { child })}
      </Link>
      <div>
        <div className="text-[11px] font-medium uppercase tracking-[0.18em] text-brand-primary">{t("playerAccess.common.playerApp")}</div>
        <h1 className="mt-1 font-display text-2xl font-semibold text-text sm:text-3xl">{t("playerAccess.child.title", { child })}</h1>
        <p className="mt-2 text-sm text-text-muted">{t("playerAccess.child.intro", { child })}</p>
      </div>

      <SectionCard title={t("playerAccess.child.statusTitle")} icon={<ShieldCheck />}
        actions={<Badge tone={TONE[a.status]} dot data-testid="account-status">{t(`playerAccess.common.status.${a.status}`)}</Badge>}>
        <div className="space-y-2 text-sm text-text-secondary">
          {a.status === "none" && <p>{t("playerAccess.child.noAccount", { child })}</p>}
          {a.status === "pending" && <p>{t("playerAccess.child.pendingHint", { child })}</p>}
          {a.status === "revoked" && <p>{t("playerAccess.child.revokedHint", { child })}</p>}
          {a.method && <p className="text-text-muted">{t(`playerAccess.common.method.${a.method}`)}</p>}
          {a.status === "active" && a.approvedAt && <p className="text-text-muted">{t("playerAccess.child.approvedOn", { when: f.dateTime(a.approvedAt) })}</p>}
          {a.status === "revoked" && a.revokedAt && <p className="text-text-muted">{t("playerAccess.child.revokedOn", { when: f.dateTime(a.revokedAt) })}</p>}
          {a.status === "pending" && a.expiresAt && <p className="text-text-muted">{t("playerAccess.child.pendingUntil", { when: f.date(a.expiresAt) })}</p>}
          {a.status === "revoked" && !a.canReapprove && <p className="text-text-muted">{t("playerAccess.child.revokedByOther")}</p>}
        </div>
        {(can.approve || can.restore) && (
          <div className="mt-4 space-y-3">
            <AllowsList />
            <ApproveAccountButton athleteId={a.athleteId} child={child} size="lg" block restore={can.restore} />
          </div>
        )}
      </SectionCard>

      {(can.pair || can.invite) && (
        <SectionCard title={t("playerAccess.child.options", { child })} icon={<KeyRound />}>
          <div className="space-y-5">
            {can.pair && (
              <div className="space-y-2">
                <h3 className="flex items-center gap-2 text-sm font-semibold text-text"><Smartphone className="h-4 w-4 text-brand-primary" aria-hidden /> {t("playerAccess.pair.title")}</h3>
                <p className="text-sm text-text-muted">{t("playerAccess.pair.intro", { child })}</p>
                <Link href={`/parent/children/${a.athleteId}/player/pair`} className="block">
                  <Button size="lg" className="w-full" data-testid="open-pair">{t("playerAccess.pair.title")}</Button>
                </Link>
              </div>
            )}
            {can.invite && (
              <div className="space-y-2 border-t border-border-soft pt-5">
                <h3 className="flex items-center gap-2 text-sm font-semibold text-text"><Mail className="h-4 w-4 text-brand-primary" aria-hidden /> {t("playerAccess.invite.title")}</h3>
                <p className="text-sm text-text-muted">{t("playerAccess.invite.intro", { child })}</p>
                <InviteByEmailForm athleteId={a.athleteId} child={child} pendingNote={t("playerAccess.invite.pendingNote", { child })} />
              </div>
            )}
          </div>
        </SectionCard>
      )}

      {selfBooking?.ok && selfBooking.data && <SelfBookingCard view={selfBooking.data} child={child} />}

      {can.devices && (
        <SectionCard title={t("playerAccess.devices.title")} icon={<Smartphone />}>
          {devices && !devices.ok ? (
            <ErrorState compact title={t("playerAccess.common.loadError")} />
          ) : !devices?.data?.length ? (
            <EmptyState title={t("playerAccess.devices.empty")} />
          ) : (
            <div className="space-y-3">
              <ul className="divide-y divide-border-soft" data-testid="devices">
                {devices.data.map((d) => (
                  <li key={d.id} className="flex min-h-11 items-center gap-3 py-2 text-sm">
                    <Smartphone className="h-4 w-4 shrink-0 text-text-muted" aria-hidden />
                    <span className="min-w-0 flex-1">
                      <span className="block truncate text-text">{deviceLabel(d.userAgent) ?? t("playerAccess.devices.device")}</span>
                      <span className="block text-xs text-text-muted">{t("playerAccess.devices.lastSeen", { when: f.relative(d.lastSeenAt ?? d.createdAt) })}</span>
                    </span>
                  </li>
                ))}
              </ul>
              <SignOutDevicesButton athleteId={a.athleteId} child={child} />
            </div>
          )}
        </SectionCard>
      )}

      {can.revoke && (
        <SectionCard title={t("playerAccess.revoke.title")} icon={<ShieldOff />}>
          <p className="mb-3 text-sm text-text-secondary">{t("playerAccess.revoke.body", { child })}</p>
          <RevokeAccountForm athleteId={a.athleteId} child={child} />
        </SectionCard>
      )}
    </div>
  );
}
