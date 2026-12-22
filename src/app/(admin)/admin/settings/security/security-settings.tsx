"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Button } from "@/components/ui";
import { FormMessage } from "@/components/auth/auth-shell";
import { useT } from "@/lib/i18n/client";
import { adminResetMfa, setRequireMfaForStaff } from "@/lib/actions/auth";

export function MfaRequirementToggle({ on, canTurnOn }: { on: boolean; canTurnOn: boolean }) {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function flip() {
    const next = !on;
    if (!window.confirm(t(next ? "authFlows.security.confirmOn" : "authFlows.security.confirmOff"))) return;
    setBusy(true);
    setMsg(null);
    const res = await setRequireMfaForStaff(next);
    setBusy(false);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error });
    if (res.ok) router.refresh();
  }

  return (
    <div className="space-y-2">
      <div className="flex flex-wrap items-center gap-3">
        <span
          aria-hidden
          className={`inline-flex h-6 w-11 shrink-0 items-center rounded-full border border-border px-0.5 transition-colors ${on ? "bg-brand-primary" : "bg-surface-elevated"}`}
        >
          <span className={`h-5 w-5 rounded-full bg-text transition-transform ${on ? "translate-x-5" : "translate-x-0"}`} />
        </span>
        <span className="text-sm font-medium text-text">{t(on ? "authFlows.security.stateOn" : "authFlows.security.stateOff")}</span>
        <Button type="button" size="sm" variant={on ? "secondary" : "primary"} onClick={() => void flip()} loading={busy} disabled={!on && !canTurnOn}>
          {t(on ? "authFlows.security.turnOff" : "authFlows.security.turnOn")}
        </Button>
      </div>
      <FormMessage msg={msg} />
    </div>
  );
}

export function ResetMfaButton({ profileId, name }: { profileId: string; name: string }) {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  async function run() {
    if (!window.confirm(t("authFlows.security.resetConfirm", { name }))) return;
    setBusy(true);
    const res = await adminResetMfa(profileId);
    setBusy(false);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error });
    if (res.ok) router.refresh();
  }
  return (
    <div className="flex items-center gap-2">
      <Button type="button" size="sm" variant="ghost" onClick={() => void run()} loading={busy}>{t("authFlows.security.reset")}</Button>
      <FormMessage msg={msg} />
    </div>
  );
}
