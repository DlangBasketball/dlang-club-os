"use client";

import * as React from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { DateBadge } from "@/components/athletic/date-badge";
import { EventRow } from "@/components/athletic/event-row";
import { Badge } from "@/components/ui";
import { useLocaleContext, useT } from "@/lib/i18n/client";
import type { RequestTrainingInput } from "@/lib/player/contract";
import { cn } from "@/lib/utils";
import type { PlayerTrainingSlot, UiResult } from "./types";
import { safeCall } from "./safe-call";
import { requestOutcome, type BookingMode } from "./view";

/**
 * One free personal-training slot of one of the player's coaches (spec S6).
 * Minor: "Request" (guardian consent, then the coach's approval).
 * 18+: "Book" opens the existing adult booking flow. No price.
 */
export function PtSlotRow({
  slot,
  mode,
  bookHref,
  onRequest,
  timeZone,
}: {
  slot: PlayerTrainingSlot;
  mode: BookingMode;
  bookHref: string;
  onRequest: (input: RequestTrainingInput) => Promise<UiResult>;
  timeZone: string;
}) {
  const t = useT();
  const ctx = useLocaleContext();
  const router = useRouter();
  const [busy, setBusy] = React.useState(false);
  const [done, setDone] = React.useState<"booked" | "asked" | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const intent = React.useRef<string | null>(null);
  const time = new Intl.DateTimeFormat(ctx.intlLocale, { hour: "2-digit", minute: "2-digit", timeZone });
  const start = time.format(new Date(slot.startsAt));
  const coach = slot.coachName ?? t("playerPortal.training.yourCoach");

  async function request() {
    setBusy(true);
    setMsg(null);
    intent.current ??= crypto.randomUUID();
    const res = await safeCall(() => onRequest({
      serviceId: slot.serviceId,
      coachId: slot.coachId,
      sessionId: slot.sessionId,
      startsAt: slot.sessionId ? null : slot.startsAt,
      requestId: intent.current as string,
    }));
    setBusy(false);
    if (res.ok) {
      intent.current = null;
      const out = requestOutcome(res.data);
      setDone(out.booked ? "booked" : "asked");
      setMsg({ ok: true, text: out.booked ? t("playerPortal.selfBooking.outcome.bookedTraining")
        : out.hint ? `${t("playerPortal.training.requested")} ${t(`playerPortal.selfBooking.outcome.${out.hint}`)}` : t("playerPortal.training.requested") });
      router.refresh();
    } else setMsg({ ok: false, text: res.error || t("playerPortal.common.genericError") });
  }

  const action = done === "booked" ? (
    <Badge tone="info" dot>{t("playerPortal.selfBooking.waitingCoach")}</Badge>
  ) : done ? (
    <Badge tone="warning" dot>{t("playerPortal.status.awaiting_guardian")}</Badge>
  ) : mode === "ask" || mode === "self" ? (
    <button type="button" onClick={request} disabled={busy} aria-busy={busy} className="btn-pill btn-pill-sm btn-pill-brand disabled:opacity-60"
      data-testid={mode === "self" ? "pt-book-self" : "pt-request"}
      aria-label={mode === "self" ? t("playerPortal.selfBooking.bookWith", { coach, time: start }) : t("playerPortal.training.requestWith", { coach, time: start })}>
      {mode === "self" ? t("playerPortal.selfBooking.book") : t("playerPortal.training.request")}
    </button>
  ) : mode === "book" ? (
    <Link href={bookHref as never} className="btn-pill btn-pill-sm btn-pill-brand">{t("playerPortal.training.book")}</Link>
  ) : null;

  return (
    <div data-testid="pt-slot">
      <EventRow
        badge={<DateBadge date={slot.startsAt} locale={ctx.intlLocale} timeZone={timeZone} />}
        title={`${slot.serviceName} · ${coach}`}
        meta={[`${start}–${time.format(new Date(slot.endsAt))}`, slot.location].filter(Boolean).join(" · ")}
        action={action}
      />
      <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} className={cn("pt-1 text-sm", msg?.ok ? "text-success" : "text-danger", !msg && "sr-only")}>
        {msg?.text ?? ""}
      </p>
    </div>
  );
}
