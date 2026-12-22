"use client";

import * as React from "react";
import Link from "next/link";
import { MailCheck } from "lucide-react";
import { Button, Input, Label } from "@/components/ui";
import { FormMessage } from "@/components/auth/auth-shell";
import { useT } from "@/lib/i18n/client";
import { requestPasswordReset } from "@/lib/actions/auth";

export function ForgotForm() {
  const t = useT();
  const [email, setEmail] = React.useState("");
  const [busy, setBusy] = React.useState(false);
  const [sent, setSent] = React.useState<string | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  React.useEffect(() => {
    try {
      const last = window.localStorage.getItem("clubos.lastLoginEmail");
      if (last) setEmail(last);
    } catch {
      /* storage off */
    }
  }, []);

  async function onSubmit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setMsg(null);
    const res = await requestPasswordReset({ email });
    setBusy(false);
    if (res.ok) setSent(res.message ?? "");
    else setMsg({ ok: false, text: res.error });
  }

  if (sent !== null) {
    return (
      <div className="flex flex-col items-center gap-3 py-2 text-center" role="status" aria-live="polite">
        <span className="flex h-12 w-12 items-center justify-center rounded-full border border-success/30 bg-success-soft text-success">
          <MailCheck className="h-6 w-6" aria-hidden />
        </span>
        <p className="text-sm text-text">{sent}</p>
        <button type="button" onClick={() => setSent(null)} className="text-xs text-text-muted underline-offset-4 hover:text-text hover:underline">
          {t("authFlows.forgot.again")}
        </button>
        <Link href="/login" className="section-link">{t("authFlows.backToSignIn")}</Link>
      </div>
    );
  }

  return (
    <form onSubmit={onSubmit} className="space-y-4" noValidate={false}>
      <div>
        <Label htmlFor="forgot-email">{t("auth.emailLabel")}</Label>
        <Input
          id="forgot-email"
          type="email"
          autoComplete="email"
          autoCapitalize="none"
          spellCheck={false}
          required
          value={email}
          onChange={(e) => setEmail(e.target.value)}
          placeholder={t("auth.emailPlaceholder")}
          aria-describedby="forgot-msg"
        />
      </div>
      <FormMessage msg={msg} id="forgot-msg" />
      <Button type="submit" size="lg" className="w-full" loading={busy}>
        {t("authFlows.forgot.submit")}
      </Button>
      <p className="text-center text-sm">
        <Link href="/login" className="section-link">{t("authFlows.backToSignIn")}</Link>
      </p>
    </form>
  );
}
