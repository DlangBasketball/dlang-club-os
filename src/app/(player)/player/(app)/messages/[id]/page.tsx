import Link from "next/link";
import { notFound } from "next/navigation";
import { ArrowLeft } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { GuardiansCopiedBanner, QuietHoursNotice } from "@/components/player/messaging";
import { PlayerThreadView } from "@/components/player/player-thread";
import { getI18n } from "@/lib/i18n/server";
import { blockThread, markPlayerThreadRead, reportPlayerMessage, sendPlayerMessage } from "../../../_lib/actions";
import { playerData } from "../../../_lib/data";
import { activePortalAccount, safe } from "../../../_lib/load";
import { quietHoursOf } from "../../../_lib/quiet";

const UUID_RE = /^[0-9a-f-]{36}$/i;

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.messages.title") };
}

/**
 * One conversation of the player. Unknown, foreign or unreadable ids give
 * the same 404 (no hint whether it exists). A minor's DM shows the
 * "Your parents can read this conversation" banner (guardians are copied in
 * the database, spec §3.4). Opening a thread with unread messages marks it read.
 */
export default async function PlayerThreadPage({ params }: { params: Promise<{ id: string }> }) {
  const [{ id }, { t }, account] = await Promise.all([params, getI18n(), activePortalAccount()]);
  if (!account || !account.messagingAllowed || !UUID_RE.test(id)) notFound();
  const read = await safe(() => playerData.getPlayerThread(id), "thread");
  if (read.error) throw new Error("player thread unavailable");
  const thread = read.data;
  if (!thread) notFound();
  const quiet = quietHoursOf(account);
  const minorDm = thread.kind === "direct" && (thread.guardiansCopied || !account.isAdult);
  return (
    <div className="animate-fade-up space-y-4">
      <header className="space-y-1">
        <Link href="/player/messages" className="inline-flex items-center gap-1 text-sm text-text-muted hover:text-text">
          <ArrowLeft className="h-4 w-4" aria-hidden />{t("playerPortal.messages.back")}
        </Link>
        <h1 className="athletic-title break-words text-[34px] leading-none text-text">{thread.title}</h1>
        <p className="text-xs text-text-muted">{thread.kind === "channel" ? t("playerPortal.messages.teamChannel") : t("playerPortal.messages.direct")}</p>
      </header>
      {minorDm && <GuardiansCopiedBanner t={t} />}
      {minorDm && <QuietHoursNotice t={t} start={quiet.start} end={quiet.end} />}
      <SectionCard>
        <PlayerThreadView thread={thread} onSend={sendPlayerMessage} onBlock={blockThread} onReport={reportPlayerMessage} onOpen={markPlayerThreadRead} />
      </SectionCard>
    </div>
  );
}
