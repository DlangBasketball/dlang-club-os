"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Dumbbell, Ticket } from "lucide-react";
import { useFormat, useT } from "@/lib/i18n/client";
import { PayOwn } from "./pay-own";
import { RequestStatusChip } from "./request-status-chip";
import { canCancelRequest } from "./view";
import type { PlayerResult } from "@/lib/player/contract";
import type { PlayerRequest, UiResult } from "./types";
import { safeCall } from "./safe-call";

/**
 * The player's own camp / PT requests with their status chip ("Waiting for
 * your parent", "Approved, waiting for payment", "Confirmed"). A request
 * still waiting for a guardian can be withdrawn. The only amount ever shown
 * is the open balance of the player's OWN self-booked item (109900), with
 * "Pay now" (club checkout, card / TWINT; nothing saved, nothing automatic).
 */
export function RequestList({ requests, onCancel, onPay }: {
  requests: PlayerRequest[];
  onCancel: (consentRequestId: string) => Promise<UiResult>;
  onPay?: (invoiceId: string) => Promise<PlayerResult<{ url: string }>>;
}) {
  const t = useT();
  const f = useFormat();
  const router = useRouter();
  const [busy, setBusy] = React.useState<string | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function cancel(id: string) {
    setBusy(id);
    setMsg(null);
    const res = await safeCall(() => onCancel(id));
    setBusy(null);
    setMsg(res.ok ? { ok: true, text: t("playerPortal.requests.cancelled") } : { ok: false, text: res.error || t("playerPortal.common.genericError") });
    if (res.ok) router.refresh();
  }

  return (
    <div className="space-y-2">
      <ul className="divide-y divide-border-soft" data-testid="request-list">
        {requests.map((r) => {
          const Icon = r.kind === "camp" ? Ticket : Dumbbell;
          return (
            <li key={`${r.consentRequestId}:${r.kind}:${r.itemId}`} className="flex items-start gap-3 py-3 first:pt-0 last:pb-0" data-status={r.status}>
              <Icon className="mt-0.5 h-5 w-5 shrink-0 text-brand-primary" aria-hidden />
              <div className="min-w-0 flex-1 space-y-1">
                <p className="text-base font-bold leading-snug text-text">{r.title}</p>
                {r.startsAt && <p className="text-sm text-text-muted">{r.endsAt ? f.dateRange(r.startsAt, r.endsAt) : f.dateTime(r.startsAt)}</p>}
                <div className="flex flex-wrap items-center gap-2">
                  <RequestStatusChip status={r.status} t={t} />
                  {r.selfBooked && <span className="text-xs text-text-muted" data-testid="self-booked-label">{t("playerPortal.selfBooking.bookedByYou")}</span>}
                  {r.status === "awaiting_guardian" && r.expiresAt && (
                    <span className="text-xs text-text-muted">{t("playerPortal.requests.holdUntil", { date: f.dateTime(r.expiresAt) })}</span>
                  )}
                </div>
                {r.pay && onPay && (
                  <PayOwn pay={r.pay} title={r.title} onPay={onPay} disabled={busy !== null} onBusy={(b) => setBusy(b ? r.consentRequestId : null)} />
                )}
                {r.status === "declined" && r.note && (
                  <p className="rounded-lg border border-border-soft bg-surface px-3 py-2 text-sm text-text" data-testid="decline-note">
                    {t("playerPortal.requests.parentNote", { note: r.note })}
                  </p>
                )}
              </div>
              {canCancelRequest(r.status) && (
                <button type="button" onClick={() => cancel(r.consentRequestId)} disabled={busy !== null}
                  className="btn-pill btn-pill-sm btn-pill-outline shrink-0 disabled:opacity-60"
                  aria-label={t("playerPortal.requests.cancelFor", { title: r.title })}>
                  {t("playerPortal.requests.cancel")}
                </button>
              )}
            </li>
          );
        })}
      </ul>
      <p aria-live="polite" className={msg ? (msg.ok ? "text-sm text-success" : "text-sm text-danger") : "sr-only"}>{msg?.text ?? ""}</p>
    </div>
  );
}
