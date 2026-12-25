"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Send } from "lucide-react";
import { Button } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { sendTestInvite } from "@/lib/auth/invitations";
import { CopyInviteLink } from "./copy-link";

/** "Send a test invite to myself": checks the e-mail arrives and the link opens. Grants nothing. */
export function TestInviteButton() {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const [link, setLink] = React.useState<string | null>(null);

  async function run() {
    setBusy(true);
    setMsg(null);
    setLink(null);
    const res = await sendTestInvite();
    setBusy(false);
    setMsg(res.ok ? { ok: true, text: t("adminInvitations.testSent") } : { ok: false, text: res.error });
    if (res.link && !res.ok) setLink(res.link);
    router.refresh();
  }

  return (
    <div className="flex max-w-sm flex-col items-end gap-1">
      <Button type="button" variant="secondary" onClick={() => void run()} loading={busy}>
        <Send className="h-4 w-4" aria-hidden /> {t("adminInvitations.testButton")}
      </Button>
      <span role={msg && !msg.ok ? "alert" : "status"} aria-live="polite" className={`text-right text-xs ${msg?.ok ? "text-success" : "text-danger"}`}>{msg?.text ?? ""}</span>
      {link && <CopyInviteLink link={link} />}
    </div>
  );
}
