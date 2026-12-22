"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Button } from "@/components/ui";
import type { ActionResult } from "@/lib/platform/actions";
import { draftDemoAccess, eraseLead, setLeadStatus, setPublicSignup } from "@/lib/platform/lead-actions";
import { DRAFT_LOCALES, type DraftLocale } from "@/lib/platform/demo-access";
import { LEAD_STATUSES, type LeadStatus } from "@/lib/platform/leads-types";

function useAction() {
  const router = useRouter();
  const [pending, start] = React.useTransition();
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const run = (fn: () => Promise<ActionResult>) =>
    start(async () => {
      const r = await fn();
      setMsg(r.ok ? { ok: true, text: r.message ?? "Saved" } : { ok: false, text: r.error });
      if (r.ok) router.refresh();
    });
  const Note = () => (msg ? <span className={msg.ok ? "text-xs text-success" : "text-xs text-danger"}>{msg.text}</span> : null);
  return { pending, run, Note };
}

export function LeadStatusSelect({ leadId, status }: { leadId: string; status: string }) {
  const { pending, run, Note } = useAction();
  const options: string[] = LEAD_STATUSES.includes(status as LeadStatus) ? [...LEAD_STATUSES] : [status, ...LEAD_STATUSES];
  return (
    <div className="flex flex-col gap-1">
      <select
        aria-label="Status"
        defaultValue={status}
        disabled={pending}
        onChange={(e) => {
          const next = e.target.value as LeadStatus;
          if (LEAD_STATUSES.includes(next)) run(() => setLeadStatus(leadId, next));
        }}
        className="h-9 rounded border border-line bg-surface-input px-2 text-sm text-ink"
      >
        {options.map((s) => (
          <option key={s} value={s} disabled={!LEAD_STATUSES.includes(s as LeadStatus)}>
            {s}
          </option>
        ))}
      </select>
      <Note />
    </div>
  );
}

export function LeadEraseButtons({ leadId, anonymised }: { leadId: string; anonymised: boolean }) {
  const { pending, run, Note } = useAction();
  return (
    <div className="flex flex-col items-start gap-1">
      <div className="flex flex-wrap gap-2">
        {!anonymised && (
          <Button
            type="button"
            variant="secondary"
            size="sm"
            disabled={pending}
            onClick={() => {
              if (window.confirm("Anonymise this lead? Name, email, phone and message are erased for good.")) {
                run(() => eraseLead(leadId, "anonymise"));
              }
            }}
          >
            Anonymise
          </Button>
        )}
        <Button
          type="button"
          variant="danger"
          size="sm"
          disabled={pending}
          onClick={() => {
            if (window.confirm("Delete this lead permanently?")) run(() => eraseLead(leadId, "delete"));
          }}
        >
          Delete
        </Button>
      </div>
      <Note />
    </div>
  );
}

export function SignupSwitch({ enabled }: { enabled: boolean }) {
  const { pending, run, Note } = useAction();
  const next = !enabled;
  const prompt = next
    ? "Open public club signup? Anyone will be able to create a club (provision_tenant). Only do this once contracts, legal texts and SaaS billing are ready."
    : "Close public club signup? /signup will show the demo request form again.";
  return (
    <div className="flex flex-col items-start gap-2">
      <Button
        type="button"
        variant={next ? "primary" : "secondary"}
        size="sm"
        disabled={pending}
        onClick={() => {
          if (window.confirm(prompt)) run(() => setPublicSignup(next));
        }}
      >
        {pending ? "Working…" : next ? "Open public signup" : "Close public signup"}
      </Button>
      <Note />
    </div>
  );
}

export type DemoAccessLabels = { open: string; language: string; draft: string; copy: string; copied: string; note: string; subject: string };

/**
 * "Send demo access": drafts the e-mail text (server action, nothing is sent)
 * for the operator to copy into their own mail client.
 */
export function DemoAccessDraft({ leadId, defaultLocale, labels }: { leadId: string; defaultLocale: DraftLocale; labels: DemoAccessLabels }) {
  const [open, setOpen] = React.useState(false);
  const [locale, setLocale] = React.useState<DraftLocale>(defaultLocale);
  const [pending, start] = React.useTransition();
  const [draft, setDraft] = React.useState<{ subject: string; body: string } | null>(null);
  const [error, setError] = React.useState<string | null>(null);
  const [copied, setCopied] = React.useState(false);
  const load = (l: DraftLocale) =>
    start(async () => {
      const r = await draftDemoAccess(leadId, l);
      if (r.ok) { setDraft({ subject: r.subject, body: r.body }); setError(null); } else { setDraft(null); setError(r.error); }
      setCopied(false);
    });
  if (!open) {
    return (
      <Button size="sm" variant="secondary" onClick={() => { setOpen(true); load(locale); }}>
        {labels.open}
      </Button>
    );
  }
  return (
    <div className="w-80 space-y-2">
      <label className="flex items-center gap-2 text-xs text-ink-3">
        {labels.language}
        <select
          value={locale}
          disabled={pending}
          onChange={(e) => { const l = e.target.value as DraftLocale; setLocale(l); load(l); }}
          className="h-8 rounded border border-line bg-surface-input px-2 text-sm text-ink"
        >
          {DRAFT_LOCALES.map((l) => <option key={l} value={l}>{l.toUpperCase()}</option>)}
        </select>
      </label>
      {error && <p className="text-xs text-danger">{error}</p>}
      {draft && (
        <>
          <div className="text-xs text-ink-3">{labels.subject}: <span className="text-ink">{draft.subject}</span></div>
          <textarea aria-label={labels.draft} readOnly value={draft.body} rows={10} className="w-full rounded border border-line bg-surface-input p-2 text-xs text-ink" />
          <div className="flex items-center gap-2">
            <Button
              size="sm"
              variant="secondary"
              onClick={() => void navigator.clipboard?.writeText(`${draft.subject}\n\n${draft.body}`).then(() => setCopied(true))}
            >
              {copied ? labels.copied : labels.copy}
            </Button>
          </div>
        </>
      )}
      <p className="text-[11px] text-ink-3">{labels.note}</p>
    </div>
  );
}
