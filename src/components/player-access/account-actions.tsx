"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Check, LogOut, Mail, ShieldOff } from "lucide-react";
import { Button, FieldHint, Input, Label, Textarea } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { approveAccount, inviteByEmail, revokeAccount, signOutDevices } from "./actions";

type Msg = { ok: boolean; text: string } | null;

function Status({ msg }: { msg: Msg }) {
  // Always mounted so screen readers hear the result (aria-live).
  return (
    <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} className={msg ? (msg.ok ? "text-sm text-success" : "text-sm text-danger") : "sr-only"}>
      {msg?.text ?? ""}
    </p>
  );
}

/** Approve a pending account (S3). The server records who, when and the consent version. */
export function ApproveAccountButton({ athleteId, child, size = "md", block, restore }: { athleteId: string; child: string; size?: "sm" | "md" | "lg"; block?: boolean; restore?: boolean }) {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<Msg>(null);
  async function go() {
    if (!window.confirm(t("playerAccess.child.approveConfirm", { child }))) return;
    setBusy(true); setMsg(null);
    const res = await approveAccount(athleteId);
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? (restore ? t("playerAccess.child.restored") : t("playerAccess.child.approved")) : res.error });
    if (res.ok) router.refresh();
  }
  return (
    <div className="space-y-2">
      <Button type="button" size={size} className={block ? "w-full" : undefined} loading={busy} disabled={busy} onClick={() => void go()} data-testid={`approve-${athleteId}`}>
        <Check className="h-4 w-4" aria-hidden /> {restore ? t("playerAccess.child.restore") : t("playerAccess.child.approve")}
      </Button>
      <Status msg={msg} />
    </div>
  );
}

/** Revoke (S3): immediate; only this guardian or an admin can restore it ("most protective wins"). */
export function RevokeAccountForm({ athleteId, child }: { athleteId: string; child: string }) {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState(false);
  const [reason, setReason] = React.useState("");
  const [msg, setMsg] = React.useState<Msg>(null);
  const id = React.useId();
  async function go() {
    if (!window.confirm(t("playerAccess.revoke.confirm", { child }))) return;
    setBusy(true); setMsg(null);
    const res = await revokeAccount(athleteId, reason || null);
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.revoke.done", { child }) : res.error });
    if (res.ok) { setReason(""); router.refresh(); }
  }
  return (
    <div className="space-y-3">
      <div>
        <Label htmlFor={`${id}-reason`}>{t("playerAccess.revoke.reason")}</Label>
        <Textarea id={`${id}-reason`} value={reason} maxLength={500} onChange={(e) => setReason(e.target.value)} className="min-h-[64px]" />
      </div>
      <Button type="button" variant="danger" loading={busy} disabled={busy} onClick={() => void go()} data-testid={`revoke-${athleteId}`}>
        <ShieldOff className="h-4 w-4" aria-hidden /> {t("playerAccess.revoke.button")}
      </Button>
      <Status msg={msg} />
    </div>
  );
}

/** Lost phone: end every session of the child's login (managed accounts then need a new code). */
export function SignOutDevicesButton({ athleteId, child }: { athleteId: string; child: string }) {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<Msg>(null);
  async function go() {
    if (!window.confirm(t("playerAccess.devices.signOutConfirm", { child }))) return;
    setBusy(true); setMsg(null);
    const res = await signOutDevices(athleteId);
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.devices.signedOut") : res.error });
    if (res.ok) router.refresh();
  }
  return (
    <div className="space-y-2">
      <Button type="button" variant="secondary" loading={busy} disabled={busy} onClick={() => void go()} data-testid={`signout-${athleteId}`}>
        <LogOut className="h-4 w-4" aria-hidden /> {t("playerAccess.devices.signOut")}
      </Button>
      <Status msg={msg} />
    </div>
  );
}

const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

/** Invite the child by their own e-mail (S2). Under the approval age the account stays pending. */
export function InviteByEmailForm({ athleteId, child, pendingNote }: { athleteId: string; child: string; pendingNote: string | null }) {
  const t = useT();
  const router = useRouter();
  const [email, setEmail] = React.useState("");
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<Msg>(null);
  const id = React.useId();
  const invalid = email.length > 0 && !EMAIL_RE.test(email.trim());
  async function go(e: React.FormEvent) {
    e.preventDefault();
    if (!EMAIL_RE.test(email.trim())) { setMsg({ ok: false, text: t("playerAccess.invite.invalidEmail") }); return; }
    setBusy(true); setMsg(null);
    const res = await inviteByEmail(athleteId, email.trim());
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.invite.sent") : res.error });
    if (res.ok) { setEmail(""); router.refresh(); }
  }
  return (
    <form className="space-y-3" onSubmit={(e) => void go(e)} noValidate>
      <div>
        <Label htmlFor={`${id}-email`}>{t("playerAccess.invite.email", { child })}</Label>
        <Input id={`${id}-email`} type="email" inputMode="email" autoComplete="off" value={email} aria-invalid={invalid}
          aria-describedby={pendingNote ? `${id}-hint` : undefined} onChange={(e) => setEmail(e.target.value)} />
        {pendingNote && <FieldHint id={`${id}-hint`}>{pendingNote}</FieldHint>}
      </div>
      <Button type="submit" variant="secondary" loading={busy} disabled={busy || email.trim() === ""}>
        <Mail className="h-4 w-4" aria-hidden /> {t("playerAccess.invite.send")}
      </Button>
      <Status msg={msg} />
    </form>
  );
}
