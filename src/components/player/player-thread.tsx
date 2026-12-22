"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Flag, Lock, LockOpen, Send } from "lucide-react";
import { Textarea } from "@/components/ui/input";
import { useFormat, useT } from "@/lib/i18n/client";
import type { BlockThreadInput, ReportMessageInput, SendPlayerMessageInput } from "@/lib/player/contract";
import { cn } from "@/lib/utils";
import type { PlayerThread, UiResult } from "./types";
import { safeCall } from "./safe-call";

const MAX_BODY = 4000;

/**
 * A conversation in the player portal (spec S7): messages, a composer when
 * the player may post, "Report" on other people's messages and "Block" on a
 * direct conversation (the coach then cannot write here until an admin
 * reviews). Team channels can only be read / replied to, never blocked.
 * Names only: no e-mail or phone of anyone.
 */
export function PlayerThreadView({
  thread,
  onSend,
  onBlock,
  onReport,
  onOpen,
}: {
  thread: PlayerThread;
  /** Marks the thread read (called once when the thread opens with unread messages). */
  onOpen?: (conversationId: string) => Promise<UiResult>;
  onSend: (input: SendPlayerMessageInput) => Promise<UiResult>;
  onBlock: (input: BlockThreadInput) => Promise<UiResult>;
  onReport: (input: ReportMessageInput) => Promise<UiResult>;
}) {
  const t = useT();
  const f = useFormat();
  const router = useRouter();
  const [body, setBody] = React.useState("");
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const [reporting, setReporting] = React.useState<string | null>(null);
  const [reason, setReason] = React.useState("");
  const endRef = React.useRef<HTMLDivElement>(null);
  const inputId = React.useId();
  const reasonId = React.useId();

  React.useEffect(() => {
    endRef.current?.scrollIntoView({ block: "end" });
  }, [thread.messages.length]);

  const opened = React.useRef(false);
  React.useEffect(() => {
    if (opened.current || !onOpen || thread.unread === 0) return;
    opened.current = true;
    void onOpen(thread.conversationId).catch(() => undefined);
  }, [onOpen, thread.conversationId, thread.unread]);

  async function run(fn: () => Promise<UiResult>, okText?: string) {
    setBusy(true);
    setMsg(null);
    const res = await safeCall(fn);
    setBusy(false);
    if (res.ok) {
      if (okText) setMsg({ ok: true, text: okText });
      router.refresh();
    } else setMsg({ ok: false, text: res.error || t("playerPortal.common.genericError") });
    return res.ok;
  }

  async function send(e: React.FormEvent) {
    e.preventDefault();
    const text = body.trim();
    if (!text) return;
    if (await run(() => onSend({ conversationId: thread.conversationId, body: text }))) setBody("");
  }

  async function report(e: React.FormEvent) {
    e.preventDefault();
    if (!reporting) return;
    const ok = await run(() => onReport({ messageId: reporting, reason: reason.trim() || t("playerPortal.messages.reportDefaultReason") }), t("playerPortal.messages.reported"));
    if (ok) { setReporting(null); setReason(""); }
  }

  const canBlock = thread.kind === "direct";
  const canWrite = thread.canPost && !thread.blocked;

  return (
    <div className="space-y-4">
      <ol className="space-y-3" aria-label={t("playerPortal.messages.conversation")} data-testid="thread-messages">
        {thread.messages.length === 0 && <li className="text-sm text-text-muted">{t("playerPortal.messages.noMessagesYet")}</li>}
        {thread.messages.map((m) => (
          <li key={m.id} className={cn("flex flex-col gap-1", m.mine ? "items-end" : "items-start")}>
            <div className={cn("max-w-[85%] rounded-2xl px-3.5 py-2.5 text-[15px] leading-snug",
              m.mine ? "rounded-br-md bg-brand-primary text-on-brand" : "rounded-bl-md border border-border-soft bg-surface-elevated text-text")}>
              {!m.mine && (
                <p className="mb-0.5 text-xs font-bold opacity-80">
                  {m.senderName ?? t("playerPortal.messages.someone")}
                  {m.side === "family" && <span className="font-normal"> · {t("playerPortal.messages.sideFamily")}</span>}
                  {m.side === "staff" && <span className="font-normal"> · {t("playerPortal.messages.sideStaff")}</span>}
                </p>
              )}
              {m.hidden ? <p className="italic opacity-70">{t("playerPortal.messages.hidden")}</p> : <p className="whitespace-pre-wrap break-words">{m.body}</p>}
            </div>
            <div className="flex items-center gap-2 px-1 text-[11px] text-text-muted">
              <time dateTime={m.createdAt}>{f.dateTime(m.createdAt, "short")}</time>
              {!m.mine && !m.hidden && (
                <button type="button" onClick={() => { setReporting(m.id); setMsg(null); }}
                  className="touch-target inline-flex items-center gap-1 rounded px-1 hover:text-danger focus-visible:outline-none focus-visible:shadow-focus"
                  aria-label={t("playerPortal.messages.reportFrom", { name: m.senderName ?? t("playerPortal.messages.someone") })}>
                  <Flag className="h-3 w-3" aria-hidden />{t("playerPortal.messages.report")}
                </button>
              )}
            </div>
          </li>
        ))}
      </ol>
      <div ref={endRef} />

      {reporting && (
        <form onSubmit={report} className="space-y-2 rounded-xl border border-danger/30 bg-danger-soft p-3" data-testid="report-form">
          <label htmlFor={reasonId} className="text-sm font-bold text-text">{t("playerPortal.messages.reportTitle")}</label>
          <p className="text-xs text-text-secondary">{t("playerPortal.messages.reportHint")}</p>
          <Textarea id={reasonId} value={reason} onChange={(e) => setReason(e.target.value)} maxLength={1000} rows={2} />
          <div className="flex gap-2">
            <button type="submit" disabled={busy} className="btn-pill btn-pill-sm btn-pill-danger disabled:opacity-60">{t("playerPortal.messages.reportSend")}</button>
            <button type="button" onClick={() => setReporting(null)} className="btn-pill btn-pill-sm btn-pill-outline">{t("common.cancel")}</button>
          </div>
        </form>
      )}

      {thread.blocked ? (
        <p role="note" className="flex items-start gap-2 rounded-xl border border-border-soft bg-surface-elevated px-3 py-2.5 text-sm text-text-secondary">
          <Lock className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />{t("playerPortal.messages.blockedNote")}
        </p>
      ) : canWrite ? (
        <form onSubmit={send} className="space-y-2" data-testid="composer">
          <label htmlFor={inputId} className="sr-only">{t("playerPortal.messages.write")}</label>
          <Textarea id={inputId} value={body} onChange={(e) => setBody(e.target.value)} maxLength={MAX_BODY} rows={3}
            placeholder={t("playerPortal.messages.write")} />
          <button type="submit" disabled={busy || !body.trim()} className="btn-pill btn-pill-brand w-full disabled:opacity-60">
            <Send className="h-4 w-4" aria-hidden />{t("playerPortal.messages.send")}
          </button>
        </form>
      ) : (
        <p className="text-sm text-text-muted">{t("playerPortal.messages.readOnly")}</p>
      )}

      {canBlock && (
        <div className="border-t border-border-soft pt-3">
          <button type="button" disabled={busy}
            onClick={() => run(() => onBlock({ conversationId: thread.conversationId, blocked: !thread.blocked }),
              thread.blocked ? t("playerPortal.messages.unblocked") : t("playerPortal.messages.blocked"))}
            className="btn-pill btn-pill-sm btn-pill-outline disabled:opacity-60" data-testid="block-toggle">
            {thread.blocked ? <LockOpen className="h-4 w-4" aria-hidden /> : <Lock className="h-4 w-4" aria-hidden />}
            {thread.blocked ? t("playerPortal.messages.unblock") : t("playerPortal.messages.block")}
          </button>
          {!thread.blocked && <p className="mt-1.5 text-xs text-text-muted">{t("playerPortal.messages.blockHint")}</p>}
        </div>
      )}

      <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} className={msg ? (msg.ok ? "text-sm text-success" : "text-sm text-danger") : "sr-only"}>
        {msg?.text ?? ""}
      </p>
    </div>
  );
}
