import * as React from "react";
import Link from "next/link";
import { Hourglass, PauseCircle, RefreshCw, LogOut } from "lucide-react";
import { BrandMark } from "@/components/layout/brand-mark";
import type { Translator } from "@/lib/i18n/translator";

/**
 * Full-screen account state of the player portal (spec §3.2, S2/S3):
 *  - "pending": the login exists but a guardian has not approved it yet;
 *  - "revoked": a guardian paused the access.
 * Friendly, no data at all (no schedule, no team, no names other than the
 * player's own first name), a "Check again" link and sign out. Works on a
 * 390 px phone without the app shell.
 */
export function AccountStateScreen({
  state,
  firstName,
  t,
  checkHref = "/player/home",
}: {
  state: "pending" | "revoked";
  firstName: string | null;
  t: Translator;
  checkHref?: string;
}) {
  const pending = state === "pending";
  const Icon = pending ? Hourglass : PauseCircle;
  const title = pending ? t("playerPortal.state.pendingTitle") : t("playerPortal.state.revokedTitle");
  const body = pending ? t("playerPortal.state.pendingBody") : t("playerPortal.state.revokedBody");
  return (
    <div className="app-athletic mx-auto flex min-h-dvh max-w-md flex-col px-5 pb-10 pt-6" data-testid={`player-state-${state}`}>
      <BrandMark compact />
      <main id="main" className="flex flex-1 flex-col items-center justify-center gap-6 text-center">
        <span aria-hidden className="inline-flex h-20 w-20 items-center justify-center rounded-full bg-brand-primary-soft text-brand-primary">
          <Icon className="h-10 w-10" />
        </span>
        <div className="space-y-3">
          {firstName && <p className="athletic-eyebrow text-text-muted">{t("playerPortal.state.hello", { name: firstName })}</p>}
          <h1 className="athletic-title text-[40px] leading-none text-text">{title}</h1>
          <p className="mx-auto max-w-xs text-base text-text-secondary">{body}</p>
          <p className="mx-auto max-w-xs text-sm text-text-muted">{pending ? t("playerPortal.state.pendingHint") : t("playerPortal.state.revokedHint")}</p>
        </div>
        <div className="flex w-full max-w-xs flex-col gap-3">
          <Link href={checkHref as never} className="btn-pill btn-pill-brand w-full" prefetch={false}>
            <RefreshCw className="h-4 w-4" aria-hidden />{t("playerPortal.state.checkAgain")}
          </Link>
          <form action="/auth/signout" method="post">
            <button type="submit" className="btn-pill btn-pill-outline w-full">
              <LogOut className="h-4 w-4" aria-hidden />{t("shell.signOut")}
            </button>
          </form>
        </div>
      </main>
    </div>
  );
}
