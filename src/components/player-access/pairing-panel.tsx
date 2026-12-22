"use client";

import * as React from "react";
import { Copy, RefreshCw, Smartphone } from "lucide-react";
import { Button } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { adminPairing, createPairing, type PairingView } from "./actions";
import { formatCountdown, formatPairCode, remainingMs } from "./pairing";

/**
 * "Set up my child's phone" (spec S1, guardian side). The guardian ticks the
 * approval (recorded with the consent version by createPairingCode) and gets
 * a one-use QR + 8-character code valid 10 minutes, with a live countdown.
 * The countdown is visual; screen readers get one announcement per minute and
 * one at expiry (aria-live), not one per second.
 */
export function PairingPanel({ athleteId, child, allows, mode = "guardian" }: {
  athleteId: string; child: string; allows: React.ReactNode;
  /** "admin": the club shows the code for the family; no approval is given (no consent tick). */
  mode?: "guardian" | "admin";
}) {
  const t = useT();
  const admin = mode === "admin";
  const [agreed, setAgreed] = React.useState(admin);
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);
  const [view, setView] = React.useState<PairingView | null>(null);
  const [left, setLeft] = React.useState(0);
  const [copied, setCopied] = React.useState(false);

  React.useEffect(() => {
    if (!view) return;
    const tick = () => setLeft(remainingMs(view.expiresAt));
    tick();
    const id = window.setInterval(tick, 1000);
    return () => window.clearInterval(id);
  }, [view]);

  const expired = view !== null && left <= 0;
  const minutesLeft = Math.ceil(left / 60_000);

  async function create() {
    setBusy(true); setErr(null); setCopied(false);
    const res = admin ? await adminPairing(athleteId) : await createPairing(athleteId);
    setBusy(false);
    if (res.ok) setView(res.data);
    else setErr(res.error);
  }

  async function copy() {
    if (!view) return;
    try {
      await navigator.clipboard.writeText(view.code);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  }

  if (!view) {
    return (
      <div className="space-y-4">
        {admin ? (
          <div className="rounded-md border border-border bg-surface-elevated p-4 text-sm text-text-secondary">{allows}</div>
        ) : (
        <div className="rounded-md border border-border bg-surface-elevated p-4">
          <h3 className="text-sm font-semibold text-text">{t("playerAccess.pair.consentTitle")}</h3>
          <div className="mt-2">{allows}</div>
          <label className="mt-4 flex min-h-11 cursor-pointer items-start gap-3 text-sm text-text">
            <input
              type="checkbox"
              className="mt-0.5 h-5 w-5 shrink-0 accent-[var(--red-primary)]"
              checked={agreed}
              onChange={(e) => setAgreed(e.target.checked)}
              data-testid="pair-consent"
            />
            <span>{t("playerAccess.pair.consentCheck", { child })}</span>
          </label>
        </div>
        )}
        {err && <p role="alert" className="text-sm text-danger">{err}</p>}
        <Button type="button" size="lg" className="w-full" disabled={!agreed || busy} loading={busy} onClick={() => void create()} data-testid="pair-create">
          <Smartphone className="h-4 w-4" aria-hidden /> {admin ? t("playerAccess.admin.setup.showCode") : t("playerAccess.pair.approveAndShow")}
        </Button>
      </div>
    );
  }

  return (
    <div className="space-y-4" data-testid="pair-code-panel">
      <div className="flex flex-col items-center gap-4 rounded-md border border-border bg-surface-elevated p-5 text-center">
        {view.qr && !expired ? (
          // White quiet zone so any phone camera can read it on the dark theme.
          // eslint-disable-next-line @next/next/no-img-element
          <img src={view.qr} alt={t("playerAccess.pair.qrAlt", { child })} width={240} height={240} className="h-60 w-60 rounded-md bg-card-qr p-2" />
        ) : null}
        <div>
          <div className="text-[11px] font-medium uppercase tracking-[0.12em] text-text-muted">{t("playerAccess.pair.codeLabel")}</div>
          <div
            className={expired ? "mt-1 font-mono text-3xl font-semibold tracking-[0.2em] text-text-subtle line-through" : "mt-1 font-mono text-3xl font-semibold tracking-[0.2em] text-text"}
            data-testid="pair-code"
            aria-label={view.code.split("").join(" ")}
          >
            {formatPairCode(view.code)}
          </div>
        </div>
        {!expired ? (
          <p className="text-sm text-text-muted">
            <span aria-hidden data-testid="pair-countdown">{t("playerAccess.pair.expiresIn", { time: formatCountdown(left) })}</span>
          </p>
        ) : (
          <p role="alert" className="text-sm text-warning" data-testid="pair-expired">{t("playerAccess.pair.expired")}</p>
        )}
        <span className="sr-only" aria-live="polite">{expired ? "" : t("playerAccess.pair.minutesLeft", { count: minutesLeft })}</span>
        <div className="flex w-full flex-wrap justify-center gap-2">
          {!expired && (
            <Button type="button" variant="secondary" onClick={() => void copy()}>
              <Copy className="h-4 w-4" aria-hidden /> {copied ? t("playerAccess.pair.copied") : t("playerAccess.pair.copy")}
            </Button>
          )}
          <Button type="button" variant={expired ? "primary" : "ghost"} onClick={() => void create()} loading={busy} data-testid="pair-new">
            <RefreshCw className="h-4 w-4" aria-hidden /> {t("playerAccess.pair.newCode")}
          </Button>
        </div>
      </div>
      <ol className="list-decimal space-y-1.5 ps-5 text-sm text-text-secondary">
        <li>{t("playerAccess.pair.steps.one", { child, url: view.url.replace(/\?.*$/, "").replace(/^https?:\/\//, "") })}</li>
        <li>{t("playerAccess.pair.steps.two")}</li>
        <li>{t("playerAccess.pair.steps.three")}</li>
      </ol>
      {err && <p role="alert" className="text-sm text-danger">{err}</p>}
    </div>
  );
}
