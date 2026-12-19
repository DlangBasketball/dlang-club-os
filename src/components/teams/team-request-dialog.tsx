"use client";

import * as React from "react";
import { useRouter, useSearchParams, usePathname } from "next/navigation";
import { Clock3, Star, Users, X } from "lucide-react";
import { Badge, Button } from "@/components/ui";
import { PortalDialog } from "@/components/participants/portal-dialog";
import { useT } from "@/lib/i18n/client";
import { cancelTeamRequest, loadTeamOptions, requestTeam } from "@/lib/actions/team-requests";
import type { TeamOption } from "@/lib/data/team-requests";

/**
 * Parent: pick a team for a child. Teams that fit the child's age and gender
 * come first ("Suggested"). The request waits for the club: the child shows
 * "Waiting for approval" and sees nothing of the team until it is approved.
 */
export function TeamRequestButton({ athleteId, childName, pending, paused, autoOpen = false }: {
  athleteId: string;
  childName: string;
  pending: { id: string; teamName: string } | null;
  paused: boolean;
  autoOpen?: boolean;
}) {
  const t = useT();
  const router = useRouter();
  const pathname = usePathname();
  const params = useSearchParams();
  const [open, setOpen] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);

  React.useEffect(() => {
    if (autoOpen && !pending && !paused) {
      setOpen(true);
      // Drop ?pickTeam= so a refresh does not reopen the dialog.
      const next = new URLSearchParams(params.toString());
      next.delete("pickTeam");
      router.replace(next.size ? `${pathname}?${next}` : pathname, { scroll: false });
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [autoOpen]);

  async function cancel() {
    if (!pending) return;
    setBusy(true);
    const res = await cancelTeamRequest(pending.id);
    setBusy(false);
    setMsg(res.ok ? null : { ok: false, text: res.error });
    if (res.ok) router.refresh();
  }

  if (pending) {
    return (
      <div className="flex flex-wrap items-center gap-2 text-xs">
        <Badge tone="warning"><Clock3 className="h-3 w-3" aria-hidden /> {t("teamRequests.parent.waiting", { team: pending.teamName })}</Badge>
        <Button type="button" size="sm" variant="ghost" onClick={() => setOpen(true)} disabled={busy || paused}>{t("teamRequests.parent.change")}</Button>
        <Button type="button" size="sm" variant="ghost" onClick={() => void cancel()} loading={busy} disabled={busy}>
          <X className="h-3.5 w-3.5" aria-hidden /> {t("teamRequests.parent.cancel")}
        </Button>
        {msg && <span role="alert" className="text-danger">{msg.text}</span>}
        {open && <TeamPickerDialog athleteId={athleteId} childName={childName} onClose={() => setOpen(false)} />}
      </div>
    );
  }
  if (paused) return <p className="text-xs text-text-muted">{t("teamRequests.errors.paused")}</p>;
  return (
    <>
      <Button type="button" size="sm" variant="secondary" onClick={() => setOpen(true)}>
        <Users className="h-4 w-4" aria-hidden /> {t("teamRequests.parent.choose")}
      </Button>
      {open && <TeamPickerDialog athleteId={athleteId} childName={childName} onClose={() => setOpen(false)} />}
    </>
  );
}

function TeamPickerDialog({ athleteId, childName, onClose }: { athleteId: string; childName: string; onClose: () => void }) {
  const t = useT();
  const router = useRouter();
  const [options, setOptions] = React.useState<TeamOption[] | null>(null);
  const [choice, setChoice] = React.useState("");
  const [showAll, setShowAll] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);
  const [done, setDone] = React.useState<string | null>(null);

  React.useEffect(() => {
    let live = true;
    void loadTeamOptions(athleteId).then((res) => {
      if (!live) return;
      if (!res.ok) { setErr(res.error); setOptions([]); return; }
      const list = res.data ?? [];
      setOptions(list);
      const best = list.find((o) => o.suggested);
      if (best) setChoice(best.id);
    });
    return () => { live = false; };
  }, [athleteId]);

  const fitting = (options ?? []).filter((o) => o.fit > 0);
  const shown = showAll ? options ?? [] : fitting.length ? fitting : options ?? [];

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (!choice) return;
    setBusy(true); setErr(null);
    const res = await requestTeam({ athleteId, teamId: choice });
    setBusy(false);
    if (!res.ok) { setErr(res.error); return; }
    setDone(res.message ?? t("teamRequests.parent.sent"));
    router.refresh();
  }

  return (
    <PortalDialog open onClose={onClose} title={t("teamRequests.parent.title", { child: childName })}>
      {done ? (
        <div className="space-y-4">
          <p role="status" className="text-sm text-text">{done}</p>
          <p className="text-xs text-text-muted">{t("teamRequests.parent.afterSent")}</p>
          <div className="flex justify-end"><Button type="button" onClick={onClose}>{t("common.close")}</Button></div>
        </div>
      ) : (
        <form className="space-y-4" onSubmit={(e) => void submit(e)}>
          <p className="text-sm text-text-muted">{t("teamRequests.parent.intro")}</p>
          {options === null ? (
            <p className="text-sm text-text-muted">{t("teamRequests.parent.loading")}</p>
          ) : options.length === 0 ? (
            <p className="text-sm text-text-muted">{t("teamRequests.parent.none")}</p>
          ) : (
            <fieldset className="space-y-2">
              <legend className="sr-only">{t("teamRequests.parent.legend")}</legend>
              {shown.map((o) => (
                <label key={o.id}
                  className={`flex cursor-pointer items-center justify-between gap-3 rounded-md border px-3 py-3 text-sm ${choice === o.id ? "border-brand-primary bg-brand-primary-soft" : "border-border"}`}>
                  <span className="flex items-center gap-3">
                    <input type="radio" name="team" value={o.id} checked={choice === o.id} onChange={() => setChoice(o.id)} className="h-4 w-4 accent-[var(--red-primary)]" />
                    <span>
                      <span className="block font-medium text-text">{o.name}</span>
                      <span className="block text-xs text-text-muted">{[o.ageGroup, o.gender, o.level].filter(Boolean).join(" · ")}</span>
                    </span>
                  </span>
                  {o.suggested && <Badge tone="success"><Star className="h-3 w-3" aria-hidden /> {t("teamRequests.parent.suggested")}</Badge>}
                </label>
              ))}
              {!showAll && fitting.length > 0 && fitting.length < options.length && (
                <button type="button" className="text-xs text-brand-primary underline" onClick={() => setShowAll(true)}>
                  {t("teamRequests.parent.showAll", { count: options.length })}
                </button>
              )}
            </fieldset>
          )}
          {err && <p role="alert" className="text-sm text-danger">{err}</p>}
          <div className="flex justify-end gap-2">
            <Button type="button" variant="ghost" onClick={onClose}>{t("common.cancel")}</Button>
            <Button type="submit" loading={busy} disabled={busy || !choice}>{t("teamRequests.parent.send")}</Button>
          </div>
        </form>
      )}
    </PortalDialog>
  );
}
