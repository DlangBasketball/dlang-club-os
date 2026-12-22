"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Mail, ShieldCheck } from "lucide-react";
import { Button, FieldHint, Input, Label, Select, Textarea } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { ASSISTED_CHANNELS, ASSISTED_NOTE_MAX, isFutureDay, type AdminGuardianOption, type AssistedChannel } from "@/lib/player/admin";
import { adminAssistApproval, adminInviteByEmail } from "./actions";

type Msg = { ok: boolean; text: string } | null;

function Status({ msg, testId }: { msg: Msg; testId?: string }) {
  // Always mounted so screen readers hear the result (aria-live).
  return (
    <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} data-testid={testId}
       className={msg ? (msg.ok ? "text-sm text-success" : "text-sm text-danger") : "sr-only"}>
      {msg?.text ?? ""}
    </p>
  );
}

/** (a) Admin: invite the child's own e-mail. Gives no approval. */
export function AdminInviteForm({ athleteId }: { athleteId: string }) {
  const t = useT();
  const router = useRouter();
  const id = React.useId();
  const [email, setEmail] = React.useState("");
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<Msg>(null);
  async function go(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true); setMsg(null);
    const res = await adminInviteByEmail(athleteId, email);
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.admin.setup.sent") : res.error });
    if (res.ok) { setEmail(""); router.refresh(); }
  }
  return (
    <form onSubmit={(e) => void go(e)} className="space-y-3" data-testid="admin-invite-form">
      <div>
        <Label htmlFor={`${id}-email`}>{t("playerAccess.admin.setup.emailLabel")}</Label>
        <Input id={`${id}-email`} type="email" autoComplete="off" required maxLength={254} value={email}
               onChange={(e) => setEmail(e.target.value)} data-testid="admin-invite-email" />
      </div>
      <Button type="submit" variant="secondary" loading={busy} disabled={busy || !email.trim()} data-testid="admin-invite-send">
        <Mail className="h-4 w-4" aria-hidden /> {t("playerAccess.admin.setup.send")}
      </Button>
      <Status msg={msg} />
    </form>
  );
}

/**
 * Confirm approval (or restore) on behalf of a NAMED guardian of this athlete.
 * Only guardians the database allows are selectable (restore: the revoking
 * guardian only). Date not in the future (club day); note max 300, no medical
 * data; the confirmation tick is mandatory. The database re-checks everything.
 */
export function AssistedApprovalForm({ athleteId, child, guardians, today, restore }: {
  athleteId: string; child: string; guardians: AdminGuardianOption[]; today: string; restore: boolean;
}) {
  const t = useT();
  const router = useRouter();
  const id = React.useId();
  const allowed = guardians.filter((g) => g.canConfirm);
  const [guardian, setGuardian] = React.useState(allowed.length === 1 ? allowed[0].profileId : "");
  const [channel, setChannel] = React.useState<AssistedChannel>("in_person");
  const [date, setDate] = React.useState(today);
  const [note, setNote] = React.useState("");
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
    const res = await adminAssistApproval({ athleteId, guardianProfileId: guardian, channel, confirmedOn: date, note: note.trim() || null, confirmed: true });
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.admin.assist.done", { child }) : res.error });
    if (res.ok) router.refresh();
  }

  return (
    <form onSubmit={(e) => void go(e)} className="space-y-3" data-testid="assisted-form" noValidate>
      <p className="text-sm text-text-secondary">{t("playerAccess.admin.assist.intro", { child })}</p>
      <div>
        <Label htmlFor={`${id}-guardian`}>{t("playerAccess.admin.assist.guardian")}</Label>
        <Select id={`${id}-guardian`} value={guardian} onChange={(e) => setGuardian(e.target.value)} required data-testid="assisted-guardian">
          <option value="">{t("playerAccess.admin.assist.choose")}</option>
          {guardians.map((g) => (
            <option key={g.profileId} value={g.profileId} disabled={!g.canConfirm}>{g.name}</option>
          ))}
        </Select>
      </div>
      <fieldset>
        <legend className="mb-1.5 block text-[11px] font-medium uppercase tracking-[0.12em] text-text-muted">{t("playerAccess.admin.assist.channel")}</legend>
        <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
          {ASSISTED_CHANNELS.map((c) => (
            <label key={c} className="flex min-h-11 cursor-pointer items-center gap-2 rounded-md border border-border bg-surface-elevated px-3 text-sm text-text">
              <input type="radio" name={`${id}-channel`} value={c} checked={channel === c} onChange={() => setChannel(c)}
                     className="h-4 w-4 accent-[var(--red-primary)]" data-testid={`assisted-channel-${c}`} />
              {channelLabel[c]}
            </label>
          ))}
        </div>
      </fieldset>
      <div>
        <Label htmlFor={`${id}-date`}>{t("playerAccess.admin.assist.date")}</Label>
        <Input id={`${id}-date`} type="date" max={today} value={date} onChange={(e) => setDate(e.target.value)} required
               aria-invalid={future || undefined} className="sm:w-48" data-testid="assisted-date" />
        {future && <FieldHint error>{t("playerPortal.errors.DATE_IN_FUTURE")}</FieldHint>}
      </div>
      <div>
        <Label htmlFor={`${id}-note`}>{t("playerAccess.admin.assist.note")}</Label>
        <Textarea id={`${id}-note`} value={note} maxLength={ASSISTED_NOTE_MAX} onChange={(e) => setNote(e.target.value)}
                  aria-describedby={`${id}-note-hint`} className="min-h-[64px]" data-testid="assisted-note" />
        <FieldHint id={`${id}-note-hint`}>{t("playerAccess.admin.assist.noteHint")}</FieldHint>
      </div>
      <label className="flex min-h-11 cursor-pointer items-start gap-3 text-sm text-text">
        <input type="checkbox" className="mt-0.5 h-5 w-5 shrink-0 accent-[var(--red-primary)]" checked={confirmed}
               onChange={(e) => setConfirmed(e.target.checked)} required data-testid="assisted-check" />
        <span>{t("playerAccess.admin.assist.check")}</span>
      </label>
      <Button type="submit" loading={busy} disabled={busy || !ready} data-testid="assisted-submit">
        <ShieldCheck className="h-4 w-4" aria-hidden /> {restore ? t("playerAccess.admin.assist.restoreSubmit") : t("playerAccess.admin.assist.submit")}
      </Button>
      <Status msg={msg} testId="assisted-status" />
    </form>
  );
}
