"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { useT } from "@/lib/i18n/client";
import { setCoachClubVisibility } from "@/lib/actions/coaches";

/** Admin: let a coach see every club team's schedule (head coaches always can). */
export function CoachClubViewSwitch({ coachId, on, isHead }: { coachId: string; on: boolean; isHead: boolean }) {
  const t = useT();
  const router = useRouter();
  const [value, setValue] = React.useState(on);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  async function change(next: boolean) {
    setBusy(true);
    setMsg(null);
    setValue(next);
    const res = await setCoachClubVisibility(coachId, next).catch(() => null);
    setBusy(false);
    if (res?.ok) {
      setMsg({ ok: true, text: res.message ?? "" });
      router.refresh();
    } else {
      setValue(!next);
      setMsg({ ok: false, text: res && !res.ok ? res.error : t("coaches.clubView.failed") });
    }
  }

  return (
    <div className="space-y-2 text-sm">
      <label className="flex items-start gap-3">
        <input type="checkbox" className="mt-0.5 h-5 w-5 accent-[var(--red-primary)]" checked={isHead || value}
          disabled={busy || isHead} onChange={(e) => change(e.target.checked)} />
        <span>
          <span className="block text-ink">{t("coaches.clubView.label")}</span>
          <span className="block text-ink-3">{isHead ? t("coaches.clubView.headAlways") : t("coaches.clubView.hint")}</span>
        </span>
      </label>
      {msg && <p role={msg.ok ? "status" : "alert"} className={msg.ok ? "text-success" : "text-danger"}>{msg.text}</p>}
    </div>
  );
}
