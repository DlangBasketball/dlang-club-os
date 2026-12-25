"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { AlertTriangle, CheckCircle2, UserPlus, Users } from "lucide-react";
import { Badge, Button, Card, CardBody, CardHeader, CardTitle } from "@/components/ui";
import { selectClass } from "@/components/teams/fields";
import { useT } from "@/lib/i18n/client";
import { placeOnTeam } from "@/lib/actions/team-placement";
import type { PlacementItem, PlacementTeam } from "@/lib/data/team-placement";

/**
 * "Needs a team": every signed-up / enrolled player who is on no team of
 * their programme, with one tap to place them. The programme's own teams
 * come first in the picker; an admin can link a team to the programme so
 * the next sign-ups land there by themselves.
 */
export function NeedsTeamPanel({ items, teams, canLink, compact = false }: {
  items: PlacementItem[]; teams: PlacementTeam[]; canLink: boolean; compact?: boolean;
}) {
  const t = useT();
  if (!items.length) return null;
  return (
    <Card className="border-warning/40">
      <CardHeader>
        <CardTitle className="flex items-center gap-2"><Users className="h-4 w-4 text-warning" aria-hidden /> {t("teamPlacement.title")}</CardTitle>
        <Badge tone="warning">{t("teamPlacement.count", { count: items.length })}</Badge>
      </CardHeader>
      <CardBody className="space-y-3">
        {!compact && <p className="text-sm text-text-muted">{t("teamPlacement.intro")}</p>}
        <ul className="divide-y divide-border">
          {items.map((it) => <PlacementRow key={it.key} item={it} teams={teams} canLink={canLink} />)}
        </ul>
      </CardBody>
    </Card>
  );
}

function PlacementRow({ item, teams, canLink }: { item: PlacementItem; teams: PlacementTeam[]; canLink: boolean }) {
  const t = useT();
  const router = useRouter();
  const own = teams.filter((x) => item.programTeamIds.includes(x.id));
  // Other teams only when the programme has none yet (placing there then counts).
  const others = teams.filter((x) => !item.programTeamIds.includes(x.id));
  const initial = item.suggestedTeamId ?? own[0]?.id ?? "";
  const [teamId, setTeamId] = React.useState(initial);
  const [link, setLink] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const chosen = teams.find((x) => x.id === teamId);
  const offerLink = canLink && item.source === "registration" && !!chosen && !chosen.programId;

  async function submit() {
    if (!teamId) return;
    setBusy(true);
    setMsg(null);
    const res = await placeOnTeam({ teamId, athleteId: item.athleteId, programId: item.programId, link: offerLink && link });
    setBusy(false);
    if (res.ok) {
      setMsg({ ok: true, text: res.message ?? t("teamPlacement.placed") });
      router.refresh();
    } else {
      setMsg({ ok: false, text: res.error });
    }
  }

  const statusKey = item.source === "selection" ? "enrolled" : item.status === "pending" ? "pending" : "confirmed";

  return (
    <li className="flex flex-col gap-2 py-3 sm:flex-row sm:items-center sm:justify-between">
      <div className="min-w-0">
        <p className="font-medium text-text">{item.name}{item.birthYear ? <span className="ms-1 text-xs text-text-muted">({item.birthYear})</span> : null}</p>
        <div className="mt-1 flex flex-wrap gap-1.5 text-xs">
          <Badge tone="neutral">{item.programName}</Badge>
          {item.divisionName && <Badge tone="neutral">{item.divisionName}</Badge>}
          <Badge tone={statusKey === "pending" ? "warning" : "success"}>{t.dynamic(`teamPlacement.status.${statusKey}`)}</Badge>
        </div>
        {msg && (
          <p role={msg.ok ? "status" : "alert"} className={`mt-1 flex items-center gap-1 text-xs ${msg.ok ? "text-success" : "text-danger"}`}>
            {msg.ok ? <CheckCircle2 className="h-3.5 w-3.5" aria-hidden /> : <AlertTriangle className="h-3.5 w-3.5" aria-hidden />} {msg.text}
          </p>
        )}
      </div>
      <div className="flex flex-col gap-2 sm:w-80">
        {own.length === 0 && !(canLink && others.length > 0) ? (
          <p className="text-xs text-text-muted">{t("teamPlacement.noTeams")}</p>
        ) : (
          <div className="flex gap-2">
            <label className="sr-only" htmlFor={`tp-${item.key}`}>{t("teamPlacement.team")}</label>
            <select id={`tp-${item.key}`} className={selectClass} value={teamId} onChange={(e) => setTeamId(e.target.value)} disabled={busy}>
              <option value="">{t("teamPlacement.chooseTeam")}</option>
              {own.length > 0 && (
                <optgroup label={t("teamPlacement.programmeTeams")}>
                  {own.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
                </optgroup>
              )}
              {others.length > 0 && own.length === 0 && canLink && (
                <optgroup label={t("teamPlacement.otherTeams")}>
                  {others.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
                </optgroup>
              )}
            </select>
            <Button size="md" onClick={submit} disabled={!teamId || busy} loading={busy}>
              <UserPlus className="h-4 w-4" aria-hidden /> {t("teamPlacement.place")}
            </Button>
          </div>
        )}
        {offerLink && (
          <label className="flex items-start gap-2 text-xs text-text-muted">
            <input type="checkbox" className="mt-0.5" checked={link} onChange={(e) => setLink(e.target.checked)} disabled={busy} />
            <span>{t("teamPlacement.linkTeam", { programme: item.programName })}</span>
          </label>
        )}
      </div>
    </li>
  );
}
