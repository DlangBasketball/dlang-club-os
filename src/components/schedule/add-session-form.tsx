"use client";

import * as React from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { AlertTriangle, CalendarCheck2 } from "lucide-react";
import { Button, Input, Label } from "@/components/ui";
import { Select } from "@/components/teams/fields";
import { addSessions, type ConflictWarning, type RulesSkippedResult } from "@/lib/sportsops/actions";
import { RulesPrompt, type RulesChoice } from "./rules-prompt";
import { useFormat, useLocale, useT } from "@/lib/i18n/client";
import { countOccurrences } from "@/lib/sportsops/weekly-plan";

type VenueOpt = { id: string; name: string; spaces: { id: string; name: string }[] };
export type SessionTeamOpt = { id: string; name: string; defaultUntil: string | null };

const OTHER = "__other";

/**
 * "Add session": one form for coaches and admins. Team, days, time, venue,
 * repeat until. Every chosen day becomes part of ONE series, so the sessions
 * can later be edited or cancelled one at a time, from a date on, or as a
 * whole. Dates in a club break or outside the season's training dates are
 * listed first (create anyway / skip them); venue and coach clashes are then
 * shown before anything is saved.
 */
export function AddSessionForm({ teams, initialTeamId, venues, defaultFrom, returnTo }: {
  teams: SessionTeamOpt[]; initialTeamId: string; venues: VenueOpt[]; defaultFrom: string; returnTo: string;
}) {
  const t = useT();
  const f = useFormat();
  const locale = useLocale();
  const router = useRouter();
  const weekdays = React.useMemo(() => {
    const long = new Intl.DateTimeFormat(locale, { weekday: "long", timeZone: "UTC" });
    const short = new Intl.DateTimeFormat(locale, { weekday: "short", timeZone: "UTC" });
    // 2024-01-01 is a Monday.
    return [1, 2, 3, 4, 5, 6, 7].map((n) => ({ n, label: long.format(new Date(Date.UTC(2024, 0, n))), short: short.format(new Date(Date.UTC(2024, 0, n))) }));
  }, [locale]);
  const [teamId, setTeamId] = React.useState(initialTeamId);
  const team = teams.find((x) => x.id === teamId) ?? teams[0];
  const [days, setDays] = React.useState<number[]>([]);
  const [start, setStart] = React.useState("17:00");
  const [end, setEnd] = React.useState("18:30");
  const [venueId, setVenueId] = React.useState(venues[0]?.id ?? OTHER);
  const [spaceId, setSpaceId] = React.useState("");
  const [locationText, setLocationText] = React.useState("");
  const [title, setTitle] = React.useState("");
  const [from, setFrom] = React.useState(defaultFrom);
  const [until, setUntil] = React.useState(team?.defaultUntil ?? "");
  const [conflicts, setConflicts] = React.useState<ConflictWarning[]>([]);
  const [rulesPrompt, setRulesPrompt] = React.useState<RulesSkippedResult | null>(null);
  const [rulesChoice, setRulesChoice] = React.useState<RulesChoice | null>(null);
  const [done, setDone] = React.useState<{ created: number; skipped: number; overridden: number } | null>(null);
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);
  const venue = venues.find((v) => v.id === venueId);

  function pickTeam(id: string) {
    setTeamId(id);
    const next = teams.find((x) => x.id === id);
    if (next?.defaultUntil) setUntil(next.defaultUntil);
    setConflicts([]);
  }
  // Any change of the request: ask about the rules again.
  React.useEffect(() => { setRulesPrompt(null); setRulesChoice(null); }, [teamId, days, start, end, from, until, venueId, spaceId]);
  const toggleDay = (n: number) => { setDays((d) => (d.includes(n) ? d.filter((x) => x !== n) : [...d, n].sort())); setConflicts([]); };

  const total = until ? days.reduce((n, d) => n + countOccurrences(from, d, until), 0) : 0;

  async function submit(force: boolean, choice: RulesChoice | null = rulesChoice) {
    setErr(null);
    if (!team) return;
    if (!days.length) return setErr(t("weeklySchedule.errors.days"));
    if (!from || !until) return setErr(t("weeklySchedule.errors.dates"));
    if (until < from) return setErr(t("weeklySchedule.errors.untilBeforeFrom"));
    if (!/^\d{2}:\d{2}$/.test(start) || !/^\d{2}:\d{2}$/.test(end) || start === end) return setErr(t("weeklySchedule.errors.times"));
    setBusy(true);
    const v = venueId !== OTHER ? venueId : null;
    const res = await addSessions({
      teamId: team.id, weekdays: days, start, end, from, until, title,
      venueId: v, spaceId: v ? spaceId || null : null, locationText: v ? "" : locationText,
    }, force, choice === "override", choice === "skip");
    setBusy(false);
    if (res.ok) {
      setConflicts([]);
      setRulesPrompt(null);
      setDone({ created: res.data?.ids.length ?? 0, skipped: res.data?.skipped?.length ?? 0, overridden: res.data?.overridden ?? 0 });
      router.refresh();
    } else if ("conflicts" in res) {
      setRulesPrompt(null);
      setConflicts(res.conflicts);
    } else if ("skipped" in res) {
      setConflicts([]);
      setRulesPrompt(res);
    } else {
      setErr(res.error);
    }
  }

  if (done) {
    return (
      <div className="space-y-4">
        <p role="status" className="flex items-center gap-2 text-sm text-success"><CalendarCheck2 className="h-4 w-4" aria-hidden />
          {t("weeklySchedule.done", { count: done.created })}{done.skipped ? ` ${t("weeklySchedule.doneSkipped", { count: done.skipped })}` : ""}{done.overridden ? ` ${t("weeklySchedule.rules.overrideDone", { count: done.overridden })}` : ""}</p>
        <p className="text-xs text-text-muted">{t("weeklySchedule.doneHint")}</p>
        <div className="flex flex-wrap gap-2">
          <Link href={returnTo}><Button>{t("weeklySchedule.backToTeam")}</Button></Link>
          <Button variant="secondary" onClick={() => { setDone(null); setDays([]); }}>{t("weeklySchedule.addAnother")}</Button>
        </div>
      </div>
    );
  }

  const venueConflicts = conflicts.filter((c) => c.kind !== "coach");
  const coachConflicts = conflicts.filter((c) => c.kind === "coach");

  return (
    <div className="space-y-5">
      <p className="text-sm text-text-muted">{t("weeklySchedule.introOne")}</p>

      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
        <div><Label htmlFor="as-team">{t("weeklySchedule.team")}</Label>
          <Select id="as-team" value={team?.id ?? ""} disabled={busy || teams.length < 2} onChange={(e) => pickTeam(e.target.value)}>
            {teams.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
          </Select></div>
        <div><Label htmlFor="as-title">{t("weeklySchedule.title")}</Label>
          <Input id="as-title" maxLength={200} value={title} placeholder={t("weeklySchedule.titlePlaceholder")} onChange={(e) => setTitle(e.target.value)} disabled={busy} /></div>
      </div>

      <fieldset>
        <legend className="mb-1.5 text-sm font-medium text-text">{t("weeklySchedule.days")}</legend>
        <div className="grid grid-cols-4 gap-2 sm:grid-cols-7">
          {weekdays.map((d) => {
            const on = days.includes(d.n);
            return (
              <button key={d.n} type="button" aria-pressed={on} aria-label={d.label} onClick={() => toggleDay(d.n)} disabled={busy}
                className={`h-11 rounded-md border text-sm font-medium transition ${on ? "border-brand-primary bg-brand-primary text-on-brand" : "border-border bg-surface text-text hover:border-brand-primary"}`}>
                {d.short}
              </button>
            );
          })}
        </div>
      </fieldset>

      <div className="grid grid-cols-2 gap-4 sm:grid-cols-4">
        <div><Label htmlFor="as-start">{t("weeklySchedule.start")}</Label>
          <Input id="as-start" type="time" step={300} value={start} onChange={(e) => { setStart(e.target.value); setConflicts([]); }} disabled={busy} /></div>
        <div><Label htmlFor="as-end">{t("weeklySchedule.end")}</Label>
          <Input id="as-end" type="time" step={300} value={end} onChange={(e) => { setEnd(e.target.value); setConflicts([]); }} disabled={busy} /></div>
        <div><Label htmlFor="as-from">{t("weeklySchedule.from")}</Label>
          <Input id="as-from" type="date" value={from} onChange={(e) => { setFrom(e.target.value); setConflicts([]); }} disabled={busy} /></div>
        <div><Label htmlFor="as-until">{t("weeklySchedule.until")}</Label>
          <Input id="as-until" type="date" value={until} min={from} onChange={(e) => { setUntil(e.target.value); setConflicts([]); }} disabled={busy} /></div>
      </div>

      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
        <div><Label htmlFor="as-venue">{t("weeklySchedule.place")}</Label>
          <Select id="as-venue" value={venueId} disabled={busy} onChange={(e) => { setVenueId(e.target.value); setSpaceId(""); setConflicts([]); }}>
            {venues.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            <option value={OTHER}>{t("editOps.events.otherLocationOption")}</option>
          </Select></div>
        {venueId === OTHER ? (
          <div><Label htmlFor="as-loc">{t("weeklySchedule.address")}</Label>
            <Input id="as-loc" maxLength={200} value={locationText} disabled={busy} onChange={(e) => setLocationText(e.target.value)} /></div>
        ) : venue && venue.spaces.length > 0 ? (
          <div><Label htmlFor="as-space">{t("editOps.events.space")}</Label>
            <Select id="as-space" value={spaceId} disabled={busy} onChange={(e) => { setSpaceId(e.target.value); setConflicts([]); }}>
              <option value="">{t("weeklySchedule.anySpace")}</option>
              {venue.spaces.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
            </Select></div>
        ) : null}
      </div>

      <p className="text-xs text-text-muted">{until && days.length ? t("weeklySchedule.rowCount", { count: total }) : t("weeklySchedule.pickDays")}</p>

      {rulesPrompt && (
        <RulesPrompt prompt={rulesPrompt} busy={busy} onChoose={(c) => { setRulesChoice(c); void submit(false, c); }} />
      )}
      {conflicts.length > 0 && (
        <div role="alert" className="space-y-2 rounded border border-warning/40 bg-warning-soft p-3 text-xs text-text">
          {venueConflicts.length > 0 && <ConflictList title={t("weeklySchedule.conflicts", { count: venueConflicts.length })} items={venueConflicts} fmt={f.dateTime} />}
          {coachConflicts.length > 0 && <ConflictList title={t("weeklySchedule.coachConflicts", { count: coachConflicts.length })} items={coachConflicts} fmt={f.dateTime} />}
        </div>
      )}
      {err && <p role="alert" className="text-sm text-danger">{err}</p>}

      <div className="flex flex-wrap items-center gap-3 border-t border-border pt-4">
        <Button onClick={() => void submit(false)} loading={busy} disabled={busy || !days.length || !!rulesPrompt}>{t("weeklySchedule.create", { count: total })}</Button>
        {conflicts.length > 0 && <Button variant="secondary" onClick={() => void submit(true)} disabled={busy}>{t("weeklySchedule.createAnyway")}</Button>}
        <Link href={returnTo} className="text-sm text-text-muted hover:text-text">{t("common.cancel")}</Link>
      </div>
    </div>
  );
}

function ConflictList({ title, items, fmt }: { title: string; items: ConflictWarning[]; fmt: (d: string) => string }) {
  return (
    <div>
      <p className="flex items-center gap-1 font-medium"><AlertTriangle className="h-3.5 w-3.5 text-warning" aria-hidden /> {title}</p>
      <ul className="mt-1 space-y-0.5">
        {items.slice(0, 6).map((c, i) => <li key={`${c.eventId}-${i}`}>{c.label} · {fmt(c.startsAt)}</li>)}
      </ul>
    </div>
  );
}
