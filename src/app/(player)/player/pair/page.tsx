import Link from "next/link";
import { QrCode } from "lucide-react";
import { BrandMark } from "@/components/layout/brand-mark";
import { PairForm } from "@/components/player/pair-form";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { redeemPairingCode } from "../_lib/actions";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.pair.metaTitle") };
}

/**
 * /player/pair: sign this phone in with the code (or QR) a guardian shows in
 * the parent app (spec §3.1 B, S1). Works signed out. The QR opens this page
 * with ?code=..., which pre-fills the field; nothing is redeemed before the
 * child taps the button. A device already signed in with another login is
 * told so (pairing replaces that session on this device).
 */
export default async function PlayerPairPage({ searchParams }: { searchParams: Promise<{ code?: string | string[] }> }) {
  const [{ t }, sp, user] = await Promise.all([getI18n(), searchParams, getSessionUser()]);
  const code = typeof sp.code === "string" ? sp.code : "";
  return (
    <div className="app-athletic mx-auto flex min-h-dvh max-w-md flex-col px-5 pb-10 pt-6">
      <BrandMark compact />
      <main id="main" className="flex flex-1 flex-col items-center justify-center gap-6">
        <span aria-hidden className="inline-flex h-20 w-20 items-center justify-center rounded-full bg-brand-primary-soft text-brand-primary">
          <QrCode className="h-10 w-10" />
        </span>
        <div className="space-y-2 text-center">
          <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.pair.title")}</h1>
          <p className="mx-auto max-w-xs text-base text-text-secondary">{t("playerPortal.pair.body")}</p>
        </div>
        {user && (
          <p role="note" className="w-full rounded-xl border border-warning/30 bg-warning-soft px-3 py-2.5 text-sm text-warning">
            {t("playerPortal.pair.signedInAs")}
          </p>
        )}
        <PairForm initialCode={code} onRedeem={redeemPairingCode} />
        <ol className="w-full list-decimal space-y-1 pl-5 text-sm text-text-muted">
          <li>{t("playerPortal.pair.step1")}</li>
          <li>{t("playerPortal.pair.step2")}</li>
          <li>{t("playerPortal.pair.step3")}</li>
        </ol>
        <p className="text-center text-sm text-text-muted">
          {t("playerPortal.pair.haveEmail")}{" "}
          <Link href="/login" className="font-bold text-brand-primary hover:underline">{t("playerPortal.pair.signIn")}</Link>
        </p>
      </main>
    </div>
  );
}
