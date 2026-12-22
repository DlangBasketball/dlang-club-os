"use client";

import * as React from "react";
import { Button, Input, Label } from "@/components/ui";
import { FormMessage } from "./auth-shell";
import { useT } from "@/lib/i18n/client";
import { updatePassword } from "@/lib/actions/auth";
import { PASSWORD_MIN } from "@/lib/auth/password-policy";

/** Set / change the password of the signed-in account (reset landing and account page). */
export function PasswordForm({ doneHref, hasPassword = false }: { doneHref?: string; hasPassword?: boolean }) {
  const t = useT();
  const [password, setPassword] = React.useState("");
  const [confirm, setConfirm] = React.useState("");
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function onSubmit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setMsg(null);
    const res = await updatePassword({ password, confirm });
    setBusy(false);
    if (!res.ok) {
      setMsg({ ok: false, text: res.error });
      return;
    }
    setPassword("");
    setConfirm("");
    setMsg({ ok: true, text: res.message ?? "" });
    if (doneHref) window.setTimeout(() => window.location.assign(doneHref), 900);
  }

  return (
    <form onSubmit={onSubmit} className="space-y-4">
      <div>
        <Label htmlFor="new-password">{t(hasPassword ? "authFlows.password.newLabel" : "authFlows.password.label")}</Label>
        <Input
          id="new-password"
          type="password"
          autoComplete="new-password"
          required
          minLength={PASSWORD_MIN}
          value={password}
          onChange={(e) => setPassword(e.target.value)}
          aria-describedby="new-password-hint"
        />
        <p id="new-password-hint" className="mt-1 text-xs text-text-muted">{t("authFlows.password.hint", { min: PASSWORD_MIN })}</p>
      </div>
      <div>
        <Label htmlFor="confirm-password">{t("authFlows.password.confirmLabel")}</Label>
        <Input
          id="confirm-password"
          type="password"
          autoComplete="new-password"
          required
          value={confirm}
          onChange={(e) => setConfirm(e.target.value)}
        />
      </div>
      <FormMessage msg={msg} />
      <Button type="submit" size="lg" className="w-full" loading={busy}>
        {t(hasPassword ? "authFlows.password.change" : "authFlows.password.set")}
      </Button>
    </form>
  );
}
