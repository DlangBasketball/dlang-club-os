"use client";

import * as React from "react";
import { Copy } from "lucide-react";
import { Button } from "@/components/ui";
import { useT } from "@/lib/i18n/client";

/**
 * The invite link, for the admin to send another way (chat, text message)
 * when the e-mail did not arrive. Accepting still needs the invitee's own
 * account with the invited e-mail, so the link is safe to show here.
 */
export function CopyInviteLink({ link }: { link: string }) {
  const t = useT();
  const [copied, setCopied] = React.useState(false);
  async function copy() {
    try {
      await navigator.clipboard.writeText(link);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 2000);
    } catch {
      /* clipboard blocked: the link stays selectable */
    }
  }
  return (
    <div className="mt-2 flex w-full min-w-0 flex-wrap items-center gap-2">
      <input
        readOnly
        value={link}
        aria-label={t("adminInvitations.linkLabel")}
        onFocus={(e) => e.currentTarget.select()}
        className="h-8 min-w-0 flex-1 rounded border border-line bg-surface-input px-2 text-xs text-ink"
        data-testid="invite-link"
      />
      <Button type="button" size="sm" variant="secondary" onClick={() => void copy()}>
        <Copy className="h-3.5 w-3.5" aria-hidden /> {copied ? t("adminInvitations.copied") : t("adminInvitations.copyLink")}
      </Button>
    </div>
  );
}
