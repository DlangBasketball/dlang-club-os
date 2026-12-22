import type { AttendanceSheet } from "@/lib/attendance/types";

/*
 * Offline copies of the coach home and attendance sheets (roadmap N20).
 *
 * The coach app asks the server for a page with OFFLINE_SNAPSHOT_HEADER; the
 * server then renders a reduced copy meant to be stored on the device:
 *   - no notifications, no "needs you" list;
 *   - sheets from the read-only roster preview (no sheet is created);
 *   - no free-text absence reasons, no coach notes, health categories
 *     (illness / injury) shown as "other";
 *   - only open draft sheets (no final / cancelled / request-access pages).
 * Pages fit for storage carry OFFLINE_SNAPSHOT_MARKER; nothing else is kept.
 */
export const OFFLINE_SNAPSHOT_HEADER = "x-club-offline-snapshot";
export const OFFLINE_SNAPSHOT_MARKER = "data-offline-snapshot";
/** Must start with the worker's cache prefix (src/lib/pwa/service-worker.ts) so a new deployment drops it. */
export const USER_CACHE_PREFIX = "club-app-user-";
/** How long an offline copy may be served (ms). */
export const SNAPSHOT_MAX_AGE_MS = 36 * 3600 * 1000;

/** Paths that may be served from the per-user cache when the network fails. */
export function isOfflinePagePath(path: string): boolean {
  return path === "/coach" || /^\/coach\/trainings\/[0-9a-f-]{36}\/attendance$/i.test(path);
}

const HEALTH_CATEGORIES = new Set(["illness", "injury"]);

/** The sheet as stored offline: roster, numbers, consented photos and statuses only. */
export function sanitizeSheetForSnapshot(sheet: AttendanceSheet): AttendanceSheet {
  return {
    ...sheet,
    marks: sheet.marks.map((m) => ({
      ...m,
      note: null,
      reported_absence: m.reported_absence
        ? { ...m.reported_absence, reason: null,
            reason_category: HEALTH_CATEGORIES.has(m.reported_absence.reason_category) ? "other" : m.reported_absence.reason_category }
        : null,
    })),
  };
}
