"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { ShieldCheck } from "lucide-react";
import { Button, FieldHint, Input, Label, Select } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { ASSISTED_CHANNELS, isFutureDay, type AdminGuardianOption, type AssistedChannel } from "@/lib/player/admin";
import type { GuardianSelfBookingView } from "@/lib/player/contract";
import { adminSetChildSelfBooking } from "./actions";
import { selfBookingGuardians } from "./rules";

type Msg = { ok: boolean; text: string } | null;

/**
 * Admin athlete page: change "book and pay in the app" on a named guardian's
 * confirmation (assisted form, same rules as 109860-109890): who, how, when,
 * ticked. When a guardian switched it off, only THAT guardian can be named to
 * switch it back on. The database re-checks everything.
 */
export function AdminSelfBookingForm({ view, guardians, child, today }: {
  view: GuardianSelfBookingView; guardians: AdminGuardianOption[]; child: string; today: string;
}) {
  const t = useT();
  const router = useRouter();
  const id = React.useId();
  const next = !view.allowed;
  const options = selfBookingGuardians(guardians, next, view.offById ?? null);
  const selectable = options.filter((g) => g.selectable);
  const [guardian, setGuardian] = React.useState(selectable.length === 1 ? selectable[0].profileId : "");
  const [channel, setChannel] = React.useState<AssistedChannel>("in_person");
  const [date, setDate] = React.useState(today);
  const [confirmed, setConfirmed] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<Msg>(null);
  const future = Boolean(date) && isFutureDay(date, today);
  const ready = Boolean(guardian) && confirmed && Boolean(date) && !future;
  const channelLabel: Record<AssistedChannel, string> = {
    in_person: t("playerAccess.admin.assist.channels.in_person"),
    phone: t("playerAccess.admin.assist.channels.phone"),
    email: t("playerAccess.admin.assist.channels.email"),
    paper_form: t("playerAccess.admin.assist.channels.paper_form"),
  };

  async function go(e: React.FormEvent) {
    e.preventDefault();
    if (!ready) { setMsg({ ok: false, text: future ? t("playerPortal.errors.DATE_IN_FUTURE") : t("playerAccess.admin.assist.required") }); return; }
    setBusy(true); setMsg(null);
    const res = await adminSetChildSelfBooking({ athleteId: view.athleteId, guardianProfileId: guardian, allowed: next, channel, confirmedOn: date, confirmed: true });
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t(next ? "playerAccess.selfBooking.turnedOn" : "playerAccess.selfBooking.turnedOff", { child }) : res.error });
    if (res.ok) { setConfirmed(false); router.refresh(); }
  }

  return (
    <form onSubmit={(e) => void go(e)} className="space-y-3" data-testid="admin-self-booking-form" noValidate>
      <p className="text-sm text-text-secondary">{t(next ? "playerAccess.selfBooking.admin.introOn" : "playerAccess.selfBooking.admin.introOff", { child })}</p>
      {view.offLinked && next && (
        <p className="text-sm text-text-secondary" data-testid="admin-self-booking-linked">{t("playerAccess.selfBooking.admin.offLinked", { child })}</p>
      )}
      {view.offByName && next && (
        <p className="text-sm text-text-secondary" data-testid="admin-self-booking-rule">{t("playerAccess.selfBooking.admin.onlyRevoker", { name: view.offByName })}</p>
      )}
      <div>
        <Label htmlFor={`${id}-guardian`}>{t("playerAccess.admin.assist.guardian")}</Label>
        <Select id={`${id}-guardian`} value={guardian} onChange={(e) => setGuardian(e.target.value)} required data-testid="admin-self-booking-guardian">
          <option value="">{t("playerAccess.admin.assist.choose")}</option>
          {options.map((g) => <option key={g.profileId} value={g.profileId} disabled={!g.selectable}>{g.name}</option>)}
        </Select>
      </div>
      <fieldset>
        <legend className="mb-1.5 block text-[11px] font-medium uppercase tracking-[0.12em] text-text-muted">{t("playerAccess.admin.assist.channel")}</legend>
        <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
          {ASSISTED_CHANNELS.map((c) => (
            <label key={c} className="flex min-h-11 cursor-pointer items-center gap-2 rounded-md border border-border bg-surface-elevated px-3 text-sm text-text">
              <input type="radio" name={`${id}-channel`} value={c} checked={channel === c} onChange={() => setChannel(c)} className="h-4 w-4 accent-[var(--red-primary)]" />
              {channelLabel[c]}
            </label>
          ))}
        </div>
      </fieldset>
      <div>
        <Label htmlFor={`${id}-date`}>{t("playerAccess.admin.assist.date")}</Label>
        <Input id={`${id}-date`} type="date" max={today} value={date} onChange={(e) => setDate(e.target.value)} required aria-invalid={future || undefined} className="sm:w-48" />
        {future && <FieldHint error>{t("playerPortal.errors.DATE_IN_FUTURE")}</FieldHint>}
      </div>
      <label className="flex min-h-11 cursor-pointer items-start gap-3 text-sm text-text">
        <input type="checkbox" className="mt-0.5 h-5 w-5 shrink-0 accent-[var(--red-primary)]" checked={confirmed}
          onChange={(e) => setConfirmed(e.target.checked)} required data-testid="admin-self-booking-check" />
        <span>{t("playerAccess.selfBooking.admin.check", { child })}</span>
      </label>
      <Button type="submit" variant={next ? "primary" : "secondary"} loading={busy} disabled={busy || !ready} data-testid="admin-self-booking-submit">
        <ShieldCheck className="h-4 w-4" aria-hidden /> {t(next ? "playerAccess.selfBooking.admin.submitOn" : "playerAccess.selfBooking.admin.submitOff")}
      </Button>
      <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} data-testid="admin-self-booking-status"
        className={msg ? (msg.ok ? "text-sm text-success" : "text-sm text-danger") : "sr-only"}>{msg?.text ?? ""}</p>
    </form>
  );
}
