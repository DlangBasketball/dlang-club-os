import { idbRun, queueApplyOutcome, queueTakeBatch, OFFLINE_SYNC_TAG, OFFLINE_SYNC_URL } from "@/lib/attendance/offline/queue";
import { isOfflinePagePath, SNAPSHOT_MAX_AGE_MS, USER_CACHE_PREFIX } from "@/lib/attendance/offline/snapshot";

/**
 * Service worker for the installable club app. Deliberately tiny and
 * framework-free; served by src/app/sw.js/route.ts at /sw.js (scope "/").
 *
 * Caching policy (privacy first: most athletes are minors):
 *   - "static":   same-origin, hashed build assets (/_next/static/*) and the
 *                 generated app icons -> cache-first.
 *   - "navigate": page navigations -> network-first; when the network fails
 *                 the translated offline page is shown. The worker NEVER
 *                 writes navigation responses to a cache (pages can hold
 *                 personal data). Exception (N20, offline attendance): the
 *                 coach app itself stores reduced "snapshot" copies of the
 *                 coach home and today's / tomorrow's sheets in a per-user
 *                 cache (src/lib/attendance/offline/*); when the network
 *                 fails (or hangs) the worker serves those copies for those
 *                 paths only, up to 36 h old. The cache is dropped at logout
 *                 (POST /auth/signout), on another user's sign-in and on
 *                 every new deployment.
 *   - "bypass":   everything else, untouched by the worker: API routes, auth,
 *                 server-component/data payloads, image proxy (may carry
 *                 signed athlete photos), PDF downloads, cross-origin,
 *                 non-GET, anything with an Authorization header.
 */

export type SwRequestInfo = {
  url: string;
  /** The service worker's own origin (self.location.origin). */
  origin: string;
  method: string;
  /** Request.mode: "navigate" for page loads. */
  mode: string;
  hasAuthorization?: boolean;
  /** Next.js server-component payload request (RSC header). */
  isRsc?: boolean;
};
export type SwStrategy = "static" | "navigate" | "bypass";

/**
 * The request matcher. It is serialised verbatim into /sw.js (see
 * buildServiceWorkerScript), so it must stay SELF-CONTAINED: no imports, no
 * references to module-level constants, plain ES2017.
 */
export function swRequestPolicy(req: SwRequestInfo): SwStrategy {
  const NEVER_PREFIXES = ["/api", "/auth", "/_next/data", "/_next/image", "/sw.js", "/manifest.webmanifest", "/offline"];
  const STATIC_PREFIXES = ["/_next/static/", "/pwa/icon/"];

  if (String(req.method || "GET").toUpperCase() !== "GET") return "bypass";
  if (req.hasAuthorization || req.isRsc) return "bypass";
  let u: URL;
  try {
    u = new URL(req.url, req.origin);
  } catch {
    return "bypass";
  }
  if (u.origin !== req.origin) return "bypass";
  if (u.searchParams.has("_rsc")) return "bypass";
  const path = u.pathname;
  for (let i = 0; i < NEVER_PREFIXES.length; i++) {
    const p = NEVER_PREFIXES[i] as string;
    if (path === p || path.startsWith(p + "/")) return "bypass";
  }
  // File downloads (e.g. invoice PDFs) go straight to the network.
  if (/\/pdf$|\.pdf$/i.test(path)) return "bypass";
  if (req.mode === "navigate") return "navigate";
  for (let i = 0; i < STATIC_PREFIXES.length; i++) {
    if (path.startsWith(STATIC_PREFIXES[i] as string)) return "static";
  }
  return "bypass";
}

export const OFFLINE_PATH = "/offline";
export const SW_CACHE_PREFIX = "club-app-";
export const SW_MAX_STATIC_ENTRIES = 200;

/** Cache version: changes per deployment so old static caches are dropped. */
export function swVersion(env: Record<string, string | undefined> = process.env): string {
  const raw = env.VERCEL_DEPLOYMENT_ID || env.VERCEL_GIT_COMMIT_SHA || env.NEXT_PUBLIC_APP_VERSION || "v1";
  return raw.replace(/[^A-Za-z0-9_.-]/g, "").slice(0, 40) || "v1";
}

/** The full /sw.js source. */
export function buildServiceWorkerScript(version: string): string {
  const v = JSON.stringify(version.replace(/[^A-Za-z0-9_.-]/g, "") || "v1");
  return `/* Club app service worker. Generated; see src/lib/pwa/service-worker.ts. */
"use strict";
const VERSION = ${v};
const PREFIX = ${JSON.stringify(SW_CACHE_PREFIX)};
const STATIC_CACHE = PREFIX + "static-" + VERSION;
const OFFLINE_CACHE = PREFIX + "offline-" + VERSION;
const OFFLINE_URL = ${JSON.stringify(OFFLINE_PATH)};
const MAX_STATIC = ${SW_MAX_STATIC_ENTRIES};
const USER_PREFIX = ${JSON.stringify(USER_CACHE_PREFIX)};
const SNAPSHOT_MAX_AGE = ${SNAPSHOT_MAX_AGE_MS};
const SNAPSHOT_WAIT_MS = 6000;
const SYNC_TAG = ${JSON.stringify(OFFLINE_SYNC_TAG)};
const SYNC_URL = ${JSON.stringify(OFFLINE_SYNC_URL)};
const policy = (${swRequestPolicy.toString()});
const isOfflinePagePath = (${isOfflinePagePath.toString()});
const idbRun = (${idbRun.toString()});
const takeBatch = (${queueTakeBatch.toString()});
const applyOutcome = (${queueApplyOutcome.toString()});

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches
      .open(OFFLINE_CACHE)
      // Signed out on purpose: the cached offline page holds no personal data.
      .then((cache) => cache.add(new Request(OFFLINE_URL, { credentials: "omit", cache: "reload" })))
      .catch(() => undefined)
      .then(() => self.skipWaiting()),
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k.startsWith(PREFIX) && k !== STATIC_CACHE && k !== OFFLINE_CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

async function trim(cache) {
  const keys = await cache.keys();
  for (let i = 0; i < keys.length - MAX_STATIC; i++) await cache.delete(keys[i]);
}

async function cacheFirst(request) {
  const cache = await caches.open(STATIC_CACHE);
  const hit = await cache.match(request);
  if (hit) return hit;
  const response = await fetch(request);
  const cc = response.headers.get("cache-control") || "";
  if (response.ok && response.type === "basic" && !/no-store|private/i.test(cc)) {
    cache.put(request, response.clone()).then(() => trim(cache)).catch(() => undefined);
  }
  return response;
}

// The coach app's own offline copy of this path (per-user cache, fresh enough), or undefined.
async function offlineCopy(request) {
  let path;
  try { path = new URL(request.url).pathname; } catch (e) { return undefined; }
  if (!isOfflinePagePath(path)) return undefined;
  const keys = (await caches.keys()).filter((k) => k.indexOf(USER_PREFIX) === 0);
  for (const k of keys) {
    const cache = await caches.open(k);
    const hit = await cache.match(path, { ignoreSearch: true, ignoreVary: true });
    if (!hit) continue;
    const at = Number(hit.headers.get("x-club-cached-at") || 0);
    if (Date.now() - at < SNAPSHOT_MAX_AGE) return hit;
  }
  return undefined;
}

async function deleteUserCaches() {
  const keys = await caches.keys();
  await Promise.all(keys.filter((k) => k.indexOf(USER_PREFIX) === 0).map((k) => caches.delete(k)));
}

async function networkFirstNavigation(request) {
  // Never written to a cache here: pages can contain personal data.
  const network = fetch(request);
  network.catch(() => undefined); // a late failure after the copy was served is not an error
  const copy = await offlineCopy(request).catch(() => undefined);
  try {
    if (!copy) return await network;
    // A hanging network (gym basement) falls back to the offline copy.
    return await Promise.race([
      network,
      new Promise((resolve) => setTimeout(() => resolve(copy), SNAPSHOT_WAIT_MS)),
    ]);
  } catch (err) {
    if (copy) return copy;
    const cache = await caches.open(OFFLINE_CACHE);
    const offline = await cache.match(OFFLINE_URL);
    if (offline) return offline;
    throw err;
  }
}

self.addEventListener("fetch", (event) => {
  const request = event.request;
  // Logout drops the per-user offline pages (the request itself goes on untouched).
  if (request.method === "POST" && new URL(request.url).pathname === "/auth/signout") {
    event.waitUntil(deleteUserCaches().catch(() => undefined));
    return;
  }
  const strategy = policy({
    url: request.url,
    origin: self.location.origin,
    method: request.method,
    mode: request.mode,
    hasAuthorization: request.headers.has("authorization"),
    isRsc: request.headers.has("rsc"),
  });
  if (strategy === "navigate") event.respondWith(networkFirstNavigation(request));
  else if (strategy === "static") event.respondWith(cacheFirst(request));
  // "bypass": no respondWith -> the browser handles the request normally.
});

// Offline attendance queue (Background Sync): send every queued batch with
// the session cookie. The server refuses a record of another user (409, kept)
// and re-checks tenant and access on every mark. A network failure rejects,
// so the browser retries later.
async function syncAttendanceQueue() {
  let records = [];
  try { records = await idbRun("all"); } catch (e) { return; }
  for (const rec0 of records) {
    let rec = rec0;
    for (let i = 0; i < 10; i++) {
      const taken = takeBatch(rec, () => self.crypto.randomUUID());
      if (!taken.batch) break;
      if (taken.rec !== rec) await idbRun("put", taken.rec);
      const res = await fetch(SYNC_URL, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ userId: rec.userId, eventId: rec.eventId, batch: taken.batch }),
      });
      if (res.status === 401 || res.redirected) return;
      if (res.status === 409) break;
      const body = await res.json().catch(() => null);
      const outcome = body && body.ok && body.data ? { kind: "ok", result: body.data }
        : body && !body.ok && body.code ? { kind: "refused", code: body.code } : { kind: "network" };
      if (outcome.kind === "network") throw new Error("retry later");
      const fresh = (await idbRun("get", rec.id)) || taken.rec;
      rec = applyOutcome(fresh, taken.batch, outcome, Date.now());
      await idbRun("put", rec);
      if (outcome.kind !== "ok") break;
    }
  }
  const list = await self.clients.matchAll({ type: "window" });
  for (const c of list) c.postMessage({ type: "club-offline-queue" });
}

self.addEventListener("sync", (event) => {
  if (event.tag === SYNC_TAG) event.waitUntil(syncAttendanceQueue());
});

// Web Push: payloads are { title, body, url, tag, urgent } (already translated,
// no personal details beyond what the in-app notification shows).
self.addEventListener("push", (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (e) { data = {}; }
  const title = typeof data.title === "string" && data.title ? data.title : self.registration.scope;
  const url = typeof data.url === "string" && data.url.charAt(0) === "/" && data.url.charAt(1) !== "/" ? data.url : "/";
  event.waitUntil(
    self.registration.showNotification(title, {
      body: typeof data.body === "string" ? data.body : "",
      tag: typeof data.tag === "string" ? data.tag : undefined,
      renotify: Boolean(data.tag),
      requireInteraction: Boolean(data.urgent),
      icon: "/pwa/icon/192",
      badge: "/pwa/icon/192",
      data: { url: url },
    }),
  );
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  const target = new URL((event.notification.data && event.notification.data.url) || "/", self.location.origin).href;
  event.waitUntil(
    self.clients.matchAll({ type: "window", includeUncontrolled: true }).then((list) => {
      for (const c of list) {
        if (c.url.indexOf(self.location.origin) === 0 && "focus" in c) {
          c.navigate(target).catch(() => undefined);
          return c.focus();
        }
      }
      return self.clients.openWindow(target);
    }),
  );
});
`;
}
