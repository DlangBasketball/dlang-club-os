"use client";

import * as React from "react";
import { precacheOfflinePages } from "@/lib/attendance/offline/client";

/**
 * Coach home (online): keeps offline copies of the home and of today's and
 * tomorrow's attendance sheets for this user (see offline/snapshot.ts). Runs
 * when the browser is idle and only under the service worker (production).
 */
export function OfflinePrecache({ userId, paths }: { userId: string; paths: string[] }) {
  const key = paths.join("|");
  React.useEffect(() => {
    if (typeof navigator === "undefined" || !("serviceWorker" in navigator)) return;
    let cancelled = false;
    const list = key ? key.split("|") : [];
    const go = () => {
      if (cancelled) return;
      const idle = (window as Window & { requestIdleCallback?: (cb: () => void, o?: { timeout: number }) => number }).requestIdleCallback;
      const start = () => { if (!cancelled) void precacheOfflinePages(userId, list); };
      if (idle) idle(start, { timeout: 3000 }); else window.setTimeout(start, 1500);
    };
    if (navigator.serviceWorker.controller) go();
    else navigator.serviceWorker.addEventListener("controllerchange", go, { once: true });
    return () => { cancelled = true; navigator.serviceWorker.removeEventListener("controllerchange", go); };
  }, [userId, key]);
  return null;
}
