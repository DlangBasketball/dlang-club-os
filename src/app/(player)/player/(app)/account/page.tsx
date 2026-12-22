import Link from "next/link";
import { notFound } from "next/navigation";
import { Eye, LogOut, ShieldCheck, UserCircle } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { getI18n } from "@/lib/i18n/server";
import { activePortalAccount, hasParentApp } from "../../_lib/load";
import { ADULT_TRAINING_HREF } from "@/components/player/home-sections";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.account.title") };
}

/**
 * The player's own account page: how the login was set up, what the
 * guardians can see, sign out of this phone. No e-mail, phone or other
 * personal data is displayed (a paired phone has no real e-mail anyway).
 */
export default async function PlayerAccountPage() {
  const [{ t }, account, parentApp] = await Promise.all([getI18n(), activePortalAccount(), hasParentApp()]);
  if (!account) notFound();
  const method = t.dynamic(`playerPortal.account.method.${account.method}`, undefined, account.method);
  return (
    <div className="animate-fade-up space-y-4">
      <header>
        <p className="athletic-eyebrow text-text-muted">{t("playerPortal.account.eyebrow")}</p>
        <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.account.title")}</h1>
      </header>
      <SectionCard title={t("playerPortal.account.login")} icon={<UserCircle />}>
        <dl className="space-y-2 text-sm">
          <div className="flex justify-between gap-3"><dt className="text-text-muted">{t("playerPortal.account.name")}</dt><dd className="font-bold text-text">{account.firstName}</dd></div>
          <div className="flex justify-between gap-3"><dt className="text-text-muted">{t("playerPortal.account.setUp")}</dt><dd className="text-right text-text">{method}</dd></div>
        </dl>
      </SectionCard>
      <SectionCard title={t("playerPortal.account.privacy")} icon={<Eye />}>
        <ul className="list-disc space-y-1.5 pl-5 text-sm text-text-secondary">
          {account.isAdult ? (
            <li>{t("playerPortal.account.adultNote")}</li>
          ) : (
            <>
              <li>{t("playerPortal.account.parentsSeeSchedule")}</li>
              <li>{t("playerPortal.account.parentsSeeMessages")}</li>
              <li>{t("playerPortal.account.parentsApprove")}</li>
              <li>{t("playerPortal.account.parentsCanPause")}</li>
            </>
          )}
        </ul>
        {account.isAdult && parentApp && (
          <Link href={ADULT_TRAINING_HREF as never} className="btn-pill btn-pill-sm btn-pill-outline mt-3">{t("playerPortal.account.adultBook")}</Link>
        )}
      </SectionCard>
      <SectionCard title={t("playerPortal.account.security")} icon={<ShieldCheck />}>
        <p className="mb-3 text-sm text-text-secondary">{account.method === "device" ? t("playerPortal.account.deviceNote") : t("playerPortal.account.emailNote")}</p>
        <form action="/auth/signout" method="post">
          <button type="submit" className="btn-pill btn-pill-outline w-full"><LogOut className="h-4 w-4" aria-hidden />{t("playerPortal.account.signOut")}</button>
        </form>
      </SectionCard>
    </div>
  );
}
