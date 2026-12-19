"use client";

import * as React from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { AlertTriangle, CalendarCheck2, Plus, Trash2 } from "lucide-react";
import { Button, Input, Label } from "@/components/ui";
import { Select } from "@/components/teams/fields";
import { saveEvent, type ConflictWarning } from "@/lib/sportsops/actions";
import { CLUB_TZ } from "@/lib/sportsops/time";
import { zonedWallTimeToUtc } from "@/lib/format";
import { useFormat, useLocale, useT } from "@/lib/i18n/client";
import { countOccurrences, firstOccurrence, slotValid } from "@/lib/sportsops/weekly-plan";

type VenueOpt = { id: string; name: string; spaces: { id: string; name: string }[] };
type Row = { key: number; weekday: number; start: string; end: string; venueId: string; spaceId: string; locationText: string };
type RowResult = { created: number; skipped: number; conflicts: ConflictWarning[]; error: string | null; done: boolean };

const OTHER = "__other";

function toIso(date: string, time: string): string {
  return zonedWallTimeToUtc(date, time, CLUB_TZ)?.toISOString() ?? "";
}

/**
 * Set up a team's whole weekly practice plan at once: one row per practice
 * day (e.g. Mon 17:00-18:30 gym A, Wed 18:00-19:30 gym B), from a start date
 * until the end of the season. Every row becomes a weekly series (the same
 * series the single event form creates), so trainings skip club breaks and
 * stay inside the season's training window, and each one can later be moved
 * or cancelled on its own or "this and following".
 */
export function WeeklyScheduleBuilder({ teamId, teamName, venues, defaultFrom, defaultUntil, returnTo }: {
  teamId: string; teamName: string; venues: VenueOpt[]; defaultFrom: string; defaultUntil: string | null; returnTo: string;
}) {
  const t = useT();
  const f = useFormat();
  const locale = useLocale();
  const router = useRouter();
  const weekdays = React.useMemo(() => {
    const fmt = new Intl.DateTimeFormat(locale, { weekday: "long", timeZone: "UTC" });
    // 2024-01-01 is a Monday.
    return [1, 2, 3, 4, 5, 6, 7].map((n) => ({ n, label: fmt.format(new Date(Date.UTC(2024, 0, n))) }));
  }, [locale]);
  const firstVenue = venues[0]?.id ?? OTHER;
  const nextKey = React.useRef(2);
  const [rows, setRows] = React.useState<Row[]>([
    { key: 1, weekday: 1, start: "17:00", end: "18:30", venueId: firstVenue, spaceId: "", locationText: "" },
  ]);
  const [title, setTitle] = React.useState("");
  const [from, setFrom] = React.useState(defaultFrom);
  const [until, setUntil] = React.useState(defaultUntil ?? "");
  const [results, setResults] = React.useState<Record<number, RowResult>>({});
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);

  const update = (key: number, patch: Partial<Row>) => setRows((rs) => rs.map((r) => (r.key === key ? { ...r, ...patch } : r)));
  const addRow = () => {
    const last = rows[rows.length - 1];
    const key = nextKey.current++;
    setRows((rs) => [...rs, { ...(last ?? rows[0]), key, weekday: last ? (last.weekday % 7) + 1 : 1 }]);
  };
  const removeRow = (key: number) => setRows((rs) => (rs.length > 1 ? rs.filter((r) => r.key !== key) : rs));

  const total = rows.reduce((n, r) => n + (until ? countOccurrences(from, r.weekday, until) : 0), 0);
  const pending = rows.filter((r) => !results[r.key]?.done);
  const hasConflicts = pending.some((r) => (results[r.key]?.conflicts.length ?? 0) > 0);
  const allDone = rows.length > 0 && pending.length === 0;

  async function submit(force: boolean) {
    setErr(null);
    if (!from || !until) return setErr(t("weeklySchedule.errors.dates"));
    if (until < from) return setErr(t("weeklySchedule.errors.untilBeforeFrom"));
    if (rows.some((r) => !slotValid(r))) return setErr(t("weeklySchedule.errors.times"));
    setBusy(true);
    const next = { ...results };
    for (const r of pending) {
      const date = firstOccurrence(from, r.weekday, until);
      if (!date) { next[r.key] = { created: 0, skipped: 0, conflicts: [], error: null, done: true }; continue; }
      const startsAt = toIso(date, r.start);
      let endsAt = toIso(date, r.end);
      if (Date.parse(endsAt) <= Date.parse(startsAt)) endsAt = new Date(Date.parse(endsAt) + 864e5).toISOString();
      const venueId = r.venueId !== OTHER ? r.venueId : null;
      const res = await saveEvent(null, {
        teamId, type: "training", title, venueId, spaceId: venueId ? r.spaceId || null : null,
        locationText: venueId ? "" : r.locationText, locationName: "", startsAt, endsAt,
        status: "scheduled", repeatWeeks: 0, repeatUntil: until, notes: "",
      }, force);
      if (res.ok) {
        next[r.key] = { created: res.data?.ids.length ?? 0, skipped: res.data?.skipped?.length ?? 0, conflicts: [], error: null, done: true };
      } else if ("conflicts" in res) {
        next[r.key] = { created: 0, skipped: 0, conflicts: res.conflicts, error: null, done: false };
      } else {
        next[r.key] = { created: 0, skipped: 0, conflicts: [], error: res.error, done: false };
      }
    }
    setResults(next);
    setBusy(false);
    router.refresh();
  }

  const created = Object.values(results).reduce((n, r) => n + r.created, 0);
  const skipped = Object.values(results).reduce((n, r) => n + r.skipped, 0);

  return (
    <div className="space-y-5">
      <p className="text-sm text-text-muted">{t("weeklySchedule.intro", { team: teamName })}</p>

      <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <div><Label htmlFor="ws-from">{t("weeklySchedule.from")}</Label>
          <Input id="ws-from" type="date" value={from} onChange={(e) => setFrom(e.target.value)} disabled={busy} /></div>
        <div><Label htmlFor="ws-until">{t("weeklySchedule.until")}</Label>
          <Input id="ws-until" type="date" value={until} min={from} onChange={(e) => setUntil(e.target.value)} disabled={busy} /></div>
        <div><Label htmlFor="ws-title">{t("weeklySchedule.title")}</Label>
          <Input id="ws-title" maxLength={200} value={title} placeholder={t("weeklySchedule.titlePlaceholder")} onChange={(e) => setTitle(e.target.value)} disabled={busy} /></div>
      </div>

      <div className="space-y-3">
        {rows.map((r) => {
          const res = results[r.key];
          const venue = venues.find((v) => v.id === r.venueId);
          return (
            <div key={r.key} className={`rounded-md border p-3 ${res?.done ? "border-success/40 bg-success-soft" : "border-border"}`}>
              <div className="grid grid-cols-2 gap-2 sm:grid-cols-[1.3fr_0.8fr_0.8fr_1.5fr_auto] sm:items-end">
                <div className="col-span-2 sm:col-span-1"><Label htmlFor={`ws-day-${r.key}`}>{t("weeklySchedule.day")}</Label>
                  <Select id={`ws-day-${r.key}`} value={r.weekday} disabled={busy || res?.done} onChange={(e) => update(r.key, { weekday: Number(e.target.value) })}>
                    {weekdays.map((d) => <option key={d.n} value={d.n}>{d.label}</option>)}
                  </Select></div>
                <div><Label htmlFor={`ws-start-${r.key}`}>{t("weeklySchedule.start")}</Label>
                  <Input id={`ws-start-${r.key}`} type="time" step={300} value={r.start} disabled={busy || res?.done} onChange={(e) => update(r.key, { start: e.target.value })} /></div>
                <div><Label htmlFor={`ws-end-${r.key}`}>{t("weeklySchedule.end")}</Label>
                  <Input id={`ws-end-${r.key}`} type="time" step={300} value={r.end} disabled={busy || res?.done} onChange={(e) => update(r.key, { end: e.target.value })} /></div>
                <div className="col-span-2 sm:col-span-1"><Label htmlFor={`ws-venue-${r.key}`}>{t("weeklySchedule.place")}</Label>
                  <Select id={`ws-venue-${r.key}`} value={r.venueId} disabled={busy || res?.done} onChange={(e) => update(r.key, { venueId: e.target.value, spaceId: "" })}>
                    {venues.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
                    <option value={OTHER}>{t("editOps.events.otherLocationOption")}</option>
                  </Select></div>
                <div className="col-span-2 flex justify-end sm:col-span-1">
                  <Button type="button" variant="ghost" size="sm" onClick={() => removeRow(r.key)} disabled={busy || rows.length === 1 || res?.done}
                    aria-label={t("weeklySchedule.remove")}><Trash2 className="h-4 w-4" aria-hidden /></Button>
                </div>
              </div>
              {r.venueId === OTHER ? (
                <div className="mt-2"><Label htmlFor={`ws-loc-${r.key}`}>{t("weeklySchedule.address")}</Label>
                  <Input id={`ws-loc-${r.key}`} maxLength={300} value={r.locationText} disabled={busy || res?.done} onChange={(e) => update(r.key, { locationText: e.target.value })} /></div>
              ) : venue && venue.spaces.length > 0 ? (
                <div className="mt-2 sm:w-1/2"><Label htmlFor={`ws-space-${r.key}`}>{t("editOps.events.space")}</Label>
                  <Select id={`ws-space-${r.key}`} value={r.spaceId} disabled={busy || res?.done} onChange={(e) => update(r.key, { spaceId: e.target.value })}>
                    <option value="">{t("weeklySchedule.anySpace")}</option>
                    {venue.spaces.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
                  </Select></div>
              ) : null}
              <p className="mt-2 text-xs text-text-muted">
                {until ? t("weeklySchedule.rowCount", { count: countOccurrences(from, r.weekday, until) }) : t("weeklySchedule.rowNoUntil")}
              </p>
              {res?.done && <p role="status" className="mt-1 flex items-center gap-1 text-xs text-success"><CalendarCheck2 className="h-3.5 w-3.5" aria-hidden />
                {t("weeklySchedule.rowCreated", { count: res.created })}{res.skipped ? ` · ${t("weeklySchedule.rowSkipped", { count: res.skipped })}` : ""}</p>}
              {res?.error && <p role="alert" className="mt-1 text-xs text-danger">{res.error}</p>}
              {res && res.conflicts.length > 0 && (
                <div role="alert" className="mt-2 rounded border border-warning/40 bg-warning-soft p-2 text-xs text-text">
                  <p className="flex items-center gap-1 font-medium"><AlertTriangle className="h-3.5 w-3.5 text-warning" aria-hidden /> {t("weeklySchedule.conflicts", { count: res.conflicts.length })}</p>
                  <ul className="mt-1 space-y-0.5">
                    {res.conflicts.slice(0, 4).map((c, i) => <li key={`${c.eventId}-${i}`}>{c.label} · {f.dateTime(c.startsAt)}</li>)}
                  </ul>
                </div>
              )}
            </div>
          );
        })}
        {!allDone && (
          <Button type="button" variant="secondary" size="sm" onClick={addRow} disabled={busy}><Plus className="h-4 w-4" aria-hidden /> {t("weeklySchedule.addDay")}</Button>
        )}
      </div>

      {err && <p role="alert" className="text-sm text-danger">{err}</p>}

      <div className="flex flex-wrap items-center gap-3 border-t border-border pt-4">
        {allDone ? (
          <>
            <p role="status" className="text-sm text-success">{t("weeklySchedule.done", { count: created })}{skipped ? ` ${t("weeklySchedule.doneSkipped", { count: skipped })}` : ""}</p>
            <Link href={returnTo}><Button>{t("weeklySchedule.backToTeam")}</Button></Link>
          </>
        ) : (
          <>
            <Button onClick={() => submit(false)} loading={busy} disabled={busy}>{t("weeklySchedule.create", { count: total })}</Button>
            {hasConflicts && <Button variant="secondary" onClick={() => submit(true)} disabled={busy}>{t("weeklySchedule.createAnyway")}</Button>}
            <Link href={returnTo} className="text-sm text-text-muted hover:text-text">{t("common.cancel")}</Link>
          </>
        )}
      </div>
    </div>
  );
}
