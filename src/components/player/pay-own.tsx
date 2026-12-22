"use client";

import * as React from "react";
import { CreditCard } from "lucide-react";
import { useFormat, useT } from "@/lib/i18n/client";
import type { PlayerRequest, PlayerResult } from "@/lib/player/contract";
import { safeCall } from "./safe-call";

/**
 * "Pay now" for the player's OWN self-booked item (founder decision
 * 2026-12-22). The only place in the player portal that shows money: the
 * open balance the server returned for this player's own self-booked request
 * (player_requests -> pay; the server re-checks with player_invoice_payable).
 * Checkout is the club's Stripe session (card / TWINT): nothing is saved,
 * nothing is charged automatically; the receipt goes to the family e-mail.
 */
export function PayOwn({ pay, title, onPay, disabled, onBusy }: {
  pay: NonNullable<PlayerRequest["pay"]>;
  title: string;
  onPay: (invoiceId: string) => Promise<PlayerResult<{ url: string }>>;
  disabled?: boolean;
  onBusy?: (busy: boolean) => void;
}) {
  const t = useT();
  const f = useFormat();
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);

  async function go() {
    setBusy(true); onBusy?.(true); setErr(null);
    const res = await safeCall(() => onPay(pay.invoiceId));
    if (res.ok && /^https:\/\//.test(res.data.url)) {
      window.location.assign(res.data.url);
      return;
    }
    setBusy(false); onBusy?.(false);
    setErr((!res.ok && res.error) || t("playerPortal.common.genericError"));
  }

  return (
    <div className="flex flex-wrap items-center gap-2 pt-1" data-testid="pay-own">
      <span className="text-sm font-bold text-text">{f.money(pay.amount, pay.currency)}</span>
      <button type="button" onClick={() => void go()} disabled={busy || disabled} aria-busy={busy}
        className="btn-pill btn-pill-sm btn-pill-brand disabled:opacity-60" data-testid="pay-now"
        aria-label={t("playerPortal.selfBooking.payFor", { title })}>
        <CreditCard className="h-4 w-4" aria-hidden />{t("playerPortal.selfBooking.payNow")}
      </button>
      <span className="w-full text-xs text-text-muted">{t("playerPortal.selfBooking.payHint")}</span>
      <p aria-live="polite" role={err ? "alert" : undefined} className={err ? "w-full text-sm text-danger" : "sr-only"}>{err ?? ""}</p>
    </div>
  );
}
