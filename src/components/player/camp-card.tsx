"use client";

import * as React from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { CheckCircle2, Send, Ticket } from "lucide-react";
import { Badge } from "@/components/ui";
import { useFormat, useLocaleContext, useT } from "@/lib/i18n/client";
import type { RequestCampInput } from "@/lib/player/contract";
import { cn } from "@/lib/utils";
import type { PlayerCampOffer, UiResult } from "./types";
import { safeCall } from "./safe-call";
import { campWeekdays, dayKeyDate, needsDayPick, requestOutcome, type BookingMode } from "./view";

/**
 * One open camp edition for the player (spec S5). Minors pick an option and
 * tap "Ask my parent": a request that holds a place for 48 h until a
 * guardian approves and pays. With self-booking (109900: 18+, or a minor
 * whose parents allow it) the same form books at once ("Book"): the place
 * is held exactly as for a parent booking, the invoice goes to the family
 * and the player can pay it under "My requests". An 18+ login that also has
 * the parent app opens the adult ("Myself") flow. No price is shown here.
 */
export function CampCard({
  camp,
  mode,
  bookHref,
  onRequest,
}: {
  camp: PlayerCampOffer;
  mode: BookingMode;
  bookHref: string;
  onRequest: (input: RequestCampInput) => Promise<UiResult>;
}) {
  const t = useT();
  const f = useFormat();
  const router = useRouter();
  const [option, setOption] = React.useState<string>(camp.options[0]?.id ?? "");
  // Day-pick options (fewer days than the camp): the player ticks exactly `daysCount` weekdays.
  const { intlLocale } = useLocaleContext();
  const fmt = React.useMemo(() => ({
    full: new Intl.DateTimeFormat(intlLocale, { weekday: "long", day: "numeric", month: "long", timeZone: "UTC" }),
    wd: new Intl.DateTimeFormat(intlLocale, { weekday: "short", timeZone: "UTC" }),
    dn: new Intl.DateTimeFormat(intlLocale, { day: "numeric", timeZone: "UTC" }),
  }), [intlLocale]);
  const weekdays = React.useMemo(() => campWeekdays(camp.startsOn, camp.endsOn), [camp.startsOn, camp.endsOn]);
  const chosen = camp.options.find((o) => o.id === option) ?? null;
  const pickCount = chosen && needsDayPick(chosen.daysCount, weekdays.length) ? chosen.daysCount : 0;
  const [days, setDays] = React.useState<string[]>([]);
  const daysOk = pickCount === 0 || days.length === pickCount;
  const [busy, setBusy] = React.useState(false);
  const [done, setDone] = React.useState<"booked" | "asked" | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  // One request id per intent: a retry after a network error reuses it (idempotent on the server).
  const intent = React.useRef<string | null>(null);
  const selectId = React.useId();
  const requested = camp.alreadyRequested || done !== null;
  const form = mode === "ask" || mode === "self";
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
      ...(pickCount > 0 ? { days: [...days].sort() } : {}),
      requestId: intent.current as string,
    }));
    setBusy(false);
    if (res.ok) {
      intent.current = null;
      const out = requestOutcome(res.data);
      setDone(out.booked ? "booked" : "asked");
      setMsg({ ok: true, text: out.booked ? t("playerPortal.selfBooking.outcome.booked")
        : out.hint ? `${t("playerPortal.camps.requested")} ${t(`playerPortal.selfBooking.outcome.${out.hint}`)}` : t("playerPortal.camps.requested") });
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
        {done === "booked" ? (
          <Badge tone="success" dot>{t("playerPortal.selfBooking.bookedChip")}</Badge>
        ) : requested ? (
          <Badge tone="warning" dot>{t("playerPortal.camps.alreadyRequested")}</Badge>
        ) : camp.availability === "full" ? (
          <Badge tone="neutral">{t("playerPortal.camps.fullChip")}</Badge>
        ) : null}
      </div>

      {!requested && camp.availability === "full" && (
        <p className="text-sm text-text-muted">{t("playerPortal.camps.full")}</p>
      )}

      {!requested && camp.availability !== "full" && form && (
        <div className="space-y-2">
          {camp.options.length > 1 && (
            <div className="space-y-1">
              <label htmlFor={selectId} className="text-xs font-bold uppercase tracking-wide text-text-muted">{t("playerPortal.camps.option")}</label>
              <select id={selectId} value={option} onChange={(e) => { setOption(e.target.value); setDays([]); intent.current = null; }}
                className="touch-target w-full rounded-md border border-border bg-surface-input px-3 text-base text-text focus-visible:outline-none focus-visible:shadow-focus">
                {camp.options.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
              </select>
            </div>
          )}
          {pickCount > 0 && (
            <fieldset className="space-y-1" data-testid="camp-days">
              <legend className="text-xs font-bold uppercase tracking-wide text-text-muted">
                {t("playerPortal.camps.pickDays", { count: pickCount, chosen: days.length })}
              </legend>
              <div className="grid grid-cols-5 gap-1">
                {weekdays.map((k) => {
                  const on = days.includes(k);
                  const full = fmt.full.format(dayKeyDate(k));
                  return (
                    <label key={k} title={full}
                      className={cn("touch-target flex cursor-pointer flex-col items-center justify-center rounded-xl border text-center text-xs font-bold focus-within:shadow-focus",
                        on ? "border-brand-primary bg-brand-primary text-on-brand" : "border-border-soft bg-surface text-text")}>
                      <input type="checkbox" className="sr-only" checked={on} aria-label={full}
                        disabled={!on && days.length >= pickCount}
                        onChange={() => { intent.current = null; setDays((d) => (on ? d.filter((x) => x !== k) : [...d, k])); }} />
                      <span aria-hidden>{fmt.wd.format(dayKeyDate(k)).replace(/\.$/, "")}</span>
                      <span aria-hidden className="athletic-num text-base leading-none">{fmt.dn.format(dayKeyDate(k)).replace(/\.$/, "")}</span>
                    </label>
                  );
                })}
              </div>
            </fieldset>
          )}
          <button type="button" onClick={ask} disabled={busy || !daysOk} aria-busy={busy} className="btn-pill btn-pill-brand w-full disabled:opacity-60"
            data-testid={mode === "self" ? "camp-book-self" : "camp-ask"}>
            <Send className="h-4 w-4" aria-hidden />{mode === "self" ? t("playerPortal.selfBooking.book") : t("playerPortal.camps.ask")}
          </button>
          <p className="text-xs text-text-muted">
            {mode === "self"
              ? (camp.availability === "approval" ? t("playerPortal.selfBooking.campHintApproval") : t("playerPortal.selfBooking.campHint"))
              : camp.availability === "approval" ? t("playerPortal.camps.askHintApproval") : t("playerPortal.camps.askHint")}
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
