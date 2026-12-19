"use client";

import * as React from "react";
import { useRouter, useSearchParams, usePathname } from "next/navigation";
import { Check, Star, Users } from "lucide-react";
import { Badge, Button } from "@/components/ui";
import { PortalDialog } from "@/components/participants/portal-dialog";
import { useT } from "@/lib/i18n/client";
import { loadTeamOptions, requestTeam } from "@/lib/actions/team-requests";
import type { TeamOption } from "@/lib/data/team-requests";

/**
 * Parent: pick a team for a child. Teams that fit the child's age and gender
 * come first ("Suggested"). The child is enrolled and on the team at once
 * and sees the team calendar; payment is a separate status. The club still
 * confirms the new family (privacy only): until then the family does not see
 * other children's details or the team messages.
 */
export function TeamRequestButton({ athleteId, childName, pending, paused, autoOpen = false, preferredTeam = null }: {
  athleteId: string;
  childName: string;
  pending: { id: string; teamName: string } | null;
  paused: boolean;
  autoOpen?: boolean;
  /** Team from a coach's invite link (?team=); preselected in the picker. */
  preferredTeam?: string | null;
}) {
  const t = useT();
  const router = useRouter();
  const pathname = usePathname();
  const params = useSearchParams();
  const [open, setOpen] = React.useState(false);
  // Keep the invited team after ?team= is removed from the address below.
  const [invited] = React.useState(preferredTeam);

  React.useEffect(() => {
    if (autoOpen && !pending && !paused) {
      setOpen(true);
      // Drop ?pickTeam= so a refresh does not reopen the dialog.
      const next = new URLSearchParams(params.toString());
      next.delete("pickTeam");
      next.delete("team");
      router.replace(next.size ? `${pathname}?${next}` : pathname, { scroll: false });
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [autoOpen]);

  if (pending) {
    // On the team already; only the club's welcome check is outstanding.
    return (
      <div className="flex flex-wrap items-center gap-2 text-xs">
        <Badge tone="success"><Check className="h-3 w-3" aria-hidden /> {t("teamRequests.parent.onTeam", { team: pending.teamName })}</Badge>
        <span className="text-text-muted">{t("teamRequests.parent.onTeamHelp")}</span>
      </div>
    );
  }
  if (paused) return null; // the page shows one notice for the whole family
  return (
    <>
      <Button type="button" size="sm" variant="secondary" onClick={() => setOpen(true)}>
        <Users className="h-4 w-4" aria-hidden /> {t("teamRequests.parent.choose")}
      </Button>
      {open && <TeamPickerDialog athleteId={athleteId} childName={childName} preferredTeam={invited} onClose={() => setOpen(false)} />}
    </>
  );
}

function TeamPickerDialog({ athleteId, childName, preferredTeam, onClose }: { athleteId: string; childName: string; preferredTeam: string | null; onClose: () => void }) {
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
      const invited = preferredTeam ? list.find((o) => o.id === preferredTeam) : undefined;
      const best = invited ?? list.find((o) => o.suggested);
      if (best) setChoice(best.id);
      if (invited && invited.fit <= 0) setShowAll(true);
    });
    return () => { live = false; };
  }, [athleteId, preferredTeam]);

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
