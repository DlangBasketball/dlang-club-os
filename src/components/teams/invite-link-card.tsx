"use client";

import * as React from "react";
import { Check, Link2, Share2 } from "lucide-react";
import { Button, Card, CardBody } from "@/components/ui";
import { useT } from "@/lib/i18n/client";

/**
 * Coach/admin: one link to send to families. It opens the club sign-up (or
 * sign-in) and then the team picker with this team chosen; the child joins
 * the team at once and staff get the usual New player notice.
 */
export function InviteLinkCard({ url, teamName }: { url: string; teamName: string }) {
  const t = useT();
  const [copied, setCopied] = React.useState(false);
  const canShare = typeof navigator !== "undefined" && typeof navigator.share === "function";

  async function copy() {
    try {
      await navigator.clipboard.writeText(url);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 2000);
    } catch {
      window.prompt(t("coachTeam.inviteCopy"), url);
    }
  }

  return (
    <Card>
      <CardBody className="flex flex-wrap items-center gap-3 py-4">
        <div className="min-w-0 flex-1">
          <div className="flex items-center gap-2 font-medium text-ink"><Link2 className="h-4 w-4" aria-hidden /> {t("coachTeam.inviteTitle")}</div>
          <p className="mt-0.5 text-xs text-ink-3">{t("coachTeam.inviteHint", { team: teamName })}</p>
          <input readOnly value={url} aria-label={t("coachTeam.inviteTitle")} onFocus={(e) => e.currentTarget.select()}
            className="mt-2 w-full truncate rounded-md border border-line bg-surface px-2 py-1 font-mono text-xs text-ink-2" />
        </div>
        <div className="flex gap-2">
          <Button type="button" size="sm" variant="secondary" onClick={() => void copy()}>
            {copied ? <Check className="h-4 w-4" aria-hidden /> : <Link2 className="h-4 w-4" aria-hidden />} {copied ? t("coachTeam.inviteCopied") : t("coachTeam.inviteCopy")}
          </Button>
          {canShare && (
            <Button type="button" size="sm" variant="secondary" onClick={() => void navigator.share({ title: teamName, url }).catch(() => undefined)}>
              <Share2 className="h-4 w-4" aria-hidden /> {t("coachTeam.inviteShare")}
            </Button>
          )}
        </div>
      </CardBody>
    </Card>
  );
}
