"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Copy } from "lucide-react";
import { Button } from "@/components/ui";
import { Select } from "@/components/teams/fields";
import { useT } from "@/lib/i18n/client";
import { copyLessonPlan } from "@/lib/actions/lesson-plans";

/** "Use this plan for later trainings too" (rest of the weekly series or the team's next 8 weeks). */
export function LessonPlanCopy({ eventId, hasSeries }: { eventId: string; hasSeries: boolean }) {
  const t = useT();
  const router = useRouter();
  const [scope, setScope] = React.useState<"series" | "team">(hasSeries ? "series" : "team");
  const [overwrite, setOverwrite] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function run() {
    setBusy(true);
    setMsg(null);
    const res = await copyLessonPlan({ eventId, scope, overwrite });
    setBusy(false);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error });
    if (res.ok) router.refresh();
  }

  return (
    <div className="space-y-2 rounded-md border border-border p-3">
      <p className="flex items-center gap-1.5 text-sm font-medium text-text"><Copy className="h-4 w-4" aria-hidden /> {t("lessonPlanCopy.title")}</p>
      <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
        <label className="sr-only" htmlFor="lp-copy-scope">{t("lessonPlanCopy.title")}</label>
        <Select id="lp-copy-scope" value={scope} onChange={(e) => setScope(e.target.value as "series" | "team")} disabled={busy} className="sm:w-72">
          {hasSeries && <option value="series">{t("lessonPlanCopy.scopeSeries")}</option>}
          <option value="team">{t("lessonPlanCopy.scopeTeam")}</option>
        </Select>
        <Button size="md" variant="secondary" onClick={run} loading={busy} disabled={busy}>{t("lessonPlanCopy.copy")}</Button>
      </div>
      <label className="flex items-center gap-2 text-xs text-text-muted">
        <input type="checkbox" checked={overwrite} onChange={(e) => setOverwrite(e.target.checked)} disabled={busy} />
        {t("lessonPlanCopy.overwrite")}
      </label>
      {msg && <p role={msg.ok ? "status" : "alert"} className={`text-xs ${msg.ok ? "text-success" : "text-danger"}`}>{msg.text}</p>}
    </div>
  );
}
