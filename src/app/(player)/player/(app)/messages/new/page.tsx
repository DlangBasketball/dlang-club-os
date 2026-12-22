import { notFound } from "next/navigation";
import { UserX } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { EmptyState, ErrorState } from "@/components/ui";
import { ContactPicker } from "@/components/player/contact-picker";
import { GuardiansCopiedBanner, QuietHoursNotice } from "@/components/player/messaging";
import { getI18n } from "@/lib/i18n/server";
import { startPlayerDirect } from "../../../_lib/actions";
import { playerData } from "../../../_lib/data";
import { activePortalAccount, safe } from "../../../_lib/load";
import { quietHoursOf } from "../../../_lib/quiet";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.messages.new") };
}

/**
 * New message: only the player's own coaches and the club office are listed
 * (listPlayerContacts; the server refuses anyone else with NOT_ALLOWED).
 * There is no entry point to other players or other parents.
 */
export default async function PlayerNewMessagePage() {
  const [{ t }, account] = await Promise.all([getI18n(), activePortalAccount()]);
  if (!account || !account.messagingAllowed) notFound();
  const contacts = await safe(() => playerData.listPlayerContacts(), "contacts");
  const quiet = quietHoursOf(account);
  const minor = !account.isAdult;
  return (
    <div className="animate-fade-up space-y-4">
      <header>
        <p className="athletic-eyebrow text-text-muted">{t("playerPortal.messages.eyebrow")}</p>
        <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.messages.new")}</h1>
      </header>
      {minor && <GuardiansCopiedBanner t={t} />}
      {minor && <QuietHoursNotice t={t} start={quiet.start} end={quiet.end} />}
      {contacts.error ? (
        <ErrorState title={t("playerPortal.messages.loadErrorTitle")} message={t("playerPortal.common.loadError")} />
      ) : contacts.data.length === 0 ? (
        <EmptyState icon={<UserX className="h-5 w-5" />} title={t("playerPortal.messages.noContacts")} description={t("playerPortal.messages.noContactsHint")} />
      ) : (
        <SectionCard>
          <ContactPicker contacts={contacts.data} minor={minor} onStart={startPlayerDirect} />
        </SectionCard>
      )}
    </div>
  );
}
