import Link from "next/link";
import { notFound } from "next/navigation";
import { MessagesSquare, PenSquare } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { EmptyState, ErrorState } from "@/components/ui";
import { QuietHoursNotice, ThreadList } from "@/components/player/messaging";
import { getI18n } from "@/lib/i18n/server";
import { playerData } from "../../_lib/data";
import { activePortalAccount, safe } from "../../_lib/load";
import { quietHoursOf } from "../../_lib/quiet";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.messages.title") };
}

/**
 * Player messages (spec §3.4, S7): team channels of the player's teams and
 * direct conversations with their own coaches or the club office. A minor's
 * direct conversations always copy the guardians (banner in the thread).
 * Hidden when messaging is off for the club or for a US under-13.
 */
export default async function PlayerMessagesPage() {
  const [{ t, f }, account] = await Promise.all([getI18n(), activePortalAccount()]);
  if (!account || !account.messagingAllowed) notFound();
  const threads = await safe(() => playerData.listPlayerThreads(), "threads");
  const quiet = quietHoursOf(account);
  const channels = threads.data?.filter((x) => x.kind === "channel") ?? [];
  const direct = threads.data?.filter((x) => x.kind === "direct") ?? [];
  return (
    <div className="animate-fade-up space-y-4">
      <header className="flex items-end justify-between gap-3">
        <div>
          <p className="athletic-eyebrow text-text-muted">{t("playerPortal.messages.eyebrow")}</p>
          <h1 className="athletic-title text-[40px] leading-none text-text">{t("playerPortal.messages.title")}</h1>
        </div>
        <Link href="/player/messages/new" className="btn-pill btn-pill-sm btn-pill-brand" data-testid="new-message">
          <PenSquare className="h-4 w-4" aria-hidden />{t("playerPortal.messages.new")}
        </Link>
      </header>
      {!account.isAdult && <QuietHoursNotice t={t} start={quiet.start} end={quiet.end} />}
      {threads.error ? (
        <ErrorState title={t("playerPortal.messages.loadErrorTitle")} message={t("playerPortal.common.loadError")} />
      ) : threads.data.length === 0 ? (
        <EmptyState icon={<MessagesSquare className="h-5 w-5" />} title={t("playerPortal.messages.empty")} description={t("playerPortal.messages.emptyHint")} />
      ) : (
        <>
          {channels.length > 0 && (
            <SectionCard title={t("playerPortal.messages.channels")}>
              <ThreadList threads={channels} t={t} f={f} />
            </SectionCard>
          )}
          {direct.length > 0 && (
            <SectionCard title={t("playerPortal.messages.directs")}>
              <ThreadList threads={direct} t={t} f={f} />
            </SectionCard>
          )}
        </>
      )}
    </div>
  );
}
