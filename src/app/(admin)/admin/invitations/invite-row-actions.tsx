"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { resendInvitation, revokeInvitation } from "@/lib/auth/invitations";
import { Button } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { CopyInviteLink } from "./copy-link";

/**
 * AUTH-19 / N11: an open or expired invitation can be re-sent (new link, the
 * old one stops working, 7 more days) and an open one revoked.
 */
export function InviteRowActions({ id, canResend = true, canRevoke = true }: { id: string; canResend?: boolean; canRevoke?: boolean }) {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState<"resend" | "revoke" | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const [link, setLink] = React.useState<string | null>(null);

  async function run(kind: "resend" | "revoke") {
    if (kind === "revoke" && !window.confirm(t("adminInvitations.revokeConfirm"))) return;
    setBusy(kind);
    setMsg(null);
    setLink(null);
    const res = kind === "resend" ? await resendInvitation(id) : await revokeInvitation(id);
    setBusy(null);
    setMsg(res.ok ? { ok: true, text: t(kind === "resend" ? "adminInvitations.resent" : "adminInvitations.revoked") } : { ok: false, text: res.error });
    if (kind === "resend" && res.link) setLink(res.link);
    if (res.ok || res.code === "SEND_FAILED") router.refresh();
  }

  return (
    <div className="flex max-w-xs flex-wrap items-center gap-2">
      {canResend && (
        <Button size="sm" variant="secondary" disabled={busy !== null} loading={busy === "resend"} onClick={() => run("resend")}>
          {t("adminInvitations.resend")}
        </Button>
      )}
      {canRevoke && (
        <Button size="sm" variant="ghost" disabled={busy !== null} loading={busy === "revoke"} onClick={() => run("revoke")}>
          {t("adminInvitations.revoke")}
        </Button>
      )}
      <span role={msg && !msg.ok ? "alert" : "status"} aria-live="polite" className={`text-xs ${msg?.ok ? "text-success" : "text-danger"}`}>{msg?.text ?? ""}</span>
      {link && <CopyInviteLink link={link} />}
    </div>
  );
}
