"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Wallet } from "lucide-react";
import { Button, FieldHint, Input, Label } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { useFormat, useT } from "@/lib/i18n/client";
import type { GuardianSelfBookingView } from "@/lib/player/contract";
import { setChildSelfBooking, setChildSelfBookingLimit } from "./actions";
import { parseLimit, selfBookingCard } from "./rules";

type Msg = { ok: boolean; text: string } | null;

function Status({ msg, testId }: { msg: Msg; testId?: string }) {
  return (
    <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} data-testid={testId}
      className={msg ? (msg.ok ? "text-sm text-success" : "text-sm text-danger") : "sr-only"}>
      {msg?.text ?? ""}
    </p>
  );
}

/**
 * Parent child page (founder decision 2026-12-22): "Allow <first name> to book
 * and pay in the app", and an optional monthly limit. Any guardian can switch
 * it off at any time; once a guardian switched it off, only that guardian (or
 * the club, on that guardian's confirmation) can switch it back on. The
 * database decides every case; this card only explains it.
 */
export function SelfBookingCard({ view, child }: { view: GuardianSelfBookingView; child: string }) {
  const t = useT();
  const f = useFormat();
  const router = useRouter();
  const [v, setV] = React.useState(view);
  const [busy, setBusy] = React.useState<"switch" | "limit" | null>(null);
  const [msg, setMsg] = React.useState<Msg>(null);
  const [limitMsg, setLimitMsg] = React.useState<Msg>(null);
  const [limit, setLimit] = React.useState(view.monthlyLimit === null ? "" : String(view.monthlyLimit));
  const id = React.useId();
  React.useEffect(() => setV(view), [view]);
  const card = selfBookingCard(v);
  if (!card.show) return null;
  const currency = v.currency || f.currency;

  async function toggle(next: boolean) {
    if (!next && !window.confirm(t("playerAccess.selfBooking.offConfirm", { child }))) return;
    setBusy("switch"); setMsg(null);
    const res = await setChildSelfBooking(v.athleteId, next);
    setBusy(null);
    if (res.ok) { setV(res.data); router.refresh(); }
    setMsg({ ok: res.ok, text: res.ok ? t(next ? "playerAccess.selfBooking.turnedOn" : "playerAccess.selfBooking.turnedOff", { child }) : res.error });
  }

  async function saveLimit(e: React.FormEvent) {
    e.preventDefault();
    const p = parseLimit(limit);
    if (!p.ok) { setLimitMsg({ ok: false, text: t("playerAccess.selfBooking.limitInvalid") }); return; }
    setBusy("limit"); setLimitMsg(null);
    const res = await setChildSelfBookingLimit(v.athleteId, p.value);
    setBusy(null);
    if (res.ok) { setV(res.data); router.refresh(); }
    setLimitMsg({ ok: res.ok, text: res.ok ? (p.value === null ? t("playerAccess.selfBooking.limitRemoved") : t("playerAccess.selfBooking.limitSaved")) : res.error });
  }

  return (
    <SectionCard title={t("playerAccess.selfBooking.title")} icon={<Wallet />}>
      <div className="space-y-4" data-testid="self-booking-card">
        <div className="flex items-start justify-between gap-4">
          <div className="min-w-0">
            <label htmlFor={`${id}-on`} className="text-sm font-medium text-text">{t("playerAccess.selfBooking.allow", { child })}</label>
            <p id={`${id}-hint`} className="mt-0.5 text-xs text-text-muted">{t("playerAccess.selfBooking.hint", { child })}</p>
          </div>
          <input id={`${id}-on`} type="checkbox" role="switch" aria-checked={card.checked} aria-describedby={`${id}-hint ${id}-note`}
            className="mt-0.5 h-6 w-6 shrink-0 accent-[var(--red-primary)]" checked={card.checked} disabled={card.disabled || busy !== null}
            onChange={(e) => void toggle(e.target.checked)} data-testid="self-booking-switch" />
        </div>
        {card.note && (
          <p id={`${id}-note`} className="text-sm text-text-secondary" data-testid="self-booking-note">
            {t(`playerAccess.selfBooking.note.${card.note}`, { child, age: v.minAge, floor: v.legalFloor })}
          </p>
        )}
        <Status msg={msg} testId="self-booking-msg" />

        {v.clubEnabled && card.note !== "belowFloor" && (
          <form onSubmit={(e) => void saveLimit(e)} className="space-y-2 border-t border-border-soft pt-4" noValidate>
            <Label htmlFor={`${id}-limit`}>{t("playerAccess.selfBooking.limitLabel", { currency })}</Label>
            <div className="flex flex-wrap items-center gap-2">
              <Input id={`${id}-limit`} inputMode="decimal" className="w-32" value={limit} onChange={(e) => { setLimit(e.target.value); setLimitMsg(null); }}
                aria-describedby={`${id}-limit-hint`} placeholder={t("playerAccess.selfBooking.limitNone")} data-testid="self-booking-limit" />
              <Button type="submit" variant="secondary" loading={busy === "limit"} disabled={busy !== null} data-testid="self-booking-limit-save">
                {t("playerAccess.selfBooking.limitSave")}
              </Button>
            </div>
            <FieldHint id={`${id}-limit-hint`}>
              {t("playerAccess.selfBooking.limitHint", { child })}{" "}
              {t("playerAccess.selfBooking.spent", { amount: f.money(v.spentThisMonth, currency) })}
            </FieldHint>
            {v.limitLockedByOther && v.monthlyLimit !== null && <FieldHint>{t("playerAccess.selfBooking.limitByOther")}</FieldHint>}
            <Status msg={limitMsg} testId="self-booking-limit-msg" />
          </form>
        )}
        <p className="text-xs text-text-muted">{t("playerAccess.selfBooking.never")}</p>
      </div>
    </SectionCard>
  );
}
