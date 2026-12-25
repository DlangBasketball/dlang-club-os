import { describe, expect, it } from "vitest";
import {
  idbRun, offlineRecordId, queueApplyOutcome, queueIsStale, queueSummary, queueTakeBatch, type OfflineRecord,
} from "@/lib/attendance/offline/queue";
import { isOfflinePagePath, sanitizeSheetForSnapshot, USER_CACHE_PREFIX } from "@/lib/attendance/offline/snapshot";
import { initSheetState, markAllPresent, nextBatch, restoreDraft, setStatus, toStoredDraft } from "@/components/attendance/coach/sheet-state";
import { buildServiceWorkerScript, SW_CACHE_PREFIX } from "@/lib/pwa/service-worker";
import type { AttendanceSheet, SaveResult, SheetMark } from "@/lib/attendance/types";

// Synthetic ids only.
const U = "00000000-0000-4000-8000-000000000001";
const E = "00000000-0000-4000-8000-0000000000e1";
const A = "00000000-0000-4000-8000-0000000000a1";
const B = "00000000-0000-4000-8000-0000000000b2";
const C = "00000000-0000-4000-8000-0000000000c3";
const K1 = "00000000-0000-4000-8000-00000000f001";
const K2 = "00000000-0000-4000-8000-00000000f002";
const K3 = "00000000-0000-4000-8000-00000000f003";

let n = 0;
const ids = () => `00000000-0000-4000-8000-${String(++n).padStart(12, "0")}`;

function rec(over: Partial<OfflineRecord> = {}): OfflineRecord {
  return {
    id: offlineRecordId(U, E), v: 2, userId: U, eventId: E, version: 3,
    pending: {}, acks: {}, inflight: null, conflicts: {}, rejected: null, syncedAt: null, savedAt: 1000,
    ...over,
  };
}
function ok(over: Partial<SaveResult> = {}): SaveResult {
  return { ok: true, version: 4, version_conflict: false, replayed: false, applied: [], conflicts: [], warnings: [], ...over };
}

describe("offline queue: batches", () => {
  it("builds one batch with every tap's key, time and base revision", () => {
    const r = rec({ pending: { [B]: { status: "late", baseRev: 2, key: K2, at: 2000 }, [A]: { status: "present", baseRev: 0, key: K1, at: 1500 } } });
    const t = queueTakeBatch(r, ids);
    expect(t.batch?.marks).toEqual([
      { athleteId: A, status: "present", baseRev: 0, key: K1, at: 1500 },
      { athleteId: B, status: "late", baseRev: 2, key: K2, at: 2000 },
    ]);
    expect(t.batch?.expectedVersion).toBe(3);
    expect(t.rec.inflight).toBe(t.batch);
  });

  it("resends an inflight batch unchanged (same request id, same keys)", () => {
    const r = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } } }), ids).rec;
    const again = queueTakeBatch(queueApplyOutcome(r, r.inflight!, { kind: "network" }, 5), ids);
    expect(again.batch).toBe(r.inflight);
  });

  it("holds conflicted marks and records blocked by a kept refusal", () => {
    const r = rec({
      pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } },
      conflicts: { [A]: { yourStatus: "present", theirStatus: "late", theirRev: 1, byName: null, at: null } },
    });
    expect(queueTakeBatch(r, ids).batch).toBeNull();
    const blocked = rec({ pending: { [B]: { status: "late", baseRev: 0, key: K2, at: 1 } }, rejected: { code: "SHEET_FINAL", count: 1, at: 1, dropped: false } });
    expect(queueTakeBatch(blocked, ids).batch).toBeNull();
    expect(queueTakeBatch(rec(), ids).batch).toBeNull();
  });

  it("asks for the reported-absence acknowledgement only when the coach gave it", () => {
    const r = rec({ pending: { [A]: { status: "unexcused", baseRev: 0, key: K1, at: 1 } }, acks: { [A]: true } });
    expect(queueTakeBatch(r, ids).batch?.ackReported).toBe(true);
    expect(queueTakeBatch({ ...r, acks: {} }, ids).batch?.ackReported).toBe(false);
  });
});

describe("offline queue: merge rules", () => {
  it("applied and no-op marks leave the queue; the record shows Synced", () => {
    const t = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 }, [B]: { status: "late", baseRev: 1, key: K2, at: 1 } } }), ids);
    const out = queueApplyOutcome(t.rec, t.batch!, { kind: "ok", result: ok({ applied: [{ athlete_id: A, status: "present", rev: 1 }] }) }, 9000);
    expect(out.pending).toEqual({});
    expect(out.inflight).toBeNull();
    expect(out.syncedAt).toBe(9000);
    expect(out.version).toBe(4);
    expect(queueSummary(out)).toMatchObject({ waiting: 0, review: 0, syncedAt: 9000 });
  });

  it("a newer tap on the same player made during the send is kept and rebased", () => {
    const t = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } } }), ids);
    const tapped = { ...t.rec, pending: { [A]: { status: "late" as const, baseRev: 0, key: K3, at: 2 } } };
    const out = queueApplyOutcome(tapped, t.batch!, { kind: "ok", result: ok({ applied: [{ athlete_id: A, status: "present", rev: 1 }] }) }, 10);
    expect(out.pending[A]).toEqual({ status: "late", baseRev: 1, key: K3, at: 2 });
    expect(out.syncedAt).toBeNull();
    expect(queueTakeBatch(out, ids).batch?.marks[0]).toMatchObject({ key: K3, baseRev: 1 });
  });

  it("server newer than the tap: the server value stands, the tap waits for review (never resent alone)", () => {
    const t = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } } }), ids);
    const out = queueApplyOutcome(t.rec, t.batch!, { kind: "ok", result: ok({ conflicts: [{
      athlete_id: A, your_status: "present", current_status: "excused", current_rev: 2, updated_by: null, updated_by_name: "Coach", updated_at: "2026-12-22T10:00:00Z" }] }) }, 10);
    expect(out.conflicts[A]).toMatchObject({ yourStatus: "present", theirStatus: "excused", theirRev: 2 });
    expect(queueSummary(out)).toMatchObject({ waiting: 0, review: 1 });
    expect(queueTakeBatch(out, ids).batch).toBeNull();
  });

  it("a conflict with the same value is simply done", () => {
    const t = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } } }), ids);
    const out = queueApplyOutcome(t.rec, t.batch!, { kind: "ok", result: ok({ conflicts: [{
      athlete_id: A, your_status: "present", current_status: "present", current_rev: 2, updated_by: null, updated_by_name: null, updated_at: "x" }] }) }, 10);
    expect(out.pending).toEqual({});
    expect(out.conflicts).toEqual({});
  });

  it("access removed: the marks are dropped and shown as rejected", () => {
    const t = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 }, [B]: { status: "late", baseRev: 0, key: K2, at: 1 } } }), ids);
    const out = queueApplyOutcome(t.rec, t.batch!, { kind: "refused", code: "NOT_AUTHORIZED" }, 77);
    expect(out.pending).toEqual({});
    expect(out.rejected).toEqual({ code: "NOT_AUTHORIZED", count: 2, at: 77, dropped: true });
    expect(queueSummary(out).rejected?.count).toBe(2);
  });

  it("other refusals keep the marks and block the record until the coach opens the sheet", () => {
    const t = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } } }), ids);
    const out = queueApplyOutcome(t.rec, t.batch!, { kind: "refused", code: "SHEET_FINAL" }, 5);
    expect(out.pending[A]).toBeDefined();
    expect(out.rejected?.dropped).toBe(false);
    expect(queueTakeBatch(out, ids).batch).toBeNull();
  });

  it("a reused request id only drops the inflight batch (a new id is taken next)", () => {
    const t = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } } }), ids);
    const out = queueApplyOutcome(t.rec, t.batch!, { kind: "refused", code: "REQUEST_ID_REUSED" }, 5);
    expect(out.inflight).toBeNull();
    const next = queueTakeBatch(out, ids);
    expect(next.batch?.requestId).not.toBe(t.batch?.requestId);
    expect(next.batch?.marks[0].key).toBe(K1);
  });

  it("network failures and stale results change nothing", () => {
    const t = queueTakeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } } }), ids);
    expect(queueApplyOutcome(t.rec, t.batch!, { kind: "network" }, 5)).toBe(t.rec);
    const other = { ...t.batch!, requestId: ids() };
    expect(queueApplyOutcome(t.rec, other, { kind: "ok", result: ok() }, 5)).toBe(t.rec);
  });

  it("empty records expire after a day, rejections after a week, unsent marks never", () => {
    expect(queueIsStale(rec({ savedAt: 0 }), 2 * 86400000)).toBe(true);
    expect(queueIsStale(rec({ savedAt: 0, rejected: { code: "X", count: 1, at: 0, dropped: true } }), 2 * 86400000)).toBe(false);
    expect(queueIsStale(rec({ savedAt: 0, pending: { [A]: { status: "present", baseRev: 0 } } }), 99 * 86400000)).toBe(false);
  });
});

function mark(id: string, over: Partial<SheetMark> = {}): SheetMark {
  return {
    mark_id: null, athlete_id: id, first_name: "Synth", last_name: id.slice(-2), jersey_number: null, position: null, photo_path: null,
    is_guest: false, status: "unmarked", finalized_status: null, rev: 0, note: null, updated_by: null, updated_by_name: null,
    updated_at: null, reported_absence_ack: false, reported_absence: null, ...over,
  };
}
const sheet = (marks: SheetMark[]) => ({ marks, sheet: null }) as unknown as AttendanceSheet;

describe("sheet taps feed the queue", () => {
  it("each tap gets its own key and device time; the last tap per player wins", () => {
    let s = initSheetState(sheet([mark(A), mark(B)]));
    s = setStatus(s, A, "late", { key: K1, at: 10 });
    s = setStatus(s, A, "present", { key: K2, at: 20 });
    expect(s.pending[A]).toEqual({ status: "present", baseRev: 0, key: K2, at: 20 });
    const b = nextBatch(s, ids).batch!;
    expect(b.marks).toEqual([{ athleteId: A, status: "present", baseRev: 0, key: K2, at: 20 }]);
  });

  it("mark-all-present gives every player a distinct key", () => {
    const s = markAllPresent(initSheetState(sheet([mark(A), mark(B), mark(C)])), 50).state;
    const keys = Object.values(s.pending).map((p) => p.key);
    expect(new Set(keys).size).toBe(3);
    expect(Object.values(s.pending).every((p) => p.at === 50)).toBe(true);
  });

  it("a stored draft restores keys, times and conflicts; a tap made before the restore wins", () => {
    let s = initSheetState(sheet([mark(A), mark(B)]));
    s = setStatus(s, A, "late", { key: K1, at: 10 });
    s = { ...s, conflicts: { [A]: { yourStatus: "late", theirStatus: "present", theirRev: 1, byName: null, at: null } } };
    s = setStatus(s, B, "excused", { key: K2, at: 11 });
    const stored = JSON.parse(JSON.stringify(toStoredDraft(s)));
    let fresh = initSheetState(sheet([mark(A), mark(B)]));
    fresh = setStatus(fresh, B, "present", { key: K3, at: 99 }); // tapped while the record loaded
    const r = restoreDraft(fresh, stored);
    expect(r.pending[A]).toEqual({ status: "late", baseRev: 0, key: K1, at: 10 });
    expect(r.pending[B].key).toBe(K3);
    expect(r.conflicts[A]).toMatchObject({ yourStatus: "late", theirStatus: "present" });
    expect(r.conflicts[B]).toBeUndefined();
  });
});

describe("offline copies", () => {
  it("only the coach home and attendance sheets are served from the device", () => {
    expect(isOfflinePagePath("/coach")).toBe(true);
    expect(isOfflinePagePath(`/coach/trainings/${E}/attendance`)).toBe(true);
    for (const p of ["/coach/messages", `/coach/trainings/${E}`, "/parent/home", "/admin", `/coach/trainings/x/attendance`]) {
      expect(isOfflinePagePath(p), p).toBe(false);
    }
  });

  it("stored sheets carry no notes, no absence text and no health category", () => {
    const s = sanitizeSheetForSnapshot(sheet([
      mark(A, { note: "Synthetic note", reported_absence: { report_id: K1, reason: "Synthetic reason", reason_category: "illness", status: "reported", needs_review: false, reporter_kind: "guardian", created_at: "x" } }),
      mark(B, { reported_absence: { report_id: K2, reason: "Synthetic", reason_category: "school", status: "reported", needs_review: false, reporter_kind: "guardian", created_at: "x" } }),
    ]));
    expect(s.marks[0].note).toBeNull();
    expect(s.marks[0].reported_absence).toMatchObject({ reason: null, reason_category: "other" });
    expect(s.marks[1].reported_absence).toMatchObject({ reason: null, reason_category: "school" });
    expect(JSON.stringify(s)).not.toContain("Synthetic note");
    expect(JSON.stringify(s)).not.toContain("Synthetic reason");
  });

  it("the per-user page cache is dropped with every new worker version", () => {
    expect(USER_CACHE_PREFIX.startsWith(SW_CACHE_PREFIX)).toBe(true);
  });
});

describe("service worker: offline attendance", () => {
  it("embeds the queue functions self-contained (valid script, no outside references)", () => {
    const src = buildServiceWorkerScript("t1");
    expect(() => new Function(src)).not.toThrow();
    expect(src).toContain('const SYNC_TAG = "club-attendance-sync"');
    // The serialised functions must run on their own.
    const run = new Function(`${src.split("self.addEventListener")[0]}; return { takeBatch, applyOutcome, isOfflinePagePath };`);
    const fns = run() as { takeBatch: typeof queueTakeBatch; applyOutcome: typeof queueApplyOutcome; isOfflinePagePath: typeof isOfflinePagePath };
    const t = fns.takeBatch(rec({ pending: { [A]: { status: "present", baseRev: 0, key: K1, at: 1 } } }), ids);
    const out = fns.applyOutcome(t.rec, t.batch!, { kind: "ok", result: ok({ applied: [{ athlete_id: A, status: "present", rev: 1 }] }) }, 3);
    expect(out.pending).toEqual({});
    expect(fns.isOfflinePagePath("/coach")).toBe(true);
    expect(typeof idbRun).toBe("function");
  });

  function loadWorker(cached: Record<string, { at: number }>, fetchImpl: () => Promise<unknown>) {
    const listeners: Record<string, (e: unknown) => void> = {};
    const deleted: string[] = [];
    const userCache = {
      match: async (path: string) => cached[path]
        ? { headers: new Headers({ "x-club-cached-at": String(cached[path].at) }), body: `copy:${path}` } : undefined,
    };
    const offlineCache = { match: async () => ({ body: "offline-page" }), add: async () => undefined };
    const caches = {
      keys: async () => ["club-app-static-t1", "club-app-user-" + U],
      open: async (k: string) => (k.startsWith("club-app-user-") ? userCache : offlineCache),
      delete: async (k: string) => { deleted.push(k); return true; },
    };
    const self = {
      location: { origin: "https://riverside.clubos.test" },
      addEventListener: (type: string, fn: (e: unknown) => void) => { listeners[type] = fn; },
      skipWaiting: () => undefined, clients: { claim: () => undefined },
    };
    new Function("self", "caches", "fetch", "Request", buildServiceWorkerScript("t1"))(self, caches, fetchImpl, class {});
    return { listeners, deleted };
  }
  function nav(path: string, method = "GET") {
    let responded: Promise<unknown> | null = null;
    const waits: Promise<unknown>[] = [];
    return {
      event: {
        request: { url: `https://riverside.clubos.test${path}`, method, mode: "navigate", headers: new Headers() },
        respondWith: (p: Promise<unknown>) => { responded = p; },
        waitUntil: (p: Promise<unknown>) => { waits.push(p); },
      },
      responded: () => responded, waits,
    };
  }

  it("offline: serves the coach's own copy of a sheet, the offline page elsewhere", async () => {
    const path = `/coach/trainings/${E}/attendance`;
    const w = loadWorker({ [path]: { at: Date.now() } }, () => Promise.reject(new TypeError("offline")));
    const e = nav(path);
    w.listeners.fetch!(e.event);
    expect(await e.responded()).toMatchObject({ body: `copy:${path}` });
    const other = nav("/coach/messages");
    w.listeners.fetch!(other.event);
    expect(await other.responded()).toMatchObject({ body: "offline-page" });
  });

  it("never serves a copy older than 36 hours", async () => {
    const w = loadWorker({ "/coach": { at: Date.now() - 37 * 3600 * 1000 } }, () => Promise.reject(new TypeError("offline")));
    const e = nav("/coach");
    w.listeners.fetch!(e.event);
    expect(await e.responded()).toMatchObject({ body: "offline-page" });
  });

  it("online: the network answer wins", async () => {
    const w = loadWorker({ "/coach": { at: Date.now() } }, async () => ({ body: "live" }));
    const e = nav("/coach");
    w.listeners.fetch!(e.event);
    expect(await e.responded()).toMatchObject({ body: "live" });
  });

  it("logout drops every per-user copy and leaves the request to the browser", async () => {
    const w = loadWorker({}, async () => ({}));
    const e = nav("/auth/signout", "POST");
    w.listeners.fetch!(e.event);
    expect(e.responded()).toBeNull();
    await Promise.all(e.waits);
    expect(w.deleted).toEqual(["club-app-user-" + U]);
  });
});
