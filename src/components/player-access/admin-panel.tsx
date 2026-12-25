import Link from "next/link";
import { Smartphone } from "lucide-react";
import { Badge, Card, CardBody, CardHeader, CardTitle } from "@/components/ui";
import type { Formatter } from "@/lib/format";
import type { Translator } from "@/lib/i18n/translator";
import type * as C from "@/lib/player/contract";
import { adminPanelActions, type AdminPlayerAccountView } from "@/lib/player/admin";
import { AdminInviteForm, AssistedApprovalForm } from "./admin-forms";
import { AdminSelfBookingForm } from "./admin-self-booking";
import { RevokeAccountForm, SignOutDevicesButton } from "./account-actions";
import { PairingPanel } from "./pairing-panel";

/**
 * Admin athlete page, "Player app" panel (founder request 2026-12-22): status,
 * how the login was made, who approved and when, the signed-in phones, and
 * the admin actions: set up the login for the family (invite / pairing code,
 * no approval given), confirm approval on behalf of a named guardian
 * (assisted consent), pause access. Rendered only when the portal is on.
 */
function Row({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="flex flex-col gap-0.5 border-b border-border-soft py-2 last:border-0 sm:flex-row sm:items-baseline sm:justify-between sm:gap-4">
      <dt className="text-xs text-text-muted">{label}</dt>
      <dd className="text-sm text-text sm:text-right">{children}</dd>
    </div>
  );
}

function Section({ title, children, open, testId }: { title: string; children: React.ReactNode; open?: boolean; testId?: string }) {
  return (
    <details open={open} className="group rounded-md border border-border bg-surface-elevated" data-testid={testId}>
      <summary className="flex min-h-11 cursor-pointer list-none items-center justify-between px-4 py-2 text-sm font-semibold text-text">
        {title}
        <span aria-hidden className="text-text-muted transition-transform group-open:rotate-90">›</span>
      </summary>
      <div className="space-y-3 border-t border-border px-4 py-3">{children}</div>
    </details>
  );
}

export function AdminPlayerAppPanel({ view: v, devices, today, t, f, selfBooking }: {
  view: AdminPlayerAccountView; devices: C.PlayerDevice[]; today: string; t: Translator; f: Formatter;
  /** "Book and pay in the app" (109900), for an active minor's account. */
  selfBooking?: C.GuardianSelfBookingView | null;
}) {
  const child = v.firstName;
  const can = adminPanelActions(v);
  const tone = v.status === "active" ? (v.unconfirmed ? "warning" : "success") : v.status === "pending" ? "warning" : v.status === "revoked" ? "danger" : "neutral";
  const statusLabel = {
    none: t("playerAccess.admin.status.none"),
    pending: t("playerAccess.admin.status.pending"),
    active: t("playerAccess.admin.status.active"),
    revoked: t("playerAccess.admin.status.revoked"),
  }[v.status];
  const methodLabel = v.method ? {
    email: t("playerAccess.admin.method.email"),
    device: t("playerAccess.admin.method.device"),
    legacy: t("playerAccess.admin.method.legacy"),
    self_join: t("playerAccess.admin.method.self_join"),
  }[v.method] : null;
  const channelText = (c: "in_person" | "phone" | "email" | "paper_form") => ({
    in_person: t("playerAccess.admin.assist.channels.in_person"),
    phone: t("playerAccess.admin.assist.channels.phone"),
    email: t("playerAccess.admin.assist.channels.email"),
    paper_form: t("playerAccess.admin.assist.channels.paper_form"),
  })[c];
  const revoker = v.guardians.find((g) => g.isRevoker);
  const restore = can.assistKind === "restore";

  return (
    <Card data-testid="admin-player-app">
      <CardHeader>
        <CardTitle className="flex items-center gap-2"><Smartphone className="h-4 w-4" aria-hidden /> {t("playerAccess.admin.title")}</CardTitle>
        <Badge tone={tone} dot data-testid="admin-player-status">{statusLabel}</Badge>
      </CardHeader>
      <CardBody className="space-y-4">
        {!v.featureOn ? (
          <p className="text-sm text-text-muted">{t("playerAccess.admin.featureOff")}</p>
        ) : (
          <>
            <p className="text-sm text-text-secondary">{t("playerAccess.admin.intro", { child })}</p>
            {v.status !== "none" && (
              <dl data-testid="admin-player-details">
                {methodLabel && <Row label={t("playerAccess.admin.loginLabel")}>{methodLabel}</Row>}
                <Row label={t("playerAccess.admin.approvedLabel")}>
                  {v.approvedAt
                    ? (v.approvedByName ? t("playerAccess.admin.approvedBy", { name: v.approvedByName, date: f.date(v.approvedAt) }) : t("playerAccess.admin.approvedOn", { date: f.date(v.approvedAt) }))
                    : t("playerAccess.admin.notApproved")}
                </Row>
                {v.unconfirmed && v.confirmBy && <Row label={t("playerAccess.admin.status.active")}>{t("playerAccess.admin.unconfirmed", { date: f.date(v.confirmBy) })}</Row>}
                {v.status === "pending" && v.expiresAt && <Row label={t("playerAccess.admin.expiresLabel")}>{f.date(v.expiresAt)}</Row>}
                {v.status === "revoked" && v.revokedAt && (
                  <Row label={t("playerAccess.admin.revokedLabel")}>
                    {v.revokedBy === "guardian" ? t("playerAccess.admin.revokedBy.guardian", { name: v.revokedByName ?? "", date: f.date(v.revokedAt) })
                      : v.revokedBy === "staff" ? t("playerAccess.admin.revokedBy.staff", { name: v.revokedByName ?? "", date: f.date(v.revokedAt) })
                      : v.revokedBy === "family_contact" ? t("playerAccess.admin.revokedBy.family_contact", { date: f.date(v.revokedAt) })
                      : t("playerAccess.admin.revokedBy.system", { date: f.date(v.revokedAt) })}
                  </Row>
                )}
              </dl>
            )}
            {v.lastAssisted && (
              <p className="text-xs text-text-muted" data-testid="admin-player-last-assisted">
                {t("playerAccess.admin.lastAssisted", {
                  guardian: v.lastAssisted.guardianName ?? "—",
                  channel: channelText(v.lastAssisted.channel),
                  date: f.date(v.lastAssisted.confirmedOn),
                  admin: v.lastAssisted.recordedByName ?? "—",
                })}
                {!v.lastAssisted.noticeSentAt && <> {t("playerAccess.admin.noticeQueued")}</>}
              </p>
            )}

            {v.guardianOnly && v.status !== "active" && v.status !== "none" && (
              <div role="status" className="rounded-md border border-info/30 bg-info-soft p-3 text-sm text-text" data-testid="admin-player-coppa">
                <p className="font-medium">{t("playerAccess.admin.guardianOnly")}</p>
                <p className="mt-1 text-text-secondary">{t("playerAccess.admin.guardianOnlyHint")}</p>
              </div>
            )}
            {v.status === "revoked" && v.restoreNeedsForm && !v.guardianOnly && (
              <p className="text-sm text-text-secondary" data-testid="admin-player-restore-rule">
                {!v.revokerInFamily && (v.revokedBy === "guardian" || v.revokedBy === "family_contact") ? t("playerAccess.admin.restoreRevokerLeft")
                  : !v.hasLogin ? t("playerAccess.admin.restoreNoLogin")
                  : v.revokedBy === "guardian" ? t("playerAccess.admin.restoreRule", { name: revoker?.name ?? v.revokedByName ?? "" })
                  : v.revokedBy === "family_contact" ? t("playerAccess.admin.restoreRuleContact") : null}
              </p>
            )}
            {v.duplicateOfPaused && v.status !== "active" && (
              <p className="text-sm text-warning" data-testid="admin-player-duplicate-paused">{t("playerAccess.admin.duplicateOfPaused")}</p>
            )}
            {(v.status === "pending" || v.unconfirmed || v.status === "revoked") && v.hasLogin && v.guardians.some((g) => g.tooNew) && (
              <p className="text-sm text-text-secondary" data-testid="admin-player-guardian-too-new">{t("playerAccess.admin.guardianTooNew")}</p>
            )}
            {(v.status === "pending" || v.unconfirmed || v.status === "revoked") && v.hasLogin && v.guardians.length === 0 && (
              <p className="text-sm text-warning">{t("playerAccess.admin.noGuardians")}</p>
            )}

            {can.assist && (
              <Section title={restore ? t("playerAccess.admin.assist.restoreTitle") : t("playerAccess.admin.assist.title")} open testId="admin-player-assist">
                <AssistedApprovalForm athleteId={v.athleteId} child={child} guardians={v.guardians} today={today} restore={restore} />
              </Section>
            )}

            {can.setup && (
              <div className="space-y-3" data-testid="admin-player-setup">
                <h3 className="text-sm font-semibold text-text">{t("playerAccess.admin.setup.title")}</h3>
                <Section title={t("playerAccess.admin.setup.inviteTitle")} testId="admin-player-invite">
                  <p className="text-sm text-text-secondary">{t("playerAccess.admin.setup.inviteHint", { age: v.approvalAge })}</p>
                  <AdminInviteForm athleteId={v.athleteId} />
                </Section>
                <Section title={t("playerAccess.admin.setup.pairTitle")} testId="admin-player-pair">
                  <PairingPanel athleteId={v.athleteId} child={child} mode="admin"
                                allows={<p>{t("playerAccess.admin.setup.pairHint", { age: v.approvalAge })}</p>} />
                </Section>
              </div>
            )}

            {selfBooking && !selfBooking.adult && v.status === "active" && (
              <Section title={t("playerAccess.selfBooking.title")} testId="admin-player-self-booking">
                <p className="text-sm text-text" data-testid="admin-self-booking-state">
                  {selfBooking.allowed ? t("playerAccess.selfBooking.admin.stateOn", { child })
                    : selfBooking.offLinked ? t("playerAccess.selfBooking.admin.statePausedLinked", { child })
                    : t("playerAccess.selfBooking.admin.stateOff", { child })}
                  {selfBooking.monthlyLimit !== null && <> {t("playerAccess.selfBooking.admin.limit", { amount: f.money(selfBooking.monthlyLimit, selfBooking.currency || f.currency) })}</>}
                </p>
                {!selfBooking.clubEnabled ? (
                  <p className="text-sm text-text-muted">{t("playerAccess.selfBooking.note.clubOff")}</p>
                ) : selfBooking.reason === "below_floor" ? (
                  <p className="text-sm text-text-muted">{t("playerAccess.selfBooking.note.belowFloor", { child, floor: selfBooking.legalFloor })}</p>
                ) : (
                  <AdminSelfBookingForm view={selfBooking} guardians={v.guardians} child={child} today={today} />
                )}
              </Section>
            )}

            {v.hasLogin && v.status !== "none" && (
              <Section title={t("playerAccess.admin.devicesTitle")} testId="admin-player-devices">
                {devices.length === 0 ? (
                  <p className="text-sm text-text-muted">{t("playerAccess.admin.devicesNone")}</p>
                ) : (
                  <ul className="space-y-1.5">
                    {devices.map((d) => (
                      <li key={d.id} className="text-sm text-text">
                        <span className="block truncate text-text-secondary">{d.userAgent ?? "—"}</span>
                        <span className="text-xs text-text-muted">{t("playerAccess.admin.deviceSeen", { date: f.dateTime(d.lastSeenAt ?? d.createdAt) })}</span>
                      </li>
                    ))}
                  </ul>
                )}
                {devices.length > 0 && <SignOutDevicesButton athleteId={v.athleteId} child={child} />}
              </Section>
            )}

            {v.hasLogin && (v.status === "active" || v.status === "pending") && (
              <Section title={t("playerAccess.admin.pauseTitle")} testId="admin-player-pause">
                <RevokeAccountForm athleteId={v.athleteId} child={child} />
              </Section>
            )}

            <Link href="/admin/settings/player-app/accounts" className="inline-block text-xs text-brand-primary hover:underline">
              {t("playerAccess.admin.followUpLink")}
            </Link>
          </>
        )}
      </CardBody>
    </Card>
  );
}
