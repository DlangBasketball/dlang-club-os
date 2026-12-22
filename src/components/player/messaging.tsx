import * as React from "react";
import Link from "next/link";
import { Eye, Lock, MessageCircle, Moon, Users } from "lucide-react";
import { Badge } from "@/components/ui";
import type { Translator } from "@/lib/i18n/translator";
import type { Formatter } from "@/lib/format";
import { cn } from "@/lib/utils";
import { playerThreadPath } from "@/lib/messaging/paths";
import type { PlayerThreadSummary } from "./types";

/**
 * Banner on every direct conversation of a minor (spec §3.4, S7): every
 * guardian with a login is a participant and reads along. Always visible,
 * never dismissible.
 */
export function GuardiansCopiedBanner({ t }: { t: Translator }) {
  return (
    <p role="note" data-testid="guardians-copied" className="flex items-start gap-2 rounded-xl border border-info/30 bg-info-soft px-3 py-2.5 text-sm text-info">
      <Eye className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
      <span>{t("playerPortal.messages.guardiansCopied")}</span>
    </p>
  );
}

/** Quiet hours (club time): coaches' messages to minors arrive after the window; the player is told so. */
export function QuietHoursNotice({ t, start, end }: { t: Translator; start: string; end: string }) {
  return (
    <p role="note" data-testid="quiet-hours" className="flex items-start gap-2 rounded-xl border border-border-soft bg-surface-elevated px-3 py-2.5 text-sm text-text-secondary">
      <Moon className="mt-0.5 h-4 w-4 shrink-0 text-brand-accent" aria-hidden />
      <span>{t("playerPortal.messages.quietHours", { start, end })}</span>
    </p>
  );
}

/** Team channels + coach / office DMs of the player, latest first. */
export function ThreadList({ threads, t, f, limit }: { threads: PlayerThreadSummary[]; t: Translator; f: Formatter; limit?: number }) {
  const rows = [...threads].sort((a, b) => Date.parse(b.lastMessageAt) - Date.parse(a.lastMessageAt)).slice(0, limit ?? threads.length);
  return (
    <ul className="divide-y divide-border-soft" data-testid="thread-list">
      {rows.map((th) => {
        const Icon = th.kind === "channel" ? Users : MessageCircle;
        return (
          <li key={th.conversationId}>
            <Link href={playerThreadPath(th.conversationId) as never}
              className="touch-target flex items-center gap-3 py-3 focus-visible:outline-none focus-visible:shadow-focus">
              <span aria-hidden className="inline-flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-surface-elevated text-brand-primary">
                <Icon className="h-5 w-5" />
              </span>
              <span className="min-w-0 flex-1">
                <span className={cn("block truncate text-base text-text", th.unread > 0 ? "font-bold" : "font-medium")}>{th.title}</span>
                <span className="flex items-center gap-1.5 truncate text-xs text-text-muted">
                  {th.kind === "channel" ? t("playerPortal.messages.teamChannel") : t("playerPortal.messages.direct")}
                  {th.guardiansCopied && (<><span aria-hidden>·</span><Eye className="h-3 w-3" aria-hidden /><span>{t("playerPortal.messages.parentsCopiedShort")}</span></>)}
                  {th.blocked && (<><span aria-hidden>·</span><Lock className="h-3 w-3" aria-hidden /><span>{t("playerPortal.messages.blockedShort")}</span></>)}
                </span>
              </span>
              <span className="flex shrink-0 flex-col items-end gap-1">
                <time dateTime={th.lastMessageAt} className="text-xs text-text-muted">{f.relative(th.lastMessageAt)}</time>
                {th.unread > 0 && (
                  <Badge tone="brand" aria-label={t("playerPortal.messages.unreadCount", { count: th.unread })}>{th.unread}</Badge>
                )}
              </span>
            </Link>
          </li>
        );
      })}
    </ul>
  );
}
