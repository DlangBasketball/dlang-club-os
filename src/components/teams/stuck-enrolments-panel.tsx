"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Hourglass } from "lucide-react";
import { Badge, Button, Card, CardBody, CardHeader, CardTitle } from "@/components/ui";
import { useFormat, useT } from "@/lib/i18n/client";
import { releaseStuckEnrolments } from "@/lib/actions/team-requests";
import type { StuckEnrolment } from "@/lib/data/enrolment-payments";

/**
 * Children signed up for a club team under the old "pay first" rule and still
 * waiting. The admin ticks the ones to place and confirms: they go on the
 * team they chose. No new invoice, nothing charged.
 */
export function StuckEnrolmentsPanel({ items }: { items: StuckEnrolment[] }) {
  const t = useT();
  const f = useFormat();
  const router = useRouter();
  const [picked, setPicked] = React.useState<Set<string>>(new Set());
  const [confirming, setConfirming] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  function toggle(id: string) {
    setPicked((prev) => { const n = new Set(prev); if (n.has(id)) n.delete(id); else n.add(id); return n; });
    setConfirming(false);
  }

  async function release() {
    setBusy(true); setMsg(null);
    const res = await releaseStuckEnrolments(Array.from(picked));
    setBusy(false); setConfirming(false);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error });
    if (res.ok) { setPicked(new Set()); router.refresh(); }
  }

  return (
    <Card className="border-warning/40">
      <CardHeader>
        <CardTitle className="flex items-center gap-2"><Hourglass className="h-4 w-4 text-warning" aria-hidden /> {t("enrolmentPayments.stuck.title")}</CardTitle>
        <Badge tone="warning">{t("enrolmentPayments.stuck.count", { count: items.length })}</Badge>
      </CardHeader>
      <CardBody className="space-y-3">
        <p className="text-sm text-text-muted">{t("enrolmentPayments.stuck.intro")}</p>
        <ul className="divide-y divide-border">
          {items.map((it) => (
            <li key={it.registrationId}>
              <label className="flex cursor-pointer items-start gap-3 py-3">
                <input type="checkbox" className="mt-1 h-4 w-4 accent-[var(--red-primary)]" checked={picked.has(it.registrationId)} onChange={() => toggle(it.registrationId)} />
                <span className="min-w-0 flex-1">
                  <span className="block font-medium text-text">{it.name}{it.familyName ? <span className="ms-1 text-xs text-text-muted">· {it.familyName}</span> : null}</span>
                  <span className="block text-xs text-text-muted">
                    {it.programName} · {it.teamName ? t("enrolmentPayments.stuck.team", { team: it.teamName }) : t("enrolmentPayments.stuck.noTeam")}
                    {" · "}{f.date(it.registeredAt)}
                    {it.amountOpen > 0 ? <> · {t("enrolmentPayments.owed", { amount: f.money(it.amountOpen, it.currency ?? undefined) })}</> : null}
                  </span>
                </span>
              </label>
            </li>
          ))}
        </ul>
        <div className="flex flex-wrap items-center gap-2">
          {!confirming ? (
            <Button size="sm" onClick={() => setConfirming(true)} disabled={picked.size === 0 || busy}>
              {t("enrolmentPayments.stuck.place", { count: picked.size })}
            </Button>
          ) : (
            <>
              <span className="text-sm text-text">{t("enrolmentPayments.stuck.confirm", { count: picked.size })}</span>
              <Button size="sm" onClick={() => void release()} loading={busy} disabled={busy}>{t("enrolmentPayments.stuck.yes")}</Button>
              <Button size="sm" variant="ghost" onClick={() => setConfirming(false)} disabled={busy}>{t("common.cancel")}</Button>
            </>
          )}
        </div>
        {msg && <p role={msg.ok ? "status" : "alert"} className={`text-xs ${msg.ok ? "text-success" : "text-danger"}`}>{msg.text}</p>}
      </CardBody>
    </Card>
  );
}
