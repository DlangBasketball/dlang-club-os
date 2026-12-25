import type { Metadata } from "next";
import Link from "next/link";
import { ShieldCheck } from "lucide-react";
import { BrandMark } from "@/components/layout/brand-mark";
import { Badge, Button, Card, CardBody } from "@/components/ui";
import { AllowsList } from "@/components/player-access/allows-list";
import { TokenDecision } from "@/components/player-access/token-decision";
import { loadRevokeView, loadTokenView } from "@/components/player-access/load";
import { isPlayerLinkToken } from "@/components/player-access/pairing";
import { getSessionUser } from "@/lib/auth/get-user";
import { getTenant } from "@/lib/tenant/server";
import { getI18n } from "@/lib/i18n/server";

// The link is a credential: never indexed, never sent on as a referrer.
export const metadata: Metadata = { robots: { index: false, follow: false }, referrer: "no-referrer" };
export const dynamic = "force-dynamic";

const TONE = { pending: "warning", active: "success", revoked: "danger" } as const;

/**
 * Player account approval / notice from the e-mail (spec §3.2, S2, S3). The
 * link carries a one-time token (hashed server-side), never an id.
 *  - Revoke link ("now has a login" notice): works signed out; shows the
 *    club, the child's FIRST NAME and what the account allows; one use.
 *  - Approve link (under the approval age): signed out, only the club, what
 *    the account allows and the sign-in button; signed in, a guardian of the
 *    child approves (proves who they are before a minor's account goes live).
 * Unknown, expired or other-club tokens all get the same "not valid" message.
 */
export default async function PlayerConsentPage({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  const [tenant, me] = await Promise.all([getTenant(), getSessionUser()]);
  const { t } = await getI18n(tenant.id);
  const valid = isPlayerLinkToken(token);
  const self = `/consent/player/${encodeURIComponent(token)}`;
  // A revoke link (from the "now has a login" e-mail) works signed out: the
  // safe direction. An approve link needs the guardian signed in.
  const rv = valid ? (await loadRevokeView(token)).data : null;
  const view = valid && me && !rv ? await loadTokenView(token) : null;
  const v = view?.data ?? null;

  return (
    <div className="grain min-h-dvh bg-bg">
      <header className="mx-auto flex max-w-xl items-center px-4 py-6"><BrandMark /></header>
      <main className="mx-auto max-w-xl space-y-5 px-4 pb-12" data-testid="player-consent-page">
        {rv ? (
          <>
            <div>
              <div className="text-xs uppercase tracking-[0.18em] text-brand-primary">{rv.clubName}</div>
              <h1 className="mt-1 font-display text-3xl font-semibold text-text">{t("playerAccess.consentPage.title", { child: rv.athleteFirstName })}</h1>
              <p className="mt-2 text-sm text-text-muted">{t("playerAccess.consentPage.noticeIntro", { child: rv.athleteFirstName, club: rv.clubName })}</p>
            </div>
            <Card><CardBody className="space-y-3 py-5">
              <div className="flex items-center justify-between gap-2">
                <h2 className="text-sm font-semibold text-text">{t("playerAccess.common.allowsTitle")}</h2>
                <Badge tone={TONE[rv.status]} dot>{t(`playerAccess.common.status.${rv.status}`)}</Badge>
              </div>
              <AllowsList messaging={rv.allows.messaging} requests={rv.allows.requests} />
            </CardBody></Card>
            <Card><CardBody className="space-y-4 py-5">
              {rv.status === "revoked" ? (
                <p className="text-sm text-text">{t("playerAccess.consentPage.done.revoked", { child: rv.athleteFirstName })}</p>
              ) : !rv.canRevoke ? (
                <p role="alert" className="text-sm text-text">{t("playerAccess.consentPage.notFound")}</p>
              ) : (
                <TokenDecision token={token} child={rv.athleteFirstName} mode="revoke" />
              )}
              {me && (
                <Link href="/parent/home" className="block"><Button variant="secondary" className="w-full">{t("playerAccess.consentPage.openApp")}</Button></Link>
              )}
            </CardBody></Card>
          </>
        ) : !valid || (me && (!v || !view?.ok)) ? (
          <Card><CardBody className="py-6 text-sm text-text" role="alert">{t("playerAccess.consentPage.notFound")}</CardBody></Card>
        ) : !me || !v ? (
          <>
            <div>
              <div className="text-xs uppercase tracking-[0.18em] text-brand-primary">{tenant.name}</div>
              <h1 className="mt-1 font-display text-3xl font-semibold text-text">{t("playerAccess.consentPage.titleAnonymous")}</h1>
              <p className="mt-2 text-sm text-text-muted">{t("playerAccess.consentPage.introAnonymous", { club: tenant.name })}</p>
            </div>
            <Card><CardBody className="space-y-3 py-5">
              <h2 className="text-sm font-semibold text-text">{t("playerAccess.common.allowsTitle")}</h2>
              <AllowsList />
            </CardBody></Card>
            <Card><CardBody className="space-y-3 py-5">
              <Link href={`/login?redirect=${encodeURIComponent(self)}`} className="block">
                <Button size="lg" className="w-full" data-testid="token-signin">{t("playerAccess.consentPage.signInToApprove")}</Button>
              </Link>
              <p className="text-xs text-text-muted">{t("playerAccess.consentPage.signInHint")}</p>
            </CardBody></Card>
          </>
        ) : (
          <>
            <div>
              <div className="text-xs uppercase tracking-[0.18em] text-brand-primary">{v.clubName}</div>
              <h1 className="mt-1 font-display text-3xl font-semibold text-text">{t("playerAccess.consentPage.title", { child: v.athleteFirstName })}</h1>
              <p className="mt-2 text-sm text-text-muted">
                {v.status === "active"
                  ? t("playerAccess.consentPage.noticeIntro", { child: v.athleteFirstName, club: v.clubName })
                  : t("playerAccess.consentPage.intro", { child: v.athleteFirstName, club: v.clubName })}
              </p>
            </div>
            <Card><CardBody className="space-y-3 py-5">
              <div className="flex items-center justify-between gap-2">
                <h2 className="text-sm font-semibold text-text">{t("playerAccess.common.allowsTitle")}</h2>
                <Badge tone={TONE[v.status]} dot>{t(`playerAccess.common.status.${v.status}`)}</Badge>
              </div>
              <AllowsList />
              {v.consentForm && (
                <details className="text-xs text-text-muted">
                  <summary className="min-h-11 cursor-pointer py-3">{t("playerAccess.common.consentVersion", { version: v.consentForm.version })}</summary>
                  {v.consentForm.body && <p className="whitespace-pre-wrap">{v.consentForm.body}</p>}
                </details>
              )}
            </CardBody></Card>
            <Card><CardBody className="space-y-4 py-5">
              {/* The view answers only to a guardian (a non-guardian gets NOT_GUARDIAN -> "not valid"):
                  no approve right here means the link was used / expired or the account is no longer pending. */}
              {!v.canApprove && v.status === "active" ? (
                <p className="text-sm text-text" data-testid="token-done">{t("playerAccess.consentPage.done.active")}</p>
              ) : !v.canApprove && v.status === "pending" ? (
                <p role="alert" className="text-sm text-text">{t("playerAccess.consentPage.done.expired")}</p>
              ) : v.status === "revoked" ? (
                <p className="text-sm text-text">{t("playerAccess.consentPage.done.revoked", { child: v.athleteFirstName })}</p>
              ) : (
                <>
                  <div className="flex items-start gap-2 text-xs text-text-muted">
                    <ShieldCheck className="mt-0.5 h-4 w-4 shrink-0 text-brand-primary" aria-hidden />
                    <span>{t("playerAccess.consentPage.signedInAs", { email: me.email ?? "" })}</span>
                  </div>
                  <TokenDecision token={token} athleteId={v.athleteId} child={v.athleteFirstName} mode="approve" />
                </>
              )}
              {v.status !== "pending" && (
                <Link href="/parent/home" className="block"><Button variant="secondary" className="w-full">{t("playerAccess.consentPage.openApp")}</Button></Link>
              )}
            </CardBody></Card>
          </>
        )}
        <p className="text-xs text-text-muted">{t("playerAccess.consentPage.privacy")}</p>
      </main>
    </div>
  );
}
