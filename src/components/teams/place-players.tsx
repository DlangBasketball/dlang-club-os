"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { UserPlus } from "lucide-react";
import { Badge, Button, Card, CardBody, CardHeader, CardTitle } from "@/components/ui";
import { selectClass } from "@/components/teams/fields";
import { useT } from "@/lib/i18n/client";
import { placeChildrenOnTeam } from "@/lib/actions/team-requests";

export type PlaceableAthlete = { id: string; name: string; birthYear: number | null; gender: string | null; onTeam: boolean };

/**
 * Admin: put one or several children on this team directly, without a
 * request. Search, tick, place. The families are told; nothing is invoiced.
 */
export function PlacePlayersPanel({ teamId, athletes }: { teamId: string; athletes: PlaceableAthlete[] }) {
  const t = useT();
  const router = useRouter();
  const [q, setQ] = React.useState("");
  const [picked, setPicked] = React.useState<Set<string>>(new Set());
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const candidates = athletes.filter((a) => !a.onTeam);
  const needle = q.trim().toLowerCase();
  const shown = (needle ? candidates.filter((a) => a.name.toLowerCase().includes(needle) || String(a.birthYear ?? "").includes(needle)) : candidates).slice(0, 50);

  function toggle(id: string) {
    setPicked((s) => { const n = new Set(s); if (n.has(id)) n.delete(id); else n.add(id); return n; });
  }

  async function place() {
    if (!picked.size) return;
    setBusy(true); setMsg(null);
    const res = await placeChildrenOnTeam({ teamId, athleteIds: Array.from(picked) });
    setBusy(false);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error });
    if (res.ok) { setPicked(new Set()); router.refresh(); }
  }

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center gap-2"><UserPlus className="h-4 w-4" aria-hidden /> {t("teamRequests.place.title")}</CardTitle>
        {picked.size > 0 && <Badge tone="info">{t("teamRequests.place.selected", { count: picked.size })}</Badge>}
      </CardHeader>
      <CardBody className="space-y-3">
        <p className="text-sm text-text-muted">{t("teamRequests.place.intro")}</p>
        <label className="sr-only" htmlFor="place-search">{t("teamRequests.place.search")}</label>
        <input id="place-search" className={selectClass} placeholder={t("teamRequests.place.search")} value={q} onChange={(e) => setQ(e.target.value)} />
        {shown.length === 0 ? (
          <p className="text-sm text-text-muted">{t("teamRequests.place.none")}</p>
        ) : (
          <ul className="max-h-80 divide-y divide-border overflow-y-auto rounded-md border border-border">
            {shown.map((a) => (
              <li key={a.id}>
                <label className="flex cursor-pointer items-center gap-3 px-3 py-2.5 text-sm">
                  <input type="checkbox" className="h-4 w-4 accent-[var(--red-primary)]" checked={picked.has(a.id)} onChange={() => toggle(a.id)} />
                  <span className="text-text">{a.name}</span>
                  {a.birthYear && <span className="text-xs text-text-muted">{a.birthYear}</span>}
                </label>
              </li>
            ))}
          </ul>
        )}
        <div className="flex flex-wrap items-center gap-3">
          <Button onClick={() => void place()} loading={busy} disabled={busy || picked.size === 0}>
            {t("teamRequests.place.button", { count: picked.size })}
          </Button>
          {msg && <span role={msg.ok ? "status" : "alert"} className={`text-sm ${msg.ok ? "text-success" : "text-danger"}`}>{msg.text}</span>}
        </div>
      </CardBody>
    </Card>
  );
}
