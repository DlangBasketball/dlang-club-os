import type { MarkStatus, SaveResult } from "@/lib/attendance/types";
import type { MarkConflict, PendingMark, SaveBatch } from "@/components/attendance/coach/sheet-state";

/*
 * Offline attendance queue (roadmap N20). One IndexedDB record per (user,
 * sheet) holds the coach's marks that the server has not confirmed yet:
 * athlete ids, statuses, revision, tap key + tap time. No names, no notes.
 *
 * The record is written by the open attendance sheet (sheet-state.ts) and
 * drained by the sync agents: the coach app in any tab (client.ts) and the
 * service worker (Background Sync, src/lib/pwa/service-worker.ts).
 *
 * Every function below except the types is serialised verbatim into /sw.js,
 * so each one must stay SELF-CONTAINED: no imports, no references to other
 * module-level functions or constants, plain modern JS after type erasure.
 */

export const OFFLINE_DB_NAME = "club-offline-attendance";
export const OFFLINE_STORE = "drafts";
export const OFFLINE_SYNC_TAG = "club-attendance-sync";
export const OFFLINE_SYNC_URL = "/api/attendance/offline-sync";
/** Window event fired after the queue changed (chips and banner re-read it). */
export const OFFLINE_QUEUE_EVENT = "club-offline-queue";

export type OfflineRejection = {
  code: string;
  count: number;
  at: number;
  /** true: the marks were dropped (access removed / event gone); false: kept, waiting for the coach. */
  dropped: boolean;
};

export type OfflineRecord = {
  /** `${userId}:${eventId}` */
  id: string;
  v: 2;
  userId: string;
  eventId: string;
  version: number;
  pending: Record<string, PendingMark>;
  acks: Record<string, true>;
  inflight: SaveBatch | null;
  conflicts: Record<string, MarkConflict>;
  rejected: OfflineRejection | null;
  /** Last time the record became fully synced (ms), for the "Synced" chip. */
  syncedAt: number | null;
  savedAt: number;
};

export type SyncOutcome =
  | { kind: "ok"; result: SaveResult }
  | { kind: "refused"; code: string }
  | { kind: "network" };

export type QueueSummary = { waiting: number; review: number; rejected: OfflineRejection | null; syncedAt: number | null };

/** The record id of one coach's sheet. */
export function offlineRecordId(userId: string, eventId: string): string {
  return userId + ":" + eventId;
}

/**
 * The batch to send for a record. An inflight batch is resent unchanged (same
 * request id, same mark keys) so the server replays it. Conflicted marks wait
 * for the coach; a record whose last save was refused (and kept) is blocked
 * until the coach opens the sheet. Null when there is nothing to send.
 */
export function queueTakeBatch(rec: OfflineRecord, makeId: () => string): { rec: OfflineRecord; batch: SaveBatch | null } {
  if (rec.inflight) return { rec, batch: rec.inflight };
  if (rec.rejected && !rec.rejected.dropped) return { rec, batch: null };
  const conflicts = rec.conflicts || {};
  const pending = rec.pending || {};
  const ids = Object.keys(pending).filter((id) => !conflicts[id]).sort();
  if (!ids.length) return { rec, batch: null };
  const acks = rec.acks || {};
  const marks = ids.map((id) => {
    const p = pending[id];
    const m: SaveBatch["marks"][number] = { athleteId: id, status: p.status, baseRev: p.baseRev };
    if (p.key) m.key = p.key;
    if (p.at) m.at = p.at;
    return m;
  });
  const batch: SaveBatch = {
    requestId: makeId(),
    expectedVersion: rec.version > 0 ? rec.version : 1,
    ackReported: marks.some((m) => m.status === "unexcused" && Boolean(acks[m.athleteId])),
    marks,
  };
  return { rec: { ...rec, inflight: batch }, batch };
}

/**
 * Merge rules after a send:
 *  - network: nothing changes (the inflight batch is resent later, same ids);
 *  - applied / no-op: the tap is done (removed when the record still holds
 *    the SAME tap key; a newer tap on the same player stays, rebased);
 *  - conflict (the server value is newer than the tap): the server value
 *    stands; the tap stays in the record as a conflict for the coach to see,
 *    never resent on its own;
 *  - refused NOT_AUTHORIZED / EVENT_NOT_FOUND (access removed, other club):
 *    the marks are dropped and the record shows them as rejected;
 *  - any other refusal: the marks are kept and the record is blocked
 *    (rejected, not dropped) until the coach opens the sheet.
 * A result for a batch that is no longer inflight is ignored.
 */
export function queueApplyOutcome(rec: OfflineRecord, batch: SaveBatch, outcome: SyncOutcome, now: number): OfflineRecord {
  if (!rec.inflight || rec.inflight.requestId !== batch.requestId) return rec;
  if (outcome.kind === "network") return rec;
  const pending: Record<string, PendingMark> = { ...(rec.pending || {}) };
  const conflicts: Record<string, MarkConflict> = { ...(rec.conflicts || {}) };
  const sameTap = (id: string, m: SaveBatch["marks"][number]) => {
    const p = pending[id];
    if (!p) return false;
    return p.key && m.key ? p.key === m.key : p.status === m.status;
  };
  if (outcome.kind === "refused") {
    if (outcome.code === "REQUEST_ID_REUSED") return { ...rec, inflight: null };
    const drop = outcome.code === "NOT_AUTHORIZED" || outcome.code === "EVENT_NOT_FOUND";
    if (drop) {
      for (const m of batch.marks) {
        if (sameTap(m.athleteId, m)) delete pending[m.athleteId];
        delete conflicts[m.athleteId];
      }
    }
    return { ...rec, pending, conflicts, inflight: null,
             rejected: { code: outcome.code, count: batch.marks.length, at: now, dropped: drop } };
  }
  const res = outcome.result;
  const applied = new Map((res.applied || []).map((a) => [a.athlete_id, a]));
  const conflicted = new Map((res.conflicts || []).map((c) => [c.athlete_id, c]));
  for (const m of batch.marks) {
    const id = m.athleteId;
    const c = conflicted.get(id);
    const a = applied.get(id);
    const same = sameTap(id, m);
    if (c) {
      if (!same) continue;
      if (c.current_status === m.status) { delete pending[id]; delete conflicts[id]; continue; }
      pending[id] = { ...pending[id], baseRev: c.current_rev };
      conflicts[id] = { yourStatus: m.status, theirStatus: c.current_status, theirRev: c.current_rev,
                        byName: c.updated_by_name, at: c.updated_at };
    } else if (same) {
      delete pending[id];
      delete conflicts[id];
    } else if (a && pending[id]) {
      pending[id] = { ...pending[id], baseRev: a.rev };
    }
  }
  const clean = Object.keys(pending).length === 0;
  return { ...rec, version: Math.max(rec.version || 1, res.version || 1), pending, conflicts, inflight: null, rejected: null,
           syncedAt: clean ? now : rec.syncedAt, savedAt: now };
}

/** What the chips show for one record. */
export function queueSummary(rec: OfflineRecord | null | undefined): QueueSummary {
  if (!rec) return { waiting: 0, review: 0, rejected: null, syncedAt: null };
  const conflicts = rec.conflicts || {};
  const ids = Object.keys(rec.pending || {});
  return {
    waiting: ids.filter((id) => !conflicts[id]).length,
    review: ids.filter((id) => conflicts[id]).length,
    rejected: rec.rejected || null,
    syncedAt: rec.syncedAt || null,
  };
}

/** Records with nothing left to show are removed after a day (rejections after a week). */
export function queueIsStale(rec: OfflineRecord, now: number): boolean {
  const empty = !rec.inflight && Object.keys(rec.pending || {}).length === 0;
  if (!empty) return false;
  const age = now - (rec.savedAt || 0);
  return rec.rejected ? age > 7 * 86400000 : age > 86400000;
}

/**
 * IndexedDB access (one function so the worker can embed it): "all" lists
 * every record, "get" / "delete" take an id, "put" a record.
 */
export function idbRun(op: "all" | "get" | "put" | "delete", arg?: unknown): Promise<unknown> {
  return new Promise((resolve, reject) => {
    if (typeof indexedDB === "undefined") { reject(new Error("indexedDB unavailable")); return; }
    const open = indexedDB.open("club-offline-attendance", 1);
    open.onupgradeneeded = () => {
      const db = open.result;
      if (!db.objectStoreNames.contains("drafts")) db.createObjectStore("drafts", { keyPath: "id" });
    };
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const db = open.result;
      const tx = db.transaction("drafts", op === "all" || op === "get" ? "readonly" : "readwrite");
      const store = tx.objectStore("drafts");
      const req = op === "all" ? store.getAll()
        : op === "get" ? store.get(arg as string)
        : op === "put" ? store.put(arg)
        : store.delete(arg as string);
      let out: unknown;
      req.onsuccess = () => { out = op === "all" ? req.result || [] : req.result; };
      tx.oncomplete = () => { db.close(); resolve(out); };
      tx.onerror = () => { db.close(); reject(tx.error); };
      tx.onabort = () => { db.close(); reject(tx.error); };
    };
  });
}

/** Input of POST /api/attendance/offline-sync. */
export type OfflineSyncBody = {
  userId: string;
  eventId: string;
  batch: { requestId: string; expectedVersion: number; ackReported: boolean;
           marks: { athleteId: string; status: MarkStatus; baseRev: number; key?: string; at?: number }[] };
};
