import { hasUnsaved, newMarkKey, type SaveBatch, type SheetState } from "@/components/attendance/coach/sheet-state";
import {
  OFFLINE_QUEUE_EVENT, OFFLINE_SYNC_TAG, OFFLINE_SYNC_URL, idbRun, offlineRecordId, queueApplyOutcome, queueIsStale,
  queueTakeBatch, type OfflineRecord, type OfflineSyncBody, type SyncOutcome,
} from "./queue";
import { OFFLINE_SNAPSHOT_HEADER, OFFLINE_SNAPSHOT_MARKER, USER_CACHE_PREFIX } from "./snapshot";

/*
 * Browser side of the offline attendance queue (roadmap N20): IndexedDB
 * record per (user, sheet), the sync agent, Background Sync registration and
 * the per-user page cache (coach home + today's / tomorrow's sheets).
 * Browser only; every function degrades to a no-op without the APIs.
 */

// ---------------------------------------------------------------------------
// Records
// ---------------------------------------------------------------------------
/** Sheets open in this tab own their record: the agent leaves them alone. */
const openSheets = new Set<string>();

export function registerOpenSheet(eventId: string): () => void {
  openSheets.add(eventId);
  return () => { openSheets.delete(eventId); };
}

export function notifyQueueChanged(): void {
  if (typeof window !== "undefined") window.dispatchEvent(new Event(OFFLINE_QUEUE_EVENT));
}

export async function readRecord(userId: string, eventId: string): Promise<OfflineRecord | null> {
  try {
    const r = (await idbRun("get", offlineRecordId(userId, eventId))) as OfflineRecord | undefined;
    return r && r.userId === userId ? r : null;
  } catch {
    return null;
  }
}

export async function readRecords(userId: string): Promise<OfflineRecord[]> {
  try {
    return ((await idbRun("all")) as OfflineRecord[]).filter((r) => r && r.userId === userId);
  } catch {
    return [];
  }
}

let writeChain: Promise<unknown> = Promise.resolve();

/** Serialised writes (a later state never lands before an earlier one). */
export function writeRecord(rec: OfflineRecord | { delete: string }): Promise<void> {
  const next = writeChain.then(async () => {
    try {
      if ("delete" in rec) await idbRun("delete", rec.delete);
      else await idbRun("put", rec);
    } catch { /* storage unavailable: the in-memory state still holds the marks */ }
  });
  writeChain = next;
  return next.then(() => notifyQueueChanged());
}

/** The queue record of an open sheet's state (ids, statuses, keys, times only). */
export function recordFromState(userId: string, eventId: string, s: SheetState, prev: OfflineRecord | null, now = Date.now()): OfflineRecord {
  const unsaved = hasUnsaved(s);
  return {
    id: offlineRecordId(userId, eventId), v: 2, userId, eventId, version: s.version,
    pending: s.pending, acks: s.acks, inflight: s.inflight, conflicts: s.conflicts,
    rejected: null,
    syncedAt: unsaved ? prev?.syncedAt ?? null : prev && (Object.keys(prev.pending).length || prev.inflight) ? now : prev?.syncedAt ?? null,
    savedAt: now,
  };
}

// ---------------------------------------------------------------------------
// Sync agent
// ---------------------------------------------------------------------------
type SendResult = SyncOutcome | { kind: "auth" } | { kind: "skip" };

/** One batch to the server. "auth": signed out (keep everything, stop). "skip": another user's record. */
export async function sendBatch(userId: string, eventId: string, batch: SaveBatch): Promise<SendResult> {
  const body: OfflineSyncBody = { userId, eventId, batch };
  let res: Response;
  try {
    res = await fetch(OFFLINE_SYNC_URL, {
      method: "POST", credentials: "same-origin", cache: "no-store",
      headers: { "content-type": "application/json" }, body: JSON.stringify(body),
    });
  } catch {
    return { kind: "network" };
  }
  if (res.status === 401 || res.redirected) return { kind: "auth" };
  if (res.status === 409) return { kind: "skip" };
  if (!(res.headers.get("content-type") ?? "").includes("application/json")) return { kind: "network" };
  const data = (await res.json().catch(() => null)) as { ok: boolean; data?: unknown; code?: string | null } | null;
  if (!data) return { kind: "network" };
  if (data.ok && data.data) return { kind: "ok", result: data.data as Extract<SyncOutcome, { kind: "ok" }>["result"] };
  if (!data.ok && data.code) return { kind: "refused", code: data.code };
  return { kind: "network" };
}

export type SyncRun = { state: "done" | "offline" | "auth"; sent: number };

let running: Promise<SyncRun> | null = null;

/** Drain every queue record of this user except sheets open in this tab. */
export function syncQueue(userId: string): Promise<SyncRun> {
  if (running) return running;
  running = (async (): Promise<SyncRun> => {
    let sent = 0;
    try {
      const now = Date.now();
      for (const rec0 of await readRecords(userId)) {
        if (queueIsStale(rec0, now)) { await writeRecord({ delete: rec0.id }); continue; }
        let rec = rec0;
        for (let i = 0; i < 10; i++) {
          if (openSheets.has(rec.eventId)) break;
          const taken = queueTakeBatch(rec, newMarkKey);
          if (!taken.batch) break;
          if (taken.rec !== rec) await writeRecord(taken.rec);
          const out = await sendBatch(userId, rec.eventId, taken.batch);
          if (out.kind === "auth") return { state: "auth", sent };
          if (out.kind === "skip") break;
          if (out.kind === "network") return { state: "offline", sent };
          sent += taken.batch.marks.length;
          const fresh = (await readRecord(userId, rec.eventId)) ?? taken.rec;
          rec = queueApplyOutcome(fresh, taken.batch, out, Date.now());
          await writeRecord(rec);
          if (out.kind !== "ok") break;
        }
      }
      return { state: "done", sent };
    } finally {
      running = null;
    }
  })();
  return running;
}

/** Ask the browser to wake the service worker when back online (Background Sync, where supported). */
export function requestBackgroundSync(): void {
  if (typeof navigator === "undefined" || !("serviceWorker" in navigator)) return;
  navigator.serviceWorker.ready
    .then((reg) => (reg as ServiceWorkerRegistration & { sync?: { register(tag: string): Promise<void> } }).sync?.register(OFFLINE_SYNC_TAG))
    .catch(() => undefined);
}

// ---------------------------------------------------------------------------
// Page cache (per user)
// ---------------------------------------------------------------------------
export function userCacheName(userId: string): string {
  return USER_CACHE_PREFIX + userId.replace(/[^a-zA-Z0-9-]/g, "");
}

/** Delete every per-user page cache (logout, another user signed in). */
export async function clearOfflinePages(keepUserId?: string): Promise<void> {
  if (typeof caches === "undefined") return;
  const keep = keepUserId ? userCacheName(keepUserId) : null;
  try {
    const keys = await caches.keys();
    await Promise.all(keys.filter((k) => k.startsWith(USER_CACHE_PREFIX) && k !== keep).map((k) => caches.delete(k)));
  } catch { /* ignore */ }
}

/** Build assets named in the HTML and in the inline RSC payload (lazy client chunks). */
const ASSET_RE = /(?:\/_next\/)?static\/(?:chunks|css|media)\/[^"'\\\s?#)]+/g;
const PRECACHE_EVERY_MS = 10 * 60 * 1000;
const precacheKey = (userId: string) => `club-offline-precache:${userId}`;

/** Fetch one page in snapshot mode and store it; true when stored. */
async function storeSnapshot(cache: Cache, path: string, assets: Set<string>): Promise<boolean> {
  const res = await fetch(path, { credentials: "same-origin", cache: "no-store", headers: { [OFFLINE_SNAPSHOT_HEADER]: "1" } });
  if (!res.ok || res.redirected || new URL(res.url).pathname !== path) return false;
  const html = await res.text();
  if (!html.includes(OFFLINE_SNAPSHOT_MARKER)) { await cache.delete(path); return false; }
  for (const m of html.matchAll(ASSET_RE)) assets.add("/_next/" + m[0].replace(/^\/_next\//, ""));
  await cache.put(new Request(path), new Response(html, {
    headers: { "content-type": "text/html; charset=utf-8", "x-club-cached-at": String(Date.now()) },
  }));
  return true;
}

/**
 * Store offline copies of the coach home and the given sheets for this user.
 * Each page is rendered by the server in "snapshot" mode (no notifications,
 * no medical / absence free text, no side effects) and only kept when it
 * carries the snapshot marker. Its JS / CSS chunks are fetched once so the
 * worker's static cache holds them for an offline start.
 */
export async function precacheOfflinePages(userId: string, paths: string[]): Promise<number> {
  if (typeof window === "undefined" || typeof caches === "undefined" || !navigator.onLine) return 0;
  if (!("serviceWorker" in navigator) || !navigator.serviceWorker.controller) return 0;
  // Once per 10 minutes for the same list (each copy is a server render).
  const stamp = JSON.stringify(paths);
  try {
    const last = JSON.parse(window.localStorage.getItem(precacheKey(userId)) ?? "null") as { at: number; paths: string } | null;
    if (last && last.paths === stamp && Date.now() - last.at < PRECACHE_EVERY_MS) return 0;
    window.localStorage.setItem(precacheKey(userId), JSON.stringify({ at: Date.now(), paths: stamp }));
  } catch { /* storage unavailable: precache anyway */ }
  await clearOfflinePages(userId);
  const cache = await caches.open(userCacheName(userId));
  const wanted = new Set(paths);
  // Sheets of earlier days are dropped.
  for (const req of await cache.keys()) {
    if (!wanted.has(new URL(req.url).pathname)) await cache.delete(req);
  }
  const assets = new Set<string>();
  let stored = 0;
  for (const path of paths) {
    try {
      if (await storeSnapshot(cache, path, assets)) stored++;
    } catch { /* offline again / one page failed: keep the previous copy */ }
  }
  // Through the worker's cache-first static strategy (already cached ones are free).
  await Promise.all(Array.from(assets).map((a) => fetch(a).catch(() => undefined)));
  return stored;
}

/**
 * After marks were saved online: refresh the stored copy of that sheet (only
 * when the home chose to keep one), so an offline reopen shows them.
 */
export async function refreshOfflinePage(userId: string, path: string): Promise<void> {
  if (typeof caches === "undefined" || typeof navigator === "undefined" || !navigator.onLine) return;
  try {
    const cache = await caches.open(userCacheName(userId));
    if (!(await cache.match(path))) return;
    await storeSnapshot(cache, path, new Set());
  } catch { /* keep the previous copy */ }
}
