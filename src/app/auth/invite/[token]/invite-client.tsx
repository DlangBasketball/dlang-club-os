"use client";

import * as React from "react";
import Link from "next/link";
import { CheckCircle2, MailCheck } from "lucide-react";
import { Button, buttonVariants } from "@/components/ui";
import { FormMessage } from "@/components/auth/auth-shell";
import { useT } from "@/lib/i18n/client";
import { acceptStaffInvite, requestNewInvite, sendInviteSignInLink } from "@/lib/auth/invitations";

/** Signed in with the invited address: one tap accepts. */
export function AcceptStaffInvite({ token, signedInAs }: { token: string; signedInAs: string }) {
  const t = useT();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const [testOk, setTestOk] = React.useState(false);

  async function accept() {
    setBusy(true);
    setMsg(null);
    const res = await acceptStaffInvite(token);
    if (!res.ok) {
      setBusy(false);
      setMsg({ ok: false, text: res.error });
      return;
    }
    if (res.test) {
      setBusy(false);
      setTestOk(true);
      return;
    }
    // Full navigation: roles and the current club changed on the server.
    window.location.assign(res.next);
  }

  if (testOk) {
    return (
      <div role="status" aria-live="polite" className="flex items-start gap-3 rounded-md border border-success/30 bg-success-soft px-3 py-3 text-sm text-success">
        <CheckCircle2 className="mt-0.5 h-5 w-5 shrink-0" aria-hidden />
        <p>{t("authInvite.testPassed")}</p>
      </div>
    );
  }

  return (
    <div className="space-y-3">
      <p className="text-xs text-text-muted">{t("authInvite.signedInAs", { email: signedInAs })}</p>
      <FormMessage msg={msg} />
      <Button type="button" size="lg" className="w-full" onClick={() => void accept()} loading={busy}>
        {t("authInvite.accept")}
      </Button>
    </div>
  );
}

/** Not signed in: a sign-in link to the invited address, or the sign-in page (password, Google, Apple). */
export function InviteSignIn({ token, emailHint, loginHref }: { token: string; emailHint: string; loginHref: string }) {
  const t = useT();
  const [busy, setBusy] = React.useState(false);
  const [sent, setSent] = React.useState<string | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function send() {
    setBusy(true);
    setMsg(null);
    const res = await sendInviteSignInLink(token);
    setBusy(false);
    if (res.ok) setSent(res.message);
    else setMsg({ ok: false, text: res.error });
  }

  return (
    <div className="space-y-4">
      <p className="text-sm text-text-secondary">{t("authInvite.signInFirst", { hint: emailHint })}</p>
      {sent ? (
        <div role="status" aria-live="polite" className="flex items-start gap-3 rounded-md border border-success/30 bg-success-soft px-3 py-3 text-sm text-success">
          <MailCheck className="mt-0.5 h-5 w-5 shrink-0" aria-hidden />
          <p>{sent}</p>
        </div>
      ) : (
        <Button type="button" size="lg" className="w-full" onClick={() => void send()} loading={busy}>
          {t("authInvite.emailMeLink")}
        </Button>
      )}
      <FormMessage msg={msg} />
      <Link href={loginHref as never} className={buttonVariants({ variant: "secondary", size: "lg", className: "w-full" })}>
        {t("authInvite.signInOther")}
      </Link>
    </div>
  );
}

/** Expired / replaced link: tell the admin who sent it. */
export function AskNewInvite({ token, alreadyAsked }: { token: string; alreadyAsked: boolean }) {
  const t = useT();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(alreadyAsked ? { ok: true, text: t("authInvite.renewalAsked") } : null);

  async function ask() {
    setBusy(true);
    const res = await requestNewInvite(token);
    setBusy(false);
    setMsg(res.ok ? { ok: true, text: res.message } : { ok: false, text: res.error });
  }

  return (
    <div className="space-y-3">
      {!msg?.ok && (
        <Button type="button" size="lg" className="w-full" onClick={() => void ask()} loading={busy}>
          {t("authInvite.askNew")}
        </Button>
      )}
      <FormMessage msg={msg} />
    </div>
  );
}
