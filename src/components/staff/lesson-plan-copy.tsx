"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { BookmarkPlus, Copy, LayoutTemplate } from "lucide-react";
import { Button, Input } from "@/components/ui";
import { Select } from "@/components/teams/fields";
import { useFormat, useT } from "@/lib/i18n/client";
import { applyLessonPlanTemplate, copyLessonPlan, deleteLessonPlanTemplate, saveLessonPlanTemplate } from "@/lib/actions/lesson-plans";

type Target = { id: string; label: string; startsAt: string; teamName: string };
type Scope = "series" | "team" | "event";

/** Copy this plan: rest of the weekly series, the team's next 8 weeks, or one chosen session (another date or team). */
export function LessonPlanCopy({ eventId, hasSeries, targets = [] }: { eventId: string; hasSeries: boolean; targets?: Target[] }) {
  const t = useT();
  const f = useFormat();
  const router = useRouter();
  const [scope, setScope] = React.useState<Scope>(hasSeries ? "series" : "team");
  const [target, setTarget] = React.useState("");
  const [overwrite, setOverwrite] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function run() {
    setBusy(true);
    setMsg(null);
    const res = await copyLessonPlan({ eventId, scope, overwrite, targetEventId: scope === "event" ? target : undefined });
    setBusy(false);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error });
    if (res.ok) router.refresh();
  }

  return (
    <div className="space-y-2 rounded-md border border-border p-3">
      <p className="flex items-center gap-1.5 text-sm font-medium text-text"><Copy className="h-4 w-4" aria-hidden /> {t("lessonPlanCopy.title")}</p>
      <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
        <label className="sr-only" htmlFor="lp-copy-scope">{t("lessonPlanCopy.title")}</label>
        <Select id="lp-copy-scope" value={scope} onChange={(e) => setScope(e.target.value as Scope)} disabled={busy} className="sm:w-72">
          {hasSeries && <option value="series">{t("lessonPlanCopy.scopeSeries")}</option>}
          <option value="team">{t("lessonPlanCopy.scopeTeam")}</option>
          {targets.length > 0 && <option value="event">{t("lessonPlanCopy.scopeEvent")}</option>}
        </Select>
        {scope === "event" && (
          <>
            <label className="sr-only" htmlFor="lp-copy-target">{t("lessonPlanCopy.scopeEvent")}</label>
            <Select id="lp-copy-target" value={target} onChange={(e) => setTarget(e.target.value)} disabled={busy} className="sm:w-80">
              <option value="">{t("lessonPlanCopy.pickSession")}</option>
              {targets.map((x) => <option key={x.id} value={x.id}>{[x.teamName, f.dateTime(x.startsAt), x.label].filter(Boolean).join(" · ")}</option>)}
            </Select>
          </>
        )}
        <Button size="md" variant="secondary" onClick={run} loading={busy} disabled={busy || (scope === "event" && !target)}>{t("lessonPlanCopy.copy")}</Button>
      </div>
      <label className="flex items-center gap-2 text-xs text-text-muted">
        <input type="checkbox" checked={overwrite} onChange={(e) => setOverwrite(e.target.checked)} disabled={busy} />
        {t("lessonPlanCopy.overwrite")}
      </label>
      {msg && <p role={msg.ok ? "status" : "alert"} className={`text-xs ${msg.ok ? "text-success" : "text-danger"}`}>{msg.text}</p>}
    </div>
  );
}

/** Save this plan as a template, or start this session's plan from one. */
export function LessonPlanTemplates({ kind, itemId, hasPlan, templates }: {
  kind: "session" | "event"; itemId: string; hasPlan: boolean; templates: { id: string; name: string; mine: boolean }[];
}) {
  const t = useT();
  const router = useRouter();
  const [name, setName] = React.useState("");
  const [pick, setPick] = React.useState("");
  const [busy, setBusy] = React.useState<string | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const chosen = templates.find((x) => x.id === pick);

  async function wrap(key: string, fn: () => Promise<{ ok: boolean; message?: string; error?: string }>) {
    setBusy(key); setMsg(null);
    const res = await fn();
    setBusy(null);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error ?? "" });
    if (res.ok) router.refresh();
    return res.ok;
  }

  return (
    <div className="space-y-3 rounded-md border border-border p-3">
      <p className="flex items-center gap-1.5 text-sm font-medium text-text"><LayoutTemplate className="h-4 w-4" aria-hidden /> {t("lessonPlanCopy.templates.title")}</p>
      {templates.length > 0 && (
        <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
          <label className="sr-only" htmlFor="lp-tpl">{t("lessonPlanCopy.templates.pick")}</label>
          <Select id="lp-tpl" value={pick} onChange={(e) => setPick(e.target.value)} disabled={!!busy} className="sm:w-72">
            <option value="">{t("lessonPlanCopy.templates.pick")}</option>
            {templates.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
          </Select>
          <Button size="md" variant="secondary" disabled={!pick || !!busy} loading={busy === "apply"}
            onClick={() => {
              if (hasPlan && !window.confirm(t("lessonPlanCopy.templates.replaceConfirm"))) return;
              void wrap("apply", () => applyLessonPlanTemplate({ kind, itemId, templateId: pick, overwrite: hasPlan }));
            }}>{t("lessonPlanCopy.templates.use")}</Button>
          {chosen?.mine && (
            <Button size="md" variant="ghost" disabled={!!busy} loading={busy === "delete"}
              onClick={() => { if (window.confirm(t("lessonPlanCopy.templates.deleteConfirm"))) void wrap("delete", async () => { const r = await deleteLessonPlanTemplate(pick); if (r.ok) setPick(""); return r; }); }}>
              {t("lessonPlanCopy.templates.delete")}
            </Button>
          )}
        </div>
      )}
      {hasPlan && (
        <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
          <label className="sr-only" htmlFor="lp-tpl-name">{t("lessonPlanCopy.templates.name")}</label>
          <Input id="lp-tpl-name" maxLength={120} value={name} placeholder={t("lessonPlanCopy.templates.name")} onChange={(e) => setName(e.target.value)} disabled={!!busy} className="sm:w-72" />
          <Button size="md" variant="secondary" disabled={!name.trim() || !!busy} loading={busy === "save"}
            onClick={() => void wrap("save", async () => { const r = await saveLessonPlanTemplate({ kind, itemId, name }); if (r.ok) setName(""); return r; })}>
            <BookmarkPlus className="h-4 w-4" aria-hidden /> {t("lessonPlanCopy.templates.save")}
          </Button>
        </div>
      )}
      {!hasPlan && templates.length === 0 && <p className="text-xs text-text-muted">{t("lessonPlanCopy.templates.none")}</p>}
      {msg && <p role={msg.ok ? "status" : "alert"} className={`text-xs ${msg.ok ? "text-success" : "text-danger"}`}>{msg.text}</p>}
    </div>
  );
}
