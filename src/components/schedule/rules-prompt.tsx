"use client";

import { AlertTriangle } from "lucide-react";
import { Button } from "@/components/ui";
import { useFormat, useT } from "@/lib/i18n/client";
import type { RulesSkippedResult } from "@/lib/sportsops/actions";
import { reasonText } from "@/lib/sportsops/rules-override";

export type RulesChoice = "override" | "skip";

/**
 * Dates of a new training series that fall in a club break or outside the
 * season's training dates. Coaches and admins choose: book them anyway
 * (rules override) or skip them (only when other dates remain).
 */
export function RulesPrompt({ prompt, busy, onChoose }: {
  prompt: RulesSkippedResult; busy?: boolean; onChoose: (c: RulesChoice) => void;
}) {
  const t = useT();
  const f = useFormat();
  const tt = (k: string, v?: Record<string, string | number>) => t.dynamic(k, v);
  const fmt = { date: (d: string) => f.date(d), dateRange: (a: string, b: string) => f.dateRange(a, b) };
  const shown = prompt.skipped.slice(0, 8);
  const more = prompt.skipped.length - shown.length;
  return (
    <div role="alert" data-testid="rules-prompt" className="space-y-2 rounded border border-warning/40 bg-warning-soft p-3 text-xs text-text">
      <p className="flex items-center gap-1 font-medium"><AlertTriangle className="h-3.5 w-3.5 text-warning" aria-hidden />
        {t("weeklySchedule.rules.title", { count: prompt.skipped.length })}</p>
      <ul className="space-y-0.5">
        {shown.map((s) => (
          <li key={`${s.date}-${s.reason}`}>{f.date(s.date, { weekday: true })} · {reasonText(tt, fmt, s, prompt.window)}</li>
        ))}
        {more > 0 && <li>{t("weeklySchedule.rules.more", { count: more })}</li>}
      </ul>
      <p className="text-text-muted">{t("weeklySchedule.rules.hint")}</p>
      <p className="text-text-muted">{t("weeklySchedule.rules.remaining", { count: prompt.remaining })}</p>
      <div className="flex flex-wrap gap-2 pt-1">
        <Button type="button" onClick={() => onChoose("override")} disabled={busy} loading={busy}>{t("weeklySchedule.rules.createAnyway")}</Button>
        {prompt.remaining > 0 && (
          <Button type="button" variant="secondary" onClick={() => onChoose("skip")} disabled={busy}>
            {t("weeklySchedule.rules.skipThese", { count: prompt.skipped.length })}</Button>
        )}
      </div>
    </div>
  );
}
