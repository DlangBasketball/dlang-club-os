"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Check, CheckCheck, Clock, X, ShieldOff, NotebookPen, AlertTriangle, ChevronLeft } from "lucide-react";
import Link from "next/link";
import { saveAttendance, type AttendanceMarkInput } from "@/lib/actions/attendance";
import type { RosterEntry } from "@/lib/data/coach-sessions";
import { Avatar } from "@/components/ui";
import { RollCallScanner } from "./roll-call-scanner";
import { useT } from "@/lib/i18n/client";

type Status = "present" | "late" | "absent" | "excused";
type Row = RosterEntry & { dirty?: boolean };

const OPTS: { value: Status; Icon: React.ComponentType<{ className?: string }>; cls: string; sel: string }[] = [
  { value: "present", Icon: Check, cls: "text-success border-success/40", sel: "bg-success text-on-success border-success" },
  { value: "late", Icon: Clock, cls: "text-warning border-warning/40", sel: "bg-warning text-black border-warning" },
  { value: "absent", Icon: X, cls: "text-danger border-danger/40", sel: "bg-danger text-on-brand border-danger" },
  { value: "excused", Icon: ShieldOff, cls: "text-text-secondary border-border", sel: "bg-text-secondary text-bg border-text-secondary" },
];

export function AttendanceRoster({
  attendanceSessionId, programName, initialRoster, locked, photos,
}: {
  attendanceSessionId: string;
  programName: string;
  initialRoster: RosterEntry[];
  locked: boolean;
  /** athleteId -> short-lived signed photo URL (identification only). */
  photos?: Record<string, string>;
}) {
  const t = useT();
  const router = useRouter();
  const [rows, setRows] = React.useState<Row[]>(initialRoster);
  const [noteFor, setNoteFor] = React.useState<string | null>(null);
  const [busy, setBusy] = React.useState<"save" | "submit" | null>(null);
  const [msg, setMsg] = React.useState<string | null>(null);

  const counts = React.useMemo(() => ({
    present: rows.filter((r) => r.status === "present").length,
    late: rows.filter((r) => r.status === "late").length,
    absent: rows.filter((r) => r.status === "absent").length,
    excused: rows.filter((r) => r.status === "excused").length,
    marked: rows.filter((r) => r.status).length,
  }), [rows]);

  const setStatus = (id: string, status: Status) =>
    setRows((rs) => rs.map((r) => (r.athleteId === id ? { ...r, status, dirty: true } : r)));
  const setNote = (id: string, notes: string, injuryFlag: boolean) =>
    setRows((rs) => rs.map((r) => (r.athleteId === id ? { ...r, notes, injuryFlag, dirty: true } : r)));

  async function persist(submit: boolean) {
    const marks: AttendanceMarkInput[] = rows
      .filter((r) => r.status)
      .map((r) => ({ athlete_id: r.athleteId, status: r.status as Status, notes: r.notes ?? undefined, injury_flag: r.injuryFlag }));
    if (submit && marks.length < rows.length) {
      if (!window.confirm(t("attendanceSheet.unmarkedConfirm", { count: rows.length - marks.length }))) return;
    }
    setBusy(submit ? "submit" : "save");
    setMsg(null);
    const res = await saveAttendance(attendanceSessionId, marks, submit);
    setBusy(null);
    if (!res.ok) { setMsg(res.error); return; }
    if (submit) router.push("/coach/attendance");
    else { setMsg(t("common.saved")); router.refresh(); }
  }

  const noteRow = rows.find((r) => r.athleteId === noteFor) ?? null;

  // Scanned member card / bracelet: mark present when the athlete is on this roster.
  const onScan = React.useCallback((athleteId: string): "marked" | "notOnRoster" => {
    if (!rows.some((r) => r.athleteId === athleteId)) return "notOnRoster";
    setRows((rs) => rs.map((r) => (r.athleteId === athleteId ? { ...r, status: "present", dirty: true } : r)));
    return "marked";
  }, [rows]);

  const unmarked = rows.length - counts.marked;
  const markAllPresent = () =>
    setRows((rs) => rs.map((r) => (r.status ? r : { ...r, status: "present", dirty: true })));

  return (
    <div className="pb-44">
      <div className="mb-4 flex items-start gap-2">
        <Link href="/coach/attendance" aria-label={t("attendanceSheet.back")}
          className="-ml-2 inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full text-text-muted hover:text-text focus-visible:outline-none focus-visible:shadow-focus">
          <ChevronLeft className="h-6 w-6" aria-hidden />
        </Link>
        <div className="min-w-0 flex-1">
          <p className="athletic-eyebrow">{t("attendanceSheet.eyebrow")}</p>
          <h1 className="athletic-title mt-1 text-[34px] text-text">{programName}</h1>
          <p className="mt-1 text-sm text-text-muted tnum" aria-live="polite">
            {t("attendanceSheet.marked", { marked: counts.marked, total: rows.length })}{locked ? ` · ${t("attendanceSheet.locked")}` : ""}
          </p>
        </div>
      </div>

      {!locked && <RollCallScanner onResolved={onScan} />}

      {!locked && unmarked > 0 && (
        <button type="button" onClick={markAllPresent} className="btn-pill btn-pill-outline mb-3 w-full">
          <CheckCheck className="h-5 w-5" aria-hidden /> {t("attendanceSheet.allPresent", { count: unmarked })}
        </button>
      )}

      <ul className="space-y-3">
        {rows.map((r) => (
          <li key={r.athleteId} className="section-card p-3.5">
            <div className="mb-3 flex items-center justify-between gap-2">
              <div className="flex min-w-0 items-center gap-3">
                <Avatar name={r.fullName} src={photos?.[r.athleteId] ?? null} size="lg" />
                <span className="truncate text-base font-bold text-text">{r.fullName}</span>
                {(r.allergies || r.conditions) && (
                  <span title={`${r.allergies ?? ""} ${r.conditions ?? ""}`.trim()} className="shrink-0 rounded bg-warning-soft px-1.5 py-0.5 text-[10px] font-bold uppercase text-warning">{t("attendanceSheet.medical")}</span>
                )}
                {r.injuryFlag && <AlertTriangle className="h-4 w-4 shrink-0 text-danger" aria-label={t("attendanceSheet.flagInjury")} />}
              </div>
              <button type="button" onClick={() => setNoteFor(r.athleteId)} disabled={locked}
                aria-label={`${r.notes ? t("attendanceSheet.note") : t("attendanceSheet.addNote")} · ${r.fullName}`}
                className={`inline-flex min-h-[44px] shrink-0 items-center gap-1 rounded-full px-3 text-xs font-bold ${r.notes ? "text-brand-primary" : "text-text-muted"} hover:text-text focus-visible:outline-none focus-visible:shadow-focus disabled:opacity-40`}>
                <NotebookPen className="h-4 w-4" aria-hidden /> {r.notes ? t("attendanceSheet.note") : t("attendanceSheet.addNote")}
              </button>
            </div>
            <div role="radiogroup" aria-label={r.fullName} className="grid grid-cols-4 gap-2">
              {OPTS.map((o) => {
                const active = r.status === o.value;
                return (
                  <button key={o.value} type="button" role="radio" aria-checked={active} disabled={locked} onClick={() => setStatus(r.athleteId, o.value)}
                    className={`mark-btn disabled:opacity-50 ${active ? o.sel : `bg-surface-elevated ${o.cls}`}`}>
                    <o.Icon className="h-5 w-5" aria-hidden /> {t(`attendance.${o.value}`)}
                  </button>
                );
              })}
            </div>
          </li>
        ))}
      </ul>

      {/* Sticky save bar, above the bottom tab bar */}
      {!locked && (
        <div className="save-bar px-4 py-3">
          <div className="mx-auto flex max-w-2xl items-center justify-between gap-3">
            <div className="min-w-0 text-xs font-bold tnum" aria-live="polite">
              <span className="text-success">{counts.present} {t("attendance.present")}</span>{" · "}
              <span className="text-warning">{counts.late} {t("attendance.late")}</span>{" · "}
              <span className="text-danger">{counts.absent} {t("attendance.absent")}</span>{" · "}
              <span className="text-text-muted">{counts.excused} {t("attendance.excused")}</span>
              {msg && <span role="status" className="block text-text-secondary">{msg}</span>}
            </div>
            <div className="flex shrink-0 gap-2">
              <button type="button" onClick={() => persist(false)} disabled={busy !== null}
                className="btn-pill btn-pill-outline btn-pill-sm disabled:opacity-50">
                {busy === "save" ? t("common.saving") : t("common.save")}
              </button>
              <button type="button" onClick={() => persist(true)} disabled={busy !== null}
                className="btn-pill btn-pill-brand btn-pill-sm disabled:opacity-50">
                {busy === "submit" ? t("registration.submitting") : t("attendanceSheet.submit")}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Note / injury sheet */}
      {noteRow && (
        <div className="fixed inset-0 z-50 flex items-end justify-center bg-black/50 sm:items-center" onClick={() => setNoteFor(null)}>
          <div className="w-full max-w-md rounded-t-2xl border border-line bg-surface-card p-5 sm:rounded-2xl" onClick={(e) => e.stopPropagation()}>
            <h3 className="font-semibold text-ink">{noteRow.fullName}</h3>
            {(noteRow.allergies || noteRow.conditions || noteRow.emergencyContactPhone) && (
              <div className="mt-2 rounded-md bg-warning-soft/50 p-2 text-xs text-ink-2">
                {noteRow.allergies && <div>{t("attendanceSheet.allergies", { value: noteRow.allergies })}</div>}
                {noteRow.conditions && <div>{t("attendanceSheet.conditions", { value: noteRow.conditions })}</div>}
                {noteRow.emergencyContactPhone && <div>{t("attendanceSheet.emergency", { name: noteRow.emergencyContactName ?? "", phone: noteRow.emergencyContactPhone })}</div>}
              </div>
            )}
            <label className="mt-3 block text-xs text-ink-3">{t("attendanceSheet.privateNote")}</label>
            <textarea defaultValue={noteRow.notes ?? ""} id="note-text" rows={3}
              className="mt-1 w-full rounded-lg border border-line bg-surface-input p-3 text-sm text-ink" placeholder={t("attendanceSheet.privateNoteHint")} />
            <label className="mt-3 flex items-center gap-2 text-sm text-ink-2">
              <input type="checkbox" id="injury-flag" defaultChecked={noteRow.injuryFlag} className="h-4 w-4 accent-[var(--red-primary)]" />
              <AlertTriangle className="h-4 w-4 text-danger" /> {t("attendanceSheet.flagInjury")}
            </label>
            <div className="mt-4 flex justify-end gap-2">
              <button onClick={() => setNoteFor(null)} className="rounded-lg px-4 py-2 text-sm text-ink-3">{t("common.cancel")}</button>
              <button onClick={() => {
                const text = (document.getElementById("note-text") as HTMLTextAreaElement)?.value ?? "";
                const inj = (document.getElementById("injury-flag") as HTMLInputElement)?.checked ?? false;
                setNote(noteRow.athleteId, text, inj);
                setNoteFor(null);
              }} className="rounded-lg bg-maroon px-4 py-2 text-sm font-semibold text-on-brand">{t("attendanceSheet.saveNote")}</button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
