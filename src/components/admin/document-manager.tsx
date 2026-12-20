"use client";
import * as React from "react";
import { useRouter } from "next/navigation";
import { Upload, Download, Trash2, FileText, Pencil } from "lucide-react";
import { Card, CardHeader, CardTitle, CardBody, Button, Input, Label, Badge } from "@/components/ui";
import { uploadDocument, deleteDocument, getDocumentUrl } from "@/lib/actions/documents";
import type { AdminDoc, Opt } from "@/lib/data/documents";
import { useFormat, useT } from "@/lib/i18n/client";
import { DocumentEditPanel } from "./document-edit-panel";

const SCOPES = [
  { v: "global", label: "adminDocuments.scopeGlobal" },
  { v: "program", label: "adminDocuments.scopeProgram" },
  { v: "family", label: "adminDocuments.scopeFamily" },
  { v: "athlete", label: "adminDocuments.scopeAthlete" },
] as const;
const KINDS = ["other", "consent_pdf", "medical", "insurance", "photo"] as const;
const SCOPE_TONE: Record<string, "neutral" | "success" | "warning" | "maroon"> = { global: "success", program: "warning", family: "neutral", athlete: "maroon" };

export function DocumentManager({ docs, targets }: { docs: AdminDoc[]; targets: { programs: Opt[]; families: Opt[]; athletes: Opt[] } }) {
  const f = useFormat();
  const t = useT();
  const router = useRouter();
  const [editing, setEditing] = React.useState<string | null>(null);
  const [expiresAt, setExpiresAt] = React.useState("");
  const today = new Date().toISOString().slice(0, 10);
  const [scope, setScope] = React.useState<string>("global");
  const [targetId, setTargetId] = React.useState("");
  const [kind, setKind] = React.useState<string>("other");
  const [title, setTitle] = React.useState("");
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const fileRef = React.useRef<HTMLInputElement>(null);

  const targetOpts = scope === "program" ? targets.programs.filter((p) => !p.archived) : scope === "family" ? targets.families : scope === "athlete" ? targets.athletes : [];

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    const file = fileRef.current?.files?.[0];
    if (!file) { setMsg({ ok: false, text: t("adminDocuments.chooseFile") }); return; }
    if (scope !== "global" && !targetId) { setMsg({ ok: false, text: t("adminDocuments.selectTarget") }); return; }
    setBusy(true); setMsg(null);
    const fd = new FormData();
    fd.append("file", file); fd.append("scope", scope); fd.append("targetId", targetId); fd.append("kind", kind); fd.append("title", title); fd.append("expiresAt", expiresAt);
    const res = await uploadDocument(fd);
    setBusy(false);
    if (res.ok) { setMsg({ ok: true, text: t("adminDocuments.uploaded") }); setTitle(""); setTargetId(""); setExpiresAt(""); if (fileRef.current) fileRef.current.value = ""; router.refresh(); }
    else setMsg({ ok: false, text: res.error });
  }
  async function download(id: string) {
    const res = await getDocumentUrl(id);
    if (res.ok && res.data) window.open(res.data.url, "_blank");
    else setMsg({ ok: false, text: res.ok ? t("adminDocuments.noLink") : res.error });
  }
  async function remove(id: string) {
    if (!confirm(t("editPeople.documents.confirmDelete"))) return;
    const res = await deleteDocument(id);
    if (!res.ok) setMsg({ ok: false, text: res.error });
    router.refresh();
  }

  const sel = "mt-1 w-full rounded border border-line bg-surface-input px-3 py-2 text-sm text-ink";
  return (
    <div className="space-y-6">
      <Card>
        <CardHeader><CardTitle className="flex items-center gap-2"><Upload className="h-4 w-4 text-maroon" /> {t("adminDocuments.upload")}</CardTitle></CardHeader>
        <CardBody>
          <form onSubmit={submit} className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div><Label htmlFor="doc-scope">{t("editPeople.documents.scope")}</Label><select id="doc-scope" className={sel} value={scope} onChange={(e) => { setScope(e.target.value); setTargetId(""); }}>{SCOPES.map((s) => <option key={s.v} value={s.v}>{t(s.label)}</option>)}</select></div>
            <div><Label htmlFor="doc-target">{t("editPeople.documents.target")}</Label><select id="doc-target" className={sel} value={targetId} onChange={(e) => setTargetId(e.target.value)} disabled={scope === "global"}><option value="">{scope === "global" ? t("adminDocuments.allMembers") : t("adminDocuments.select")}</option>{targetOpts.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}</select></div>
            <div><Label htmlFor="doc-kind">{t("editPeople.documents.kind")}</Label><select id="doc-kind" className={sel} value={kind} onChange={(e) => setKind(e.target.value)}>{KINDS.map((k) => <option key={k} value={k}>{t(`editPeople.documentKind.${k}`)}</option>)}</select></div>
            <div><Label htmlFor="t">{t("adminDocuments.titleOptional")}</Label><Input id="t" value={title} onChange={(e) => setTitle(e.target.value)} placeholder={t("adminDocuments.titlePlaceholder")} /></div>
            <div><Label htmlFor="exp">{t("editPeople.documents.expiresAt")} ({t("editPeople.optional")})</Label><Input id="exp" type="date" value={expiresAt} onChange={(e) => setExpiresAt(e.target.value)} /></div>
            <div className="sm:col-span-2"><Label htmlFor="doc-file">{t("adminDocuments.file")}</Label><input id="doc-file" ref={fileRef} type="file" className={sel} /></div>
            <div className="flex items-center gap-3 sm:col-span-2">
              <Button type="submit" disabled={busy}>{busy ? t("adminDocuments.uploading") : t("adminDocuments.uploadButton")}</Button>
              {msg && <span className={msg.ok ? "text-sm text-success" : "text-sm text-danger"}>{msg.text}</span>}
            </div>
          </form>
        </CardBody>
      </Card>

      <Card>
        <CardHeader><CardTitle>{t("adminDocuments.all", { count: docs.length })}</CardTitle></CardHeader>
        <CardBody className="p-0">
          {docs.length === 0 ? (
            <div className="p-5 text-sm text-ink-3">{t("adminDocuments.empty")}</div>
          ) : (
            <ul>
              {docs.map((d) => (
                <li key={d.id} className="border-b border-line-soft last:border-0">
                 <div className="flex items-center justify-between gap-3 px-5 py-3">
                  <div className="flex min-w-0 items-center gap-3">
                    <FileText className="h-4 w-4 shrink-0 text-ink-3" />
                    <div className="min-w-0">
                      <div className="truncate text-sm text-ink">{d.title || d.fileName || t("adminDocuments.fallbackName")}</div>
                      <div className="truncate text-xs text-ink-3">{d.targetName} · {f.date(d.createdAt)}{d.sizeBytes ? ` · ${(d.sizeBytes / 1024).toFixed(0)} KB` : ""}{d.expiresAt ? ` · ${t("editPeople.documents.expires", { date: f.date(d.expiresAt) })}` : ""}</div>
                    </div>
                  </div>
                  <div className="flex shrink-0 items-center gap-2">
                    {d.expiresAt && d.expiresAt < today && <Badge tone="danger">{t("editPeople.documents.expired")}</Badge>}
                    <Badge tone={SCOPE_TONE[d.scope] ?? "neutral"}>{t(`editPeople.documentScope.${d.scope}`)}</Badge>
                    <Button size="sm" variant="ghost" onClick={() => setEditing(editing === d.id ? null : d.id)} aria-expanded={editing === d.id} aria-label={t("editPeople.documents.edit")}><Pencil className="h-4 w-4" /></Button>
                    <Button size="sm" variant="ghost" onClick={() => download(d.id)} aria-label={t("adminDocuments.download")}><Download className="h-4 w-4" /></Button>
                    <Button size="sm" variant="ghost" onClick={() => remove(d.id)} aria-label={t("editPeople.documents.delete")}><Trash2 className="h-4 w-4 text-danger" /></Button>
                  </div>
                 </div>
                 {editing === d.id && <DocumentEditPanel doc={d} targets={targets} onClose={() => setEditing(null)} />}
                </li>
              ))}
            </ul>
          )}
        </CardBody>
      </Card>
    </div>
  );
}
