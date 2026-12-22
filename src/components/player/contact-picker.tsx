"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Building2, Send, UserRound } from "lucide-react";
import { Textarea } from "@/components/ui/input";
import { useT } from "@/lib/i18n/client";
import type { PlayerResult, StartPlayerDirectInput } from "@/lib/player/contract";
import { playerThreadPath } from "@/lib/messaging/paths";
import { cn } from "@/lib/utils";
import type { PlayerContact } from "./types";
import { safeCall } from "./safe-call";

/**
 * New message (spec §3.4): the player picks one of THEIR coaches or the club
 * office, nobody else (no other players, no other parents; the server
 * enforces it with NOT_ALLOWED). Names only, no contact details. A minor's
 * conversation copies the guardians: the note says so before sending.
 */
export function ContactPicker({
  contacts,
  minor,
  onStart,
}: {
  contacts: PlayerContact[];
  minor: boolean;
  onStart: (input: StartPlayerDirectInput) => Promise<PlayerResult<{ conversationId: string }>>;
}) {
  const t = useT();
  const router = useRouter();
  const [target, setTarget] = React.useState<string | null | undefined>(contacts.length === 1 ? contacts[0].profileId : undefined);
  const [body, setBody] = React.useState("");
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);
  const bodyId = React.useId();
  const keyOf = (c: PlayerContact) => c.profileId ?? "office";

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (target === undefined || !body.trim()) return;
    setBusy(true);
    setErr(null);
    const res = await safeCall(() => onStart({ targetId: target, body: body.trim() }));
    setBusy(false);
    if (res.ok) router.push(playerThreadPath(res.data.conversationId) as never);
    else setErr(res.error || t("playerPortal.common.genericError"));
  }

  return (
    <form onSubmit={submit} className="space-y-4" data-testid="contact-picker">
      <fieldset className="space-y-2">
        <legend className="mb-1 text-xs font-bold uppercase tracking-wide text-text-muted">{t("playerPortal.messages.to")}</legend>
        {contacts.map((c) => {
          const k = keyOf(c);
          const Icon = c.kind === "office" ? Building2 : UserRound;
          const label = c.kind === "office" ? (c.name ?? t("playerPortal.messages.office")) : (c.name ?? t("playerPortal.training.yourCoach"));
          const checked = target !== undefined && (target ?? "office") === k;
          return (
            <label key={k} className={cn("touch-target flex cursor-pointer items-center gap-3 rounded-xl border px-3 py-2.5 transition-colors focus-within:shadow-focus",
              checked ? "border-brand-primary bg-brand-primary-soft" : "border-border-soft bg-surface hover:border-border-strong")}>
              <input type="radio" name="contact" className="sr-only" checked={checked} onChange={() => setTarget(c.profileId)} />
              <Icon className="h-5 w-5 shrink-0 text-brand-primary" aria-hidden />
              <span className="min-w-0 flex-1">
                <span className="block truncate text-base font-bold text-text">{label}</span>
                <span className="block text-xs text-text-muted">{c.kind === "office" ? t("playerPortal.messages.officeRole") : t("playerPortal.messages.coachRole")}</span>
              </span>
            </label>
          );
        })}
      </fieldset>
      <div className="space-y-1">
        <label htmlFor={bodyId} className="text-xs font-bold uppercase tracking-wide text-text-muted">{t("playerPortal.messages.message")}</label>
        <Textarea id={bodyId} value={body} onChange={(e) => setBody(e.target.value)} rows={4} maxLength={4000} />
      </div>
      {minor && <p className="text-xs text-text-muted">{t("playerPortal.messages.guardiansCopiedBeforeSend")}</p>}
      <button type="submit" disabled={busy || target === undefined || !body.trim()} className="btn-pill btn-pill-brand w-full disabled:opacity-60">
        <Send className="h-4 w-4" aria-hidden />{t("playerPortal.messages.send")}
      </button>
      <p aria-live="polite" role={err ? "alert" : undefined} className={err ? "text-sm text-danger" : "sr-only"}>{err ?? ""}</p>
    </form>
  );
}
