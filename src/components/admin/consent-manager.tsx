"use client";
import * as React from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { ShieldCheck, Plus, ChevronRight } from "lucide-react";
import { Card, CardHeader, CardTitle, CardBody, Button, Input, Label, Badge } from "@/components/ui";
import { publishConsentVersion, toggleConsentForm } from "@/lib/actions/consents-admin";
import type { ConsentForm } from "@/lib/data/consents-admin";
import { useT } from "@/lib/i18n/client";

export function ConsentManager({ forms }: { forms: ConsentForm[] }) {
  const router = useRouter();
  const t = useT();
  const keys = Array.from(new Set(forms.map((f) => f.key)));
  const [key, setKey] = React.useState("");
  const [title, setTitle] = React.useState("");
  const [body, setBody] = React.useState("");
  const [required, setRequired] = React.useState(true);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const [toggleError, setToggleError] = React.useState<string | null>(null);

  async function publish() {
    setBusy(true); setMsg(null);
    const res = await publishConsentVersion({ key: key.trim(), title, body, required });
    setBusy(false);
    if (res.ok) { setMsg({ ok: true, text: t("adminConsents.published") }); setTitle(""); setBody(""); setKey(""); router.refresh(); }
    else setMsg({ ok: false, text: res.error });
  }
  async function toggle(id: string, field: "is_active" | "is_required", value: boolean) {
    const res = await toggleConsentForm(id, field, value);
    // OPS-27: e.g. media consent cannot be made required; show why instead of silently doing nothing.
    setToggleError(res.ok ? null : res.error);
    router.refresh();
  }

  const sel = "mt-1 w-full rounded border border-line bg-surface-input px-3 py-2 text-sm text-ink";
  return (
    <div className="space-y-6">
      <Card>
        <CardHeader><CardTitle>{t("adminConsents.listTitle")}</CardTitle></CardHeader>
        <CardBody className="p-0">
          {toggleError && <p role="alert" className="px-5 pt-3 text-sm text-danger">{toggleError}</p>}
          <ul>
            {forms.map((f) => (
              <li key={f.id} className="flex items-center justify-between gap-3 border-b border-line-soft px-5 py-3 last:border-0">
                <div className="min-w-0">
                  <div className="flex items-center gap-2 text-sm text-ink"><ShieldCheck className="h-4 w-4 text-success" />{f.title} <span className="text-xs text-ink-4">v{f.version} · {f.key}</span></div>
                  <div className="text-xs text-ink-3">{t("adminConsents.stats", { count: f.acceptedCount, chars: f.bodyLength })}</div>
                </div>
                <div className="flex shrink-0 items-center gap-2">
                  <button type="button" aria-label={t("adminConsents.toggleRequired", { title: f.title })} onClick={() => toggle(f.id, "is_required", !f.isRequired)}><Badge tone={f.isRequired ? "danger" : "neutral"}>{f.isRequired ? t("adminConsents.required") : t("adminConsents.optional")}</Badge></button>
                  <button type="button" aria-label={t("adminConsents.toggleActive", { title: f.title })} onClick={() => toggle(f.id, "is_active", !f.isActive)}><Badge tone={f.isActive ? "success" : "neutral"}>{f.isActive ? t("adminCredits.active") : t("adminCredits.inactive")}</Badge></button>
                  <Link href={`/admin/consents/${f.id}`} aria-label={t("adminConsents.open", { title: f.title })} className="text-ink-3 hover:text-ink"><ChevronRight className="h-4 w-4" /></Link>
                </div>
              </li>
            ))}
          </ul>
        </CardBody>
      </Card>

      <Card>
        <CardHeader><CardTitle className="flex items-center gap-2"><Plus className="h-4 w-4 text-maroon" /> {t("adminConsents.publishTitle")}</CardTitle></CardHeader>
        <CardBody className="space-y-3">
          <p className="text-sm text-ink-3">{t("adminConsents.publishHint")}</p>
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div><Label htmlFor="k">{t("adminConsents.key")}</Label><Input id="k" list="consent-keys" value={key} onChange={(e) => setKey(e.target.value)} placeholder={t("adminConsents.keyPlaceholder")} /><datalist id="consent-keys">{keys.map((k) => <option key={k} value={k} />)}</datalist></div>
            <div><Label htmlFor="ti">{t("adminConsents.formTitle")}</Label><Input id="ti" value={title} onChange={(e) => setTitle(e.target.value)} placeholder={t("adminConsents.titlePlaceholder")} /></div>
          </div>
          <div><Label htmlFor="b">{t("adminConsents.body")}</Label><textarea id="b" rows={5} value={body} onChange={(e) => setBody(e.target.value)} className={sel} placeholder={t("adminConsents.bodyPlaceholder")} /></div>
          <label className="flex items-center gap-2 text-sm text-ink-2"><input type="checkbox" checked={required} onChange={(e) => setRequired(e.target.checked)} className="accent-maroon" /> {t("adminConsents.requiredAtRegistration")}</label>
          <div className="flex items-center gap-3">
            <Button onClick={publish} disabled={busy || !key.trim() || !title.trim() || body.trim().length < 10}>{busy ? t("adminConsents.publishing") : t("adminConsents.publish")}</Button>
            {msg && <span className={msg.ok ? "text-sm text-success" : "text-sm text-danger"}>{msg.text}</span>}
          </div>
        </CardBody>
      </Card>
    </div>
  );
}
