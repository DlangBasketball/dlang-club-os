import Link from "next/link";
import { notFound } from "next/navigation";
import { CalendarX2 } from "lucide-react";
import { EmptyState, ErrorState, buttonVariants } from "@/components/ui";
import { CoachAttendanceSheet } from "@/components/attendance/coach/attendance-sheet";
import { FinalAttendanceSheet } from "@/components/attendance/coach/final-sheet";
import { RequestAccessPanel } from "@/components/attendance/coach/request-access";
import { SessionHeader } from "@/components/attendance/coach/session-header";
import { openAttendance } from "@/lib/actions/team-attendance";
import { getCoachOptions, getDefaultLeadId, getEventSummary, getMySessionAccess, getMySessionRole } from "@/lib/attendance/coach-data";
import { getAttendanceSheet } from "@/lib/attendance/data";
import { uuidSchema, type AttendanceSheet } from "@/lib/attendance/types";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { hasFeature } from "@/lib/upgrades/server";
import { getCardCheckInEnabled } from "@/lib/member-cards/check-in-setting";
import { CardCheckIn } from "@/components/member-card/card-check-in";
import { isOfflineSnapshotRequest } from "@/lib/attendance/offline/snapshot-server";
import { OFFLINE_SNAPSHOT_MARKER, sanitizeSheetForSnapshot } from "@/lib/attendance/offline/snapshot";

export const dynamic = "force-dynamic";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("coachTrainings.sheet.title") };
}

/**
 * Take attendance: opens (creates) the sheet right away with the roster of
 * the session date + guests. Final sheets are read-only with corrections;
 * coaches without access can request it; cancelled sessions take no sheet.
 */
export default async function TakeAttendancePage({ params }: { params: Promise<{ eventId: string }> }) {
  const { eventId } = await params;
  if (!uuidSchema.safeParse(eventId).success) notFound();
  const [{ t, f }, me] = await Promise.all([getI18n(), getSessionUser()]);
  if (!me?.orgId) return null;

  // Offline copy (N20): read-only (no sheet is created ahead of time), reduced data, open sheets only.
  const snapshot = await isOfflineSnapshotRequest();
  if (snapshot) {
    const read = await getAttendanceSheet(eventId);
    const s = read.data;
    if (!s || s.event.status === "cancelled" || s.sheet?.status === "final" || !s.access.can_edit) return null;
    return <TakeAttendanceView eventId={eventId} sheet={sanitizeSheetForSnapshot(s)} userId={me.id} snapshot />;
  }

  const opened = await openAttendance(eventId);
  let sheet: AttendanceSheet | null = opened.ok && opened.data ? (opened.data as unknown as AttendanceSheet) : null;
  const code = opened.ok ? null : opened.code ?? null;

  if (!sheet && code === "NOT_AUTHORIZED") {
    const [ev, access] = await Promise.all([getEventSummary(eventId), getMySessionAccess(eventId)]);
    if (!ev) notFound();
    return (
      <div className="mx-auto max-w-3xl">
        <SessionHeader t={t} f={f} teamName={ev.teamName} title={ev.title} type={ev.type} startsAt={ev.startsAt} endsAt={ev.endsAt}
                       cancelled={ev.status === "cancelled"} />
        <RequestAccessPanel eventId={eventId} access={access} cancelled={ev.status === "cancelled"} />
      </div>
    );
  }
  if (!sheet && code === "EVENT_CANCELLED") {
    const read = await getAttendanceSheet(eventId);
    sheet = read.data;
  }
  if (!sheet) {
    if (code === "EVENT_NOT_FOUND") notFound();
    return (
      <div className="mx-auto max-w-3xl">
        <ErrorState title={t("coachTrainings.sheet.loadError")} message={opened.ok ? undefined : opened.error}
                    action={<Link href="/coach/trainings" className={buttonVariants({ variant: "secondary", size: "sm" })}>{t("coachTrainings.backToList")}</Link>} />
      </div>
    );
  }

  if (sheet.event.status === "cancelled" || sheet.sheet?.status === "final") {
    return <ClosedSheetView eventId={eventId} sheet={sheet} userId={me.id} />;
  }
  return <TakeAttendanceView eventId={eventId} sheet={sheet} userId={me.id} snapshot={false} />;
}

async function Header({ eventId, sheet, userId }: { eventId: string; sheet: AttendanceSheet; userId: string }) {
  const { t, f } = await getI18n();
  const ev = sheet.event;
  const myRole = await getMySessionRole(eventId, userId);
  const cancelled = ev.status === "cancelled";
  return (
    <SessionHeader t={t} f={f} teamName={ev.team_name} title={ev.title} type={ev.type} startsAt={ev.starts_at} endsAt={ev.ends_at}
                   location={ev.location_name} cancelled={cancelled} sheetStatus={sheet.sheet?.status ?? null}
                   substitute={sheet.access.is_substitute && !ev.training_session_id} role={ev.training_session_id ? null : myRole} booked={!!ev.training_session_id}
                   links={<Link href={`/coach/trainings/${eventId}`} className={buttonVariants({ variant: "ghost", size: "sm" })}>{t("coachTrainings.sheet.details")}</Link>} />
  );
}

/** Cancelled session (no sheet) or final sheet (read-only with corrections). */
async function ClosedSheetView({ eventId, sheet, userId }: { eventId: string; sheet: AttendanceSheet; userId: string }) {
  const { t, f } = await getI18n();
  const ev = sheet.event;
  const header = <Header eventId={eventId} sheet={sheet} userId={userId} />;
  if (ev.status === "cancelled") {
    return (
      <div className="mx-auto max-w-3xl">
        {header}
        <EmptyState icon={<CalendarX2 />} title={t("coachTrainings.cancelled.title")}
                    description={ev.cancel_reason ? t("coachTrainings.card.cancelledReason", { reason: ev.cancel_reason }) : t("coachTrainings.cancelled.body")} />
      </div>
    );
  }

  const s = sheet.sheet!;
  return (
    <div className="mx-auto max-w-3xl">
      {header}
      <p className="mb-3 text-sm text-text-secondary">
        {s.finalized_at && t("coachTrainings.final.finalizedAt", { when: f.dateTime(s.finalized_at, "short") })}
        {s.led_by_name && <> · {t("coachTrainings.final.ledBy", { name: s.led_by_name })}</>}
      </p>
      <FinalAttendanceSheet eventId={eventId} sheet={sheet} userId={userId} />
    </div>
  );
}

/** The open sheet (draft / reopened). `snapshot`: the offline copy (no card scan, marked for the device cache). */
async function TakeAttendanceView({ eventId, sheet, userId, snapshot }: { eventId: string; sheet: AttendanceSheet; userId: string; snapshot: boolean }) {
  const [{ t }, me] = await Promise.all([getI18n(), getSessionUser()]);
  if (!me?.orgId) return null;
  const ev = sheet.event;
  const [{ coaches, myCoachId }, cardFeature, checkInOn, defaultLeadId] = await Promise.all([getCoachOptions(userId),
    snapshot ? Promise.resolve(false) : hasFeature(me.orgId, "member_cards"), snapshot ? Promise.resolve(false) : getCardCheckInEnabled(), getDefaultLeadId(eventId)]);
  // Card check-in needs the feature AND the club's separate decision to use it.
  const cardScan = cardFeature && checkInOn;
  return (
    <div className="mx-auto max-w-3xl" {...(snapshot ? { [OFFLINE_SNAPSHOT_MARKER]: "sheet", "data-snapshot-at": new Date().toISOString() } : {})}>
      <Header eventId={eventId} sheet={sheet} userId={userId} />
      {sheet.sheet?.status === "reopened" && (
        <p className="mb-3 rounded-md border border-info/30 bg-info-soft p-3 text-sm text-text">{t("coachTrainings.sheet.reopened")}</p>
      )}
      {!ev.ended && <p className="mb-3 text-xs text-text-muted">{t("coachTrainings.sheet.notEnded")}</p>}
      {/* Member card check-in saves on this sheet; the key remounts the sheet with the saved marks (local drafts are restored). */}
      {cardScan && <CardCheckIn eventId={eventId} />}
      <CoachAttendanceSheet key={sheet.sheet?.version ?? 0} eventId={eventId} initialSheet={sheet} coaches={coaches} myCoachId={myCoachId} defaultLeadId={defaultLeadId} userId={userId} />
    </div>
  );
}
