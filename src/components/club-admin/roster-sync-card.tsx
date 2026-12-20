"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Link2, RefreshCw } from "lucide-react";
import { Badge, Button, Card, CardBody, CardHeader, CardTitle } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { syncTeamRosterMemberships, type RosterSyncItem } from "@/lib/actions/club-admin-membership";

const TONE: Record<RosterSyncItem["action"], "success" | "warning" | "neutral" | "danger" | "info"> = {
  create: "warning", created: "success", already_member: "success", no_fee_set: "neutral", no_season: "neutral",
  no_family: "danger", season_over: "neutral", not_found: "danger", failed: "danger",
};

/**
 * Admin: every player on a team becomes a club member for the team's season
 * (fee from the team). Check first (nothing changes), then link.
 */
export function RosterSyncCard({ seasonId, currency, locale }: { seasonId: string | null; currency: string; locale: string }) {
  const t = useT();
  const router = useRouter();
  const [items, setItems] = React.useState<RosterSyncItem[] | null>(null);
  const [busy, setBusy] = React.useState<"check" | "link" | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const money = (n: number) => new Intl.NumberFormat(locale, { style: "currency", currency }).format(n);
  const pending = (items ?? []).filter((i) => i.action === "create");

  async function run(apply: boolean) {
    setBusy(apply ? "link" : "check"); setMsg(null);
    const res = await syncTeamRosterMemberships(apply, seasonId).catch(() => null);
    setBusy(null);
    if (!res) return setMsg({ ok: false, text: t("rosterSync.failed") });
    if (!res.ok) return setMsg({ ok: false, text: res.error });
    setItems(res.data?.items ?? []);
    if (apply) { setMsg({ ok: true, text: res.message || t("rosterSync.linked", { count: res.data?.created ?? 0 }) }); router.refresh(); }
  }

  const label = (i: RosterSyncItem) => {
    if (i.action === "create") return i.fee ? t("rosterSync.willBill", { amount: money(i.fee) }) : t("rosterSync.willLinkFree");
    return t.dynamic(`rosterSync.actions.${i.action}`, undefined, i.action);
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center gap-2"><Link2 className="h-4 w-4 text-maroon" aria-hidden /> {t("rosterSync.title")}</CardTitle>
      </CardHeader>
      <CardBody className="space-y-4">
        <p className="text-sm text-ink-2">{t("rosterSync.hint")}</p>
        <div className="flex flex-wrap gap-2">
          <Button type="button" variant="secondary" size="sm" loading={busy === "check"} disabled={!!busy} onClick={() => run(false)}>
            <RefreshCw className="h-4 w-4" aria-hidden /> {t("rosterSync.check")}
          </Button>
          {pending.length > 0 && (
            <Button type="button" size="sm" loading={busy === "link"} disabled={!!busy} onClick={() => run(true)}>
              {t("rosterSync.link", { count: pending.length })}
            </Button>
          )}
        </div>
        {msg && <p role={msg.ok ? "status" : "alert"} className={msg.ok ? "text-sm text-success" : "text-sm text-danger"}>{msg.text}</p>}
        {items && (items.length === 0
          ? <p className="text-sm text-ink-3">{t("rosterSync.empty")}</p>
          : (
            <ul className="divide-y divide-line-soft rounded-lg border border-line">
              {items.map((i) => (
                <li key={`${i.teamId}:${i.athleteId}`} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2 text-sm">
                  <span><span className="font-semibold text-ink">{i.athleteName}</span> <span className="text-ink-3">· {i.teamName}</span></span>
                  <Badge tone={TONE[i.action]}>{label(i)}</Badge>
                </li>
              ))}
            </ul>
          ))}
        {items && <p className="text-xs text-ink-3">{t("rosterSync.never")}</p>}
      </CardBody>
    </Card>
  );
}
