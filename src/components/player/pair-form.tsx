"use client";

import * as React from "react";
import { KeyRound, Smartphone } from "lucide-react";
import { useT } from "@/lib/i18n/client";
import type { PlayerResult, RedeemPairingInput, RedeemPairingResult } from "@/lib/player/contract";
import { isPairCodeShape, normalizePairCode } from "./view";
import { safeCall } from "./safe-call";

/**
 * Phone side of the device pairing (spec §3.1 B, S1): the child types the
 * 8-character code shown in the parent app, or scans the QR with the phone
 * camera, which opens /player/pair?code=... and pre-fills it. The server
 * creates (or reuses) the managed login and signs this device in, then we
 * reload into the portal so the new session cookies apply everywhere.
 */
export function PairForm({
  initialCode,
  onRedeem,
}: {
  initialCode: string;
  onRedeem: (input: RedeemPairingInput) => Promise<PlayerResult<RedeemPairingResult>>;
}) {
  const t = useT();
  const [code, setCode] = React.useState(() => normalizePairCode(initialCode));
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);
  const [done, setDone] = React.useState(false);
  const inputId = React.useId();
  const hintId = React.useId();
  const valid = isPairCodeShape(code);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (!valid) {
      setErr(t("playerPortal.pair.codeShape"));
      return;
    }
    setBusy(true);
    setErr(null);
    const res = await safeCall(() => onRedeem({ code }));
    if (res.ok) {
      setDone(true);
      window.location.assign(res.data.redirectTo || "/player/home");
      return;
    }
    setBusy(false);
    setErr(res.error || t("playerPortal.common.genericError"));
  }

  return (
    <form onSubmit={submit} className="w-full space-y-4" data-testid="pair-form" noValidate>
      <div className="space-y-2">
        <label htmlFor={inputId} className="flex items-center gap-2 text-sm font-bold text-text">
          <KeyRound className="h-4 w-4 text-brand-primary" aria-hidden />{t("playerPortal.pair.codeLabel")}
        </label>
        <input
          id={inputId}
          name="code"
          value={code}
          onChange={(e) => { setCode(normalizePairCode(e.target.value)); setErr(null); }}
          autoComplete="one-time-code"
          autoCapitalize="characters"
          autoCorrect="off"
          spellCheck={false}
          inputMode="text"
          maxLength={9}
          aria-describedby={hintId}
          aria-invalid={err ? true : undefined}
          className="athletic-num h-16 w-full rounded-xl border border-border bg-surface-input text-center text-3xl uppercase tracking-[0.35em] text-text focus-visible:outline-none focus-visible:shadow-focus"
        />
        <p id={hintId} className="text-xs text-text-muted">{t("playerPortal.pair.codeHint")}</p>
      </div>
      <button type="submit" disabled={busy || done} aria-busy={busy} className="btn-pill btn-pill-brand w-full disabled:opacity-60">
        <Smartphone className="h-4 w-4" aria-hidden />{done ? t("playerPortal.pair.signingIn") : t("playerPortal.pair.submit")}
      </button>
      <p aria-live="polite" role={err ? "alert" : undefined} className={err ? "text-sm text-danger" : "sr-only"} data-testid="pair-error">{err ?? ""}</p>
    </form>
  );
}
