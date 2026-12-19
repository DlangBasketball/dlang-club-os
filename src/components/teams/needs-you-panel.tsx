"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { ArrowRightLeft, Check, Inbox, X } from "lucide-react";
import { Badge, Button, Card, CardBody, CardHeader, CardTitle } from "@/components/ui";
import { selectClass } from "@/components/teams/fields";
import { useT, useFormat } from "@/lib/i18n/client";
import { decideTeamRequest } from "@/lib/actions/team-requests";
import type { QueueRequest, SimpleTeam } from "@/lib/data/team-requests";

/**
 * "New players": children a family put on a club team themselves. They are
 * already on the roster and see the team calendar. Admins see all of them,
 * coaches those of their own teams. One tap: Confirm (the family then sees
 * team messages and other players), Move to another team, or Remove. Coaches
 * never see amounts here; nothing is charged.
 */
export function NeedsYouPanel({ items, teams, isAdmin }: { items: QueueRequest[]; teams: SimpleTeam[]; isAdmin: boolean }) {
  const t = useT();
  return (
    <Card id="needs-you" className="border-brand-primary/40">
      <CardHeader>
        <CardTitle className="flex items-center gap-2"><Inbox className="h-4 w-4 text-brand-primary" aria-hidden /> {t("teamRequests.staff.newPlayers")}</CardTitle>
        <Badge tone={items.length ? "warning" : "neutral"}>{t("teamRequests.staff.count", { count: items.length })}</Badge>
      </CardHeader>
      <CardBody className="space-y-3">
        <p className="text-sm text-text-muted">{t(isAdmin ? "teamRequests.staff.introAdmin" : "teamRequests.staff.introCoach")}</p>
        {items.length === 0 ? (
          <p className="text-sm text-text-muted">{t("teamRequests.staff.empty")}</p>
        ) : (
          <ul className="divide-y divide-border">
            {items.map((it) => <RequestRow key={it.id} item={it} teams={teams} />)}
          </ul>
        )}
      </CardBody>
    </Card>
  );
}

function RequestRow({ item, teams }: { item: QueueRequest; teams: SimpleTeam[] }) {
  const t = useT();
  const f = useFormat();
  const router = useRouter();
  const [mode, setMode] = React.useState<"idle" | "move" | "remove">("idle");
  const [teamId, setTeamId] = React.useState("");
  const [note, setNote] = React.useState("");
  const [busy, setBusy] = React.useState<string | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const others = teams.filter((x) => x.id !== item.teamId);

  async function act(action: "confirm" | "move" | "remove") {
    setBusy(action); setMsg(null);
    const res = await decideTeamRequest({ requestId: item.id, action, teamId: action === "move" ? teamId : undefined, note: note || undefined });
    setBusy(null);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error });
    if (res.ok) { setMode("idle"); router.refresh(); }
  }

  return (
    <li className="space-y-2 py-3">
      <div className="flex flex-col gap-2 sm:flex-row sm:items-start sm:justify-between">
        <div className="min-w-0">
          <p className="font-medium text-text">
            {item.name}{item.birthYear ? <span className="ms-1 text-xs text-text-muted">({item.birthYear})</span> : null}
          </p>
          <p className="text-xs text-text-muted">
            {t("teamRequests.staff.joined", { team: item.teamName })}
            {item.familyName ? <> · {item.familyName}</> : null}
            {" · "}{f.date(item.createdAt)}
          </p>
          <div className="mt-1 flex flex-wrap gap-1.5 text-xs">
            {item.fit >= 10 ? <Badge tone="success">{t("teamRequests.staff.fits")}</Badge>
              : item.fit === 0 ? <Badge tone="warning">{t("teamRequests.staff.noFit")}</Badge> : null}
            {item.movedFrom && <Badge tone="info">{t("teamRequests.staff.movedFrom", { team: item.movedFrom })}</Badge>}
          </div>
        </div>
        {mode === "idle" && (
          <div className="grid grid-cols-3 gap-2 sm:flex">
            <Button size="sm" onClick={() => void act("confirm")} loading={busy === "confirm"} disabled={!!busy}>
              <Check className="h-4 w-4" aria-hidden /> {t("teamRequests.staff.confirm")}
            </Button>
            <Button size="sm" variant="secondary" onClick={() => setMode("move")} disabled={!!busy || others.length === 0}>
              <ArrowRightLeft className="h-4 w-4" aria-hidden /> {t("teamRequests.staff.move")}
            </Button>
            <Button size="sm" variant="ghost" onClick={() => setMode("remove")} disabled={!!busy}>
              <X className="h-4 w-4" aria-hidden /> {t("teamRequests.staff.remove")}
            </Button>
          </div>
        )}
      </div>
      {mode === "move" && (
        <div className="flex flex-col gap-2 sm:flex-row">
          <label className="sr-only" htmlFor={`mv-${item.id}`}>{t("teamRequests.staff.moveTo")}</label>
          <select id={`mv-${item.id}`} className={selectClass} value={teamId} onChange={(e) => setTeamId(e.target.value)}>
            <option value="">{t("teamRequests.staff.moveTo")}</option>
            {others.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
          </select>
          <Button size="sm" onClick={() => void act("move")} loading={busy === "move"} disabled={!teamId || !!busy}>{t("teamRequests.staff.confirmMove")}</Button>
          <Button size="sm" variant="ghost" onClick={() => setMode("idle")}>{t("common.cancel")}</Button>
        </div>
      )}
      {mode === "remove" && (
        <div className="flex flex-col gap-2 sm:flex-row">
          <label className="sr-only" htmlFor={`dn-${item.id}`}>{t("teamRequests.staff.note")}</label>
          <input id={`dn-${item.id}`} className={selectClass} maxLength={500} placeholder={t("teamRequests.staff.note")} value={note} onChange={(e) => setNote(e.target.value)} />
          <Button size="sm" variant="danger" onClick={() => void act("remove")} loading={busy === "remove"} disabled={!!busy}>{t("teamRequests.staff.confirmRemove")}</Button>
          <Button size="sm" variant="ghost" onClick={() => setMode("idle")}>{t("common.cancel")}</Button>
        </div>
      )}
      {msg && <p role={msg.ok ? "status" : "alert"} className={`text-xs ${msg.ok ? "text-success" : "text-danger"}`}>{msg.text}</p>}
    </li>
  );
}
