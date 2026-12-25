"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Check, X } from "lucide-react";
import { setRsvp } from "@/lib/sportsops/actions";
import { cn } from "@/lib/utils";
import { useT } from "@/lib/i18n/client";
import { EventRow } from "./event-row";

type Rsvp = "going" | "maybe" | "not_going";

/**
 * Big Going / Can't make it pills (athletic template) with a small "Maybe"
 * below. Same behaviour as RsvpButtons (src/components/schedule/event-controls):
 * optimistic choice, the setRsvp server action (which re-checks that the
 * caller is the athlete's guardian or the athlete), revert on error, then a
 * router refresh.
 */
export function RsvpPills({ eventId, athleteId, current, label }: {
  eventId: string; athleteId: string; current: Rsvp | null;
  /** Athlete's first name: shown above the pills when a family has 2+ athletes on the event. */
  label?: string;
}) {
  const router = useRouter();
  const t = useT();
  const [value, setValue] = React.useState<Rsvp | null>(current);
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);
  React.useEffect(() => setValue(current), [current]);
  async function pick(s: Rsvp) {
    const prev = value;
    setValue(s); setBusy(true); setErr(null);
    const res = await setRsvp(eventId, athleteId, s);
    setBusy(false);
    if (!res.ok) { setValue(prev); setErr(res.error); } else router.refresh();
  }
  const statusText = value === "going" ? t("rsvpButtons.going") : value === "maybe" ? t("rsvpButtons.maybe") : value === "not_going" ? t("rsvpButtons.notGoing") : null;
  return (
    <div className="space-y-2">
      {label && (
        <div className="flex items-center justify-between gap-2 text-sm">
          <span className="font-bold text-text">{label}</span>
          <span aria-live="polite" className={cn("font-bold", value === "going" ? "text-success" : value === "maybe" ? "text-warning" : value === "not_going" ? "text-danger" : "text-text-muted")}>
            {statusText ?? t("athletic.noReply")}
          </span>
        </div>
      )}
      <div role="group" aria-label={label ? t("rsvpButtons.groupFor", { name: label }) : t("rsvpButtons.group")} aria-busy={busy} className="grid grid-cols-2 gap-2.5">
        <button type="button" disabled={busy} aria-pressed={value === "going"} onClick={() => pick("going")}
          className={cn("btn-pill min-w-0 whitespace-nowrap px-3 disabled:opacity-60",
            value === "not_going" || value === "maybe" ? "btn-pill-outline" : "btn-pill-success")}>
          {value === "going" && <Check className="h-4 w-4" aria-hidden />}{t("rsvpButtons.going")}
        </button>
        <button type="button" disabled={busy} aria-pressed={value === "not_going"} onClick={() => pick("not_going")}
          className={cn("btn-pill min-w-0 whitespace-nowrap px-3 disabled:opacity-60", value === "not_going" ? "btn-pill-danger" : "btn-pill-outline")}>
          {value === "not_going" && <X className="h-4 w-4" aria-hidden />}{t("rsvpButtons.notGoing")}
        </button>
      </div>
      <div className="flex justify-center">
        <button type="button" disabled={busy} aria-pressed={value === "maybe"} onClick={() => pick("maybe")}
          className={cn("touch-target rounded-full px-3 text-xs font-bold transition-colors disabled:opacity-60 focus-visible:outline-none focus-visible:shadow-focus",
            value === "maybe" ? "bg-warning-soft text-warning" : "text-text-muted hover:text-text")}>
          {t("rsvpButtons.maybe")}
        </button>
      </div>
      {!label && statusText && <p className="sr-only" aria-live="polite">{statusText}</p>}
      {err && <p role="alert" className="text-xs text-danger">{err}</p>}
    </div>
  );
}

/**
 * EventRow with a red "Reply" pill on the right that opens the RSVP pills
 * below the row (Games card). `summary` stays visible when closed.
 */
export function EventReplyRow({ badge, title, meta, href, summary, children, open: initiallyOpen = false }: {
  badge?: React.ReactNode; title: React.ReactNode; meta?: React.ReactNode; href?: string;
  summary?: React.ReactNode; children: React.ReactNode; open?: boolean;
}) {
  const t = useT();
  const [open, setOpen] = React.useState(initiallyOpen);
  const id = React.useId();
  return (
    <EventRow badge={badge} title={title} meta={meta} href={href}
      action={
        <button type="button" aria-expanded={open} aria-controls={id} onClick={() => setOpen((o) => !o)}
          className={cn("btn-pill btn-pill-sm", open ? "btn-pill-outline" : "btn-pill-brand")}>
          {open ? t("common.close") : t("athletic.reply")}
        </button>
      }>
      {summary}
      <div id={id} hidden={!open} className="space-y-4 pt-1">{children}</div>
    </EventRow>
  );
}
