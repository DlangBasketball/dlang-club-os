"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Button, FieldHint, Input, Label } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { useT } from "@/lib/i18n/client";
import { savePlayerPortalSettings } from "./actions";
import { settingsIssues, type SettingsDraft } from "./rules";

function Toggle({ id, label, hint, checked, onChange, disabled }: { id: string; label: string; hint?: string; checked: boolean; onChange: (v: boolean) => void; disabled?: boolean }) {
  return (
    <div className="flex items-start justify-between gap-4 py-3">
      <div className="min-w-0">
        <label htmlFor={id} className="text-sm font-medium text-text">{label}</label>
        {hint && <p id={`${id}-hint`} className="mt-0.5 text-xs text-text-muted">{hint}</p>}
      </div>
      <input id={id} type="checkbox" role="switch" aria-checked={checked} aria-describedby={hint ? `${id}-hint` : undefined}
        className="mt-0.5 h-6 w-6 shrink-0 accent-[var(--red-primary)]" checked={checked} disabled={disabled} onChange={(e) => onChange(e.target.checked)} />
    </div>
  );
}

/**
 * Admin > Settings > Player app (spec S8): approval age (with the legal floor
 * shown and enforced), requests on/off, player messaging on/off, replies in
 * channels, quiet hours for minors and message retention. Finance can read
 * but not save (`canEdit`); the server checks the admin role again.
 */
export function PlayerAppSettingsForm({ initial, floor, canEdit, featureEnabled }: { initial: SettingsDraft; floor: number; canEdit: boolean; featureEnabled: boolean }) {
  const t = useT();
  const router = useRouter();
  const [d, setD] = React.useState<SettingsDraft>(initial);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const id = React.useId();
  const issues = settingsIssues(d, floor);
  const set = <K extends keyof SettingsDraft>(k: K, v: SettingsDraft[K]) => { setD((x) => ({ ...x, [k]: v })); setMsg(null); };

  async function save(e: React.FormEvent) {
    e.preventDefault();
    if (issues.length) return;
    setBusy(true); setMsg(null);
    const res = await savePlayerPortalSettings(d);
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.settings.saved") : res.error });
    if (res.ok) { setD({ ...d, ...res.data }); router.refresh(); }
  }

  return (
    <form onSubmit={(e) => void save(e)} className="max-w-2xl space-y-4" noValidate data-testid="player-app-settings">
      <SectionCard title={t("playerAccess.settings.switchTitle")}>
        <Toggle id={`${id}-on`} label={t("playerAccess.settings.portalEnabled")} hint={featureEnabled ? t("playerAccess.settings.portalEnabledHint") : t("playerAccess.settings.featureOff")}
          checked={d.portalEnabled} onChange={(v) => set("portalEnabled", v)} disabled={!canEdit} />
      </SectionCard>

      <SectionCard title={t("playerAccess.settings.accountsTitle")}>
        <Label htmlFor={`${id}-age`}>{t("playerAccess.settings.approvalAge")}</Label>
        <Input id={`${id}-age`} type="number" inputMode="numeric" min={Math.max(0, floor)} max={18} className="w-28" disabled={!canEdit}
          value={Number.isFinite(d.approvalAge) ? d.approvalAge : ""} aria-invalid={issues.includes("belowFloor") || issues.includes("aboveCeiling")}
          aria-describedby={`${id}-age-hint ${id}-age-floor`} onChange={(e) => set("approvalAge", e.target.valueAsNumber)} data-testid="approval-age" />
        <FieldHint id={`${id}-age-hint`}>{t("playerAccess.settings.approvalAgeHint")}</FieldHint>
        <FieldHint id={`${id}-age-floor`}>{t("playerAccess.settings.floors", { floor: Math.max(0, floor) })}</FieldHint>
        {issues.includes("belowFloor") && <FieldHint error>{t("playerAccess.settings.belowFloor", { floor: Math.max(0, floor) })}</FieldHint>}
        {issues.includes("aboveCeiling") && <FieldHint error>{t("playerAccess.settings.aboveCeiling")}</FieldHint>}
      </SectionCard>

      <SectionCard title={t("playerAccess.settings.selfBookingTitle")}>
        <Toggle id={`${id}-sb`} label={t("playerAccess.settings.selfBooking")} hint={t("playerAccess.settings.selfBookingHint")}
          checked={d.selfBookingEnabled} onChange={(v) => set("selfBookingEnabled", v)} disabled={!canEdit} />
        <Label htmlFor={`${id}-sbage`}>{t("playerAccess.settings.selfBookingAge")}</Label>
        <Input id={`${id}-sbage`} type="number" inputMode="numeric" min={Math.max(0, floor)} max={18} className="w-28" disabled={!canEdit || !d.selfBookingEnabled}
          value={Number.isFinite(d.selfBookingMinAge) ? d.selfBookingMinAge : ""} aria-invalid={issues.includes("selfAgeBelowFloor") || issues.includes("selfAgeAboveCeiling")}
          aria-describedby={`${id}-sbage-hint`} onChange={(e) => set("selfBookingMinAge", e.target.valueAsNumber)} data-testid="self-booking-age" />
        <FieldHint id={`${id}-sbage-hint`}>{t("playerAccess.settings.selfBookingAgeHint", { floor: Math.max(0, floor) })}</FieldHint>
        {issues.includes("selfAgeBelowFloor") && <FieldHint error>{t("playerAccess.settings.belowFloor", { floor: Math.max(0, floor) })}</FieldHint>}
        {issues.includes("selfAgeAboveCeiling") && <FieldHint error>{t("playerAccess.settings.aboveCeiling")}</FieldHint>}
      </SectionCard>

      <SectionCard title={t("playerAccess.settings.featuresTitle")} bodyClassName="divide-y divide-border-soft">
        <Toggle id={`${id}-req`} label={t("playerAccess.settings.requests")} hint={t("playerAccess.settings.requestsHint")} checked={d.requestsEnabled} onChange={(v) => set("requestsEnabled", v)} disabled={!canEdit} />
        <Toggle id={`${id}-msg`} label={t("playerAccess.settings.messaging")} hint={t("playerAccess.settings.messagingHint")} checked={d.messagingEnabled} onChange={(v) => set("messagingEnabled", v)} disabled={!canEdit} />
        <Toggle id={`${id}-rep`} label={t("playerAccess.settings.replies")} checked={d.repliesInChannels} onChange={(v) => set("repliesInChannels", v)} disabled={!canEdit} />
      </SectionCard>

      <SectionCard title={t("playerAccess.settings.quiet")}>
        <p className="mb-3 text-xs text-text-muted">{t("playerAccess.settings.quietHint")}</p>
        <div className="flex flex-wrap gap-4">
          <div>
            <Label htmlFor={`${id}-qs`}>{t("playerAccess.settings.quietStart")}</Label>
            <Input id={`${id}-qs`} type="time" className="w-32" value={d.quietStart} disabled={!canEdit} aria-invalid={issues.includes("quietHours")} onChange={(e) => set("quietStart", e.target.value)} />
          </div>
          <div>
            <Label htmlFor={`${id}-qe`}>{t("playerAccess.settings.quietEnd")}</Label>
            <Input id={`${id}-qe`} type="time" className="w-32" value={d.quietEnd} disabled={!canEdit} aria-invalid={issues.includes("quietHours")} onChange={(e) => set("quietEnd", e.target.value)} />
          </div>
        </div>
        {issues.includes("quietHours") && <FieldHint error>{t("playerAccess.settings.quietInvalid")}</FieldHint>}
      </SectionCard>

      <SectionCard title={t("playerAccess.settings.retentionTitle")}>
        <Label htmlFor={`${id}-ret`}>{t("playerAccess.settings.retention")}</Label>
        <Input id={`${id}-ret`} type="number" inputMode="numeric" min={12} max={120} className="w-28" disabled={!canEdit}
          value={Number.isFinite(d.retentionMonths) ? d.retentionMonths : ""} aria-invalid={issues.includes("retention")} aria-describedby={`${id}-ret-hint`}
          onChange={(e) => set("retentionMonths", e.target.valueAsNumber)} />
        <FieldHint id={`${id}-ret-hint`}>{t("playerAccess.settings.retentionHint")}</FieldHint>
        {issues.includes("retention") && <FieldHint error>{t("playerAccess.settings.retentionInvalid")}</FieldHint>}
      </SectionCard>

      {canEdit && (
        <div className="flex flex-wrap items-center gap-3">
          <Button type="submit" loading={busy} disabled={busy || issues.length > 0} data-testid="settings-save">{t("playerAccess.settings.save")}</Button>
          <span aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} className={msg ? (msg.ok ? "text-sm text-success" : "text-sm text-danger") : "sr-only"}>{msg?.text ?? ""}</span>
        </div>
      )}
    </form>
  );
}
