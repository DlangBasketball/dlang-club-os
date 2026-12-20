"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { resendInvitation, revokeInvitation } from "@/lib/auth/invitations";
import { Button } from "@/components/ui";
import { useT } from "@/lib/i18n/client";

/** AUTH-19: a pending invitation can be re-sent (lost e-mail, mail server fixed) or revoked. */
export function InviteRowActions({ id }: { id: string }) {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState<"resend" | "revoke" | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function run(kind: "resend" | "revoke") {
    if (kind === "revoke" && !window.confirm(t("adminInvitations.revokeConfirm"))) return;
    setBusy(kind);
    setMsg(null);
    const res = kind === "resend" ? await resendInvitation(id) : await revokeInvitation(id);
    setBusy(null);
    setMsg(res.ok ? { ok: true, text: t(kind === "resend" ? "adminInvitations.resent" : "adminInvitations.revoked") } : { ok: false, text: res.error });
    if (res.ok) router.refresh();
  }

  return (
    <div className="flex flex-wrap items-center gap-2">
      <Button size="sm" variant="secondary" disabled={busy !== null} loading={busy === "resend"} onClick={() => run("resend")}>
        {t("adminInvitations.resend")}
      </Button>
      <Button size="sm" variant="ghost" disabled={busy !== null} loading={busy === "revoke"} onClick={() => run("revoke")}>
        {t("adminInvitations.revoke")}
      </Button>
      {msg && (
        <span role={msg.ok ? "status" : "alert"} className={`text-xs ${msg.ok ? "text-success" : "text-danger"}`}>{msg.text}</span>
      )}
    </div>
  );
}
