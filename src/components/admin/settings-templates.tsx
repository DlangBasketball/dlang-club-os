"use client";
import * as React from "react";
import { useRouter } from "next/navigation";
import { Card, CardHeader, CardTitle, CardBody, Button, Input, Label } from "@/components/ui";
import { updateNotificationTemplate } from "@/lib/actions/settings";
import { useT } from "@/lib/i18n/client";

const TYPES = [
  "registration_confirmation", "invoice_sent", "payment_received", "payment_overdue",
  "booking_confirmation", "booking_cancellation", "attendance_submitted", "document_uploaded", "consent_required", "announcement",
];
const VARS = ["parent_name", "athlete_name", "invoice_number", "amount_due", "due_date", "payment_link", "service_name", "coach_name"];

export function TemplateEditor({ overrides }: { overrides: Record<string, { subject?: string; body?: string }> }) {
  const router = useRouter();
  const tr = useT();
  const id = React.useId();
  const [type, setType] = React.useState(TYPES[0]);
  const [subject, setSubject] = React.useState(overrides[TYPES[0]]?.subject ?? "");
  const [body, setBody] = React.useState(overrides[TYPES[0]]?.body ?? "");
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  function pick(t: string) { setType(t); setSubject(overrides[t]?.subject ?? ""); setBody(overrides[t]?.body ?? ""); setMsg(null); }
  async function save() {
    setBusy(true); setMsg(null);
    const res = await updateNotificationTemplate(type, subject, body);
    setBusy(false); setMsg({ ok: res.ok, text: res.ok ? tr("settingsTemplates.saved") : res.error ?? tr("settingsForms.failed") });
    if (res.ok) router.refresh();
  }
  const sel = "mt-1 w-full rounded border border-line bg-surface-input px-3 py-2 text-sm text-ink";
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{tr("settingsTemplates.title")}</CardTitle></CardHeader>
      <CardBody className="space-y-4">
        <p className="text-sm text-ink-3">{tr("settingsTemplates.hint")}</p>
        <div><Label htmlFor={`${id}-type`}>{tr("settingsTemplates.type")}</Label><select id={`${id}-type`} className={sel} value={type} onChange={(e) => pick(e.target.value)}>{TYPES.map((t) => <option key={t} value={t}>{t}{overrides[t] ? tr("settingsTemplates.customised") : ""}</option>)}</select></div>
        <div><Label htmlFor={`${id}-subject`}>{tr("settingsTemplates.subject")}</Label><Input id={`${id}-subject`} value={subject} onChange={(e) => setSubject(e.target.value)} placeholder={tr("settingsTemplates.usesDefault")} /></div>
        <div><Label htmlFor={`${id}-body`}>{tr("settingsTemplates.body")}</Label><textarea id={`${id}-body`} rows={6} value={body} onChange={(e) => setBody(e.target.value)} className={sel} placeholder={tr("settingsTemplates.usesDefault")} /></div>
        <div className="flex flex-wrap gap-1.5">{VARS.map((v) => (
          <button key={v} type="button" aria-label={tr("settingsTemplates.insertVar", { name: v })} onClick={() => setBody((b) => `${b}{{${v}}}`)} className="rounded bg-surface-elevated px-2 py-1 font-mono text-xs text-ink-3 hover:text-ink">{`{{${v}}}`}</button>
        ))}</div>
        <div className="flex items-center gap-3"><Button onClick={save} disabled={busy}>{busy ? tr("settingsForms.saving") : tr("settingsTemplates.save")}</Button>{msg && <span className={msg.ok ? "text-sm text-success" : "text-sm text-danger"}>{msg.text}</span>}</div>
      </CardBody>
    </Card>
  );
}
