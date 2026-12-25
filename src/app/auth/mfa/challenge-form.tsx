"use client";

import * as React from "react";
import { Button, Input, Label } from "@/components/ui";
import { FormMessage } from "@/components/auth/auth-shell";
import { useT } from "@/lib/i18n/client";
import { mfaVerify } from "@/lib/actions/auth";

export function MfaChallengeForm({ next }: { next: string }) {
  const t = useT();
  const [code, setCode] = React.useState("");
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function onSubmit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setMsg(null);
    const res = await mfaVerify({ code, next });
    if (!res.ok) {
      setBusy(false);
      setCode("");
      setMsg({ ok: false, text: res.error });
      return;
    }
    // Full navigation: the server must see the new AAL2 session cookies.
    window.location.assign(res.data.next);
  }

  return (
    <form onSubmit={onSubmit} className="space-y-4">
      <div>
        <Label htmlFor="mfa-code">{t("authFlows.mfa.codeLabel")}</Label>
        <Input
          id="mfa-code"
          inputMode="numeric"
          autoComplete="one-time-code"
          pattern="[0-9 ]{6,7}"
          maxLength={7}
          required
          autoFocus
          className="tnum text-center text-2xl tracking-[0.4em]"
          value={code}
          onChange={(e) => setCode(e.target.value.replace(/[^\d ]/g, ""))}
          aria-describedby="mfa-msg"
        />
      </div>
      <FormMessage msg={msg} id="mfa-msg" />
      <Button type="submit" size="lg" className="w-full" loading={busy}>
        {t("authFlows.mfa.verify")}
      </Button>
    </form>
  );
}
