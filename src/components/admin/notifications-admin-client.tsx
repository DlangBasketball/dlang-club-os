"use client";
import * as React from "react";
import { useRouter } from "next/navigation";
import { Send, Megaphone, RefreshCw, AlertTriangle } from "lucide-react";
import { Card, CardHeader, CardTitle, CardBody, Button, Input, Label, Badge } from "@/components/ui";
import { sendOverdueReminders, broadcastAnnouncement, retryFailedEmail, retryAllFailed } from "@/lib/actions/notifications-admin";
import type { EmailLog } from "@/lib/data/notifications-admin";
import { useFormat, useT } from "@/lib/i18n/client";

function emailTone(status: string): "success" | "warning" | "danger" | "neutral" {
  if (status === "sent" || status === "delivered") return "success";
  if (status === "failed" || status === "bounced") return "danger";
  if (status === "queued") return "warning";
  return "neutral";
}

export function ReminderPanel({ overdueInvoices, parents }: { overdueInvoices: number; parents: number }) {
  const router = useRouter();
  const t = useT();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<string | null>(null);

  async function run() {
    setBusy(true); setMsg(null);
    const res = await sendOverdueReminders();
    setBusy(false);
    setMsg(res.ok ? t("adminNotifications.reminderResult", { sent: res.sent, inApp: res.inApp, failed: res.failed, targets: res.targets }) : res.error);
    router.refresh();
  }
  return (
    <Card>
      <CardHeader><CardTitle className="flex items-center gap-2"><Send className="h-4 w-4 text-maroon" /> {t("adminNotifications.reminderTitle")}</CardTitle></CardHeader>
      <CardBody className="space-y-3">
        <p className="text-sm text-ink-3">{t("adminNotifications.reminderHint")}</p>
        <div className="flex items-center gap-3">
          <Button onClick={run} disabled={busy || overdueInvoices === 0}>{busy ? t("adminNotifications.sending") : t("adminNotifications.reminderSend", { count: overdueInvoices })}</Button>
          {overdueInvoices === 0 && <span className="text-xs text-success">{t("adminNotifications.noOverdue")}</span>}
        </div>
        {msg && <p className="text-sm text-ink-2">{msg}</p>}
      </CardBody>
    </Card>
  );
}

export function BroadcastForm({ parents }: { parents: number }) {
  const router = useRouter();
  const t = useT();
  const [title, setTitle] = React.useState("");
  const [message, setMessage] = React.useState("");
  const [email, setEmail] = React.useState(true);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<string | null>(null);

  async function send() {
    setBusy(true); setMsg(null);
    const res = await broadcastAnnouncement({ title, message, email });
    setBusy(false);
    if (res.ok) { setMsg(t("adminNotifications.broadcastResult", { inApp: res.inApp }) + (email ? t("adminNotifications.broadcastEmailResult", { sent: res.sent, failed: res.failed }) : "")); setTitle(""); setMessage(""); }
    else setMsg(res.error);
    router.refresh();
  }
  return (
    <Card>
      <CardHeader><CardTitle className="flex items-center gap-2"><Megaphone className="h-4 w-4" /> {t("adminNotifications.broadcastTitle", { count: parents })}</CardTitle></CardHeader>
      <CardBody className="space-y-3">
        <div><Label htmlFor="t">{t("adminNotifications.fieldTitle")}</Label><Input id="t" value={title} onChange={(e) => setTitle(e.target.value)} placeholder={t("adminNotifications.titlePlaceholder")} /></div>
        <div>
          <Label htmlFor="m">{t("adminNotifications.fieldMessage")}</Label>
          <textarea id="m" value={message} onChange={(e) => setMessage(e.target.value)} rows={4}
            className="mt-1 w-full rounded border border-line bg-surface-input px-3 py-2 text-sm text-ink"
            placeholder={t("adminNotifications.messagePlaceholder", { var: "{{parent_name}}" })} />
          <p className="mt-1 text-xs text-ink-4">{t("adminNotifications.variables")} <code className="text-ink-3">{"{{parent_name}}"}</code></p>
        </div>
        <label className="flex items-center gap-2 text-sm text-ink-2">
          <input type="checkbox" checked={email} onChange={(e) => setEmail(e.target.checked)} className="accent-maroon" /> {t("adminNotifications.alsoEmail")}
        </label>
        <div className="flex items-center gap-3">
          <Button onClick={send} disabled={busy || !title.trim() || !message.trim()}>{busy ? t("adminNotifications.sending") : t("adminNotifications.sendBroadcast")}</Button>
          {msg && <span className="text-sm text-ink-2">{msg}</span>}
        </div>
      </CardBody>
    </Card>
  );
}

export function EmailLogTable({ logs, failedCount }: { logs: EmailLog[]; failedCount: number }) {
  const router = useRouter();
  const t = useT();
  const f = useFormat();
  const [busy, setBusy] = React.useState<string | null>(null);

  async function retry(id: string) { setBusy(id); await retryFailedEmail(id); setBusy(null); router.refresh(); }
  async function retryAll() { setBusy("all"); await retryAllFailed(); setBusy(null); router.refresh(); }

  return (
    <Card>
      <CardHeader>
        <div className="flex items-center justify-between">
          <CardTitle>{t("adminNotifications.logTitle")}</CardTitle>
          {failedCount > 0 && <Button size="sm" variant="secondary" onClick={retryAll} disabled={busy !== null}><RefreshCw className="h-4 w-4" /> {busy === "all" ? t("adminNotifications.retrying") : t("adminNotifications.retryAll", { count: failedCount })}</Button>}
        </div>
      </CardHeader>
      <CardBody className="p-0">
        {logs.length === 0 ? (
          <div className="p-5 text-sm text-ink-3">{t("adminNotifications.logEmpty")}</div>
        ) : (
          <ul>
            {logs.map((l) => (
              <li key={l.id} className="flex items-center justify-between gap-3 border-b border-line-soft px-5 py-3 last:border-0">
                <div className="min-w-0">
                  <div className="truncate text-sm text-ink">{l.subject ?? l.template ?? t("adminNotifications.emailFallback")}</div>
                  <div className="truncate text-xs text-ink-3">{l.toEmail} · {f.relative(l.createdAt)}{l.attempts > 1 ? t("adminNotifications.attempts", { count: l.attempts }) : ""}</div>
                  {l.status === "failed" && l.error && <div className="mt-0.5 flex items-center gap-1 text-xs text-danger"><AlertTriangle className="h-3 w-3" />{l.error}</div>}
                </div>
                <div className="flex shrink-0 items-center gap-2">
                  <Badge tone={emailTone(l.status)}>{t.dynamic(`status.${l.status}`, undefined, l.status)}</Badge>
                  {(l.status === "failed" || l.status === "bounced") && (
                    <Button size="sm" variant="ghost" onClick={() => retry(l.id)} disabled={busy !== null}>{busy === l.id ? "…" : t("adminNotifications.retry")}</Button>
                  )}
                </div>
              </li>
            ))}
          </ul>
        )}
      </CardBody>
    </Card>
  );
}
