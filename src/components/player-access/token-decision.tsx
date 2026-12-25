"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Check, ShieldOff } from "lucide-react";
import { Button } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { approveAccountByToken, revokeAccountByToken } from "./actions";

/**
 * Decision on `/consent/player/[token]`: Approve a pending account (signed-in
 * guardian; consent recorded server-side: who, when, version) or Revoke with
 * the e-mailed one-time revoke link (works signed out; effective at once).
 */
export function TokenDecision({ token, child, mode }: { token: string; athleteId?: string; child: string; mode: "approve" | "revoke" }) {
  const t = useT();
  const router = useRouter();
  const [agreed, setAgreed] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const [revoked, setRevoked] = React.useState(false);

  async function approve() {
    setBusy(true); setMsg(null);
    const res = await approveAccountByToken(token);
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.consentPage.done.active") : res.error });
    if (res.ok) router.refresh();
  }
  async function revoke() {
    if (!window.confirm(t("playerAccess.consentPage.revokeConfirm", { child }))) return;
    setBusy(true); setMsg(null);
    const res = await revokeAccountByToken(token);
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.consentPage.done.revoked", { child }) : res.error });
    // No refresh: a used revoke link no longer resolves (it shows nothing once
    // used), so the confirmation stays on this screen.
    if (res.ok) setRevoked(true);
  }

  return (
    <div className="space-y-3">
      {mode === "approve" && (
        <label className="flex min-h-11 cursor-pointer items-start gap-3 text-sm text-text">
          <input type="checkbox" className="mt-0.5 h-5 w-5 shrink-0 accent-[var(--red-primary)]" checked={agreed} onChange={(e) => setAgreed(e.target.checked)} data-testid="token-consent" />
          <span>{t("playerAccess.pair.consentCheck", { child })}</span>
        </label>
      )}
      <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} className={msg ? (msg.ok ? "text-sm text-success" : "text-sm text-danger") : "sr-only"}>{msg?.text ?? ""}</p>
      {mode === "approve" ? (
        <Button type="button" size="lg" className="w-full" disabled={!agreed || busy} loading={busy} onClick={() => void approve()} data-testid="token-approve">
          <Check className="h-4 w-4" aria-hidden /> {t("playerAccess.consentPage.approve")}
        </Button>
      ) : revoked ? null : (
        <Button type="button" size="lg" variant="danger" className="w-full" disabled={busy} loading={busy} onClick={() => void revoke()} data-testid="token-revoke">
          <ShieldOff className="h-4 w-4" aria-hidden /> {t("playerAccess.consentPage.revoke")}
        </Button>
      )}
    </div>
  );
}
