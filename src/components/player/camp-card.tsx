"use client";

import * as React from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { CheckCircle2, Send, Ticket } from "lucide-react";
import { Badge } from "@/components/ui";
import { useFormat, useT } from "@/lib/i18n/client";
import type { RequestCampInput } from "@/lib/player/contract";
import { cn } from "@/lib/utils";
import type { PlayerCampOffer, UiResult } from "./types";
import { safeCall } from "./safe-call";

/**
 * One open camp edition for the player (spec S5). Minors pick an option and
 * tap "Ask my parent": a request that holds a place for 48 h until a
 * guardian approves and pays. 18+ players get "Book", which opens the
 * existing adult ("Myself") flow. No price is ever shown here.
 */
export function CampCard({
  camp,
  mode,
  bookHref,
  onRequest,
}: {
  camp: PlayerCampOffer;
  mode: "ask" | "book" | "none";
  bookHref: string;
  onRequest: (input: RequestCampInput) => Promise<UiResult>;
}) {
  const t = useT();
  const f = useFormat();
  const router = useRouter();
  const [option, setOption] = React.useState<string>(camp.options[0]?.id ?? "");
  const [busy, setBusy] = React.useState(false);
  const [done, setDone] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  // One request id per intent: a retry after a network error reuses it (idempotent on the server).
  const intent = React.useRef<string | null>(null);
  const selectId = React.useId();
  const requested = camp.alreadyRequested || done;
  const title = camp.editionName ? `${camp.programName} · ${camp.editionName}` : camp.programName;

  async function ask() {
    setBusy(true);
    setMsg(null);
    intent.current ??= crypto.randomUUID();
    const res = await safeCall(() => onRequest({
      programId: camp.programId,
      editionId: camp.editionId,
      ageGroupId: camp.ageGroupId,
      priceOptionId: option || null,
      requestId: intent.current as string,
    }));
    setBusy(false);
    if (res.ok) {
      intent.current = null;
      setDone(true);
      setMsg({ ok: true, text: t("playerPortal.camps.requested") });
      router.refresh();
    } else setMsg({ ok: false, text: res.error || t("playerPortal.common.genericError") });
  }

  return (
    <article className="space-y-3" data-testid="camp-card" aria-label={title}>
      <div className="flex items-start gap-3">
        <span aria-hidden className="mt-0.5 inline-flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-brand-primary-soft text-brand-primary">
          <Ticket className="h-5 w-5" />
        </span>
        <div className="min-w-0 flex-1">
          <h3 className="text-base font-bold leading-snug text-text">{title}</h3>
          <p className="text-sm text-text-muted">{f.dateRange(camp.startsOn, camp.endsOn)}</p>
          {camp.ageGroupLabel && <p className="text-sm text-text-muted">{camp.ageGroupLabel}</p>}
        </div>
        {requested ? (
          <Badge tone="warning" dot>{t("playerPortal.camps.alreadyRequested")}</Badge>
        ) : camp.availability === "full" ? (
          <Badge tone="neutral">{t("playerPortal.camps.fullChip")}</Badge>
        ) : null}
      </div>

      {!requested && camp.availability === "full" && (
        <p className="text-sm text-text-muted">{t("playerPortal.camps.full")}</p>
      )}

      {!requested && camp.availability !== "full" && mode === "ask" && (
        <div className="space-y-2">
          {camp.options.length > 1 && (
            <div className="space-y-1">
              <label htmlFor={selectId} className="text-xs font-bold uppercase tracking-wide text-text-muted">{t("playerPortal.camps.option")}</label>
              <select id={selectId} value={option} onChange={(e) => setOption(e.target.value)}
                className="touch-target w-full rounded-md border border-border bg-surface-input px-3 text-base text-text focus-visible:outline-none focus-visible:shadow-focus">
                {camp.options.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
              </select>
            </div>
          )}
          <button type="button" onClick={ask} disabled={busy} aria-busy={busy} className="btn-pill btn-pill-brand w-full disabled:opacity-60">
            <Send className="h-4 w-4" aria-hidden />{t("playerPortal.camps.ask")}
          </button>
          <p className="text-xs text-text-muted">
            {camp.availability === "approval" ? t("playerPortal.camps.askHintApproval") : t("playerPortal.camps.askHint")}
          </p>
        </div>
      )}
      {!requested && camp.availability !== "full" && mode === "book" && (
        <Link href={bookHref as never} className="btn-pill btn-pill-brand w-full">{t("playerPortal.camps.book")}</Link>
      )}
      <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined}
        className={cn("flex items-center gap-1.5 text-sm", msg?.ok ? "text-success" : "text-danger", !msg && "sr-only")}>
        {msg?.ok && <CheckCircle2 className="h-4 w-4" aria-hidden />}{msg?.text ?? ""}
      </p>
    </article>
  );
}
