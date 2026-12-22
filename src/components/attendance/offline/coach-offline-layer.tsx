"use client";

import * as React from "react";
import { Ban, CloudOff, Loader2, CheckCircle2 } from "lucide-react";
import { useFormat, useT } from "@/lib/i18n/client";
import { clearOfflinePages, notifyQueueChanged, readRecords, requestBackgroundSync, syncQueue } from "@/lib/attendance/offline/client";
import { OFFLINE_QUEUE_EVENT, queueSummary } from "@/lib/attendance/offline/queue";
import { OFFLINE_SNAPSHOT_MARKER } from "@/lib/attendance/offline/snapshot";

const BACKOFF_MS = [2000, 4000, 8000, 16000, 30000, 60000];
const REJECTED_FOR_MS = 30 * 60 * 1000;

/**
 * Coach app offline layer (roadmap N20): the "Offline, changes will sync"
 * banner and the sync agent that drains this user's attendance queue on
 * load, when the device is back online, when the app comes back to the
 * foreground and on a retry with backoff (Background Sync where supported).
 */
export function CoachOfflineLayer({ userId }: { userId: string }) {
  const t = useT();
  const f = useFormat();
  const [online, setOnline] = React.useState(true);
  const [waiting, setWaiting] = React.useState(0);
  /** Marks dropped by the server in the last minutes (access removed): shown until they age out. */
  const [rejected, setRejected] = React.useState(0);
  const [phase, setPhase] = React.useState<"idle" | "syncing" | "synced">("idle");
  const [snapshotAt, setSnapshotAt] = React.useState<string | null>(null);
  const attempt = React.useRef(0);
  const timer = React.useRef<number | null>(null);

  const recount = React.useCallback(async () => {
    const recs = await readRecords(userId);
    const n = recs.reduce((sum, r) => sum + queueSummary(r).waiting, 0);
    setWaiting(n);
    const since = Date.now() - REJECTED_FOR_MS;
    setRejected(recs.reduce((sum, r) => sum + (r.rejected && r.rejected.dropped && r.rejected.at > since ? r.rejected.count : 0), 0));
    return n;
  }, [userId]);

  const run = React.useCallback(async () => {
    if (timer.current) { window.clearTimeout(timer.current); timer.current = null; }
    if (!navigator.onLine) { requestBackgroundSync(); return; }
    const before = await recount();
    if (before > 0) setPhase("syncing");
    const r = await syncQueue(userId);
    const after = await recount();
    if (r.state === "done" && after === 0) {
      attempt.current = 0;
      if (before > 0) setPhase("synced");
      else setPhase("idle");
      return;
    }
    setPhase("idle");
    if (r.state === "auth") return; // signed out: everything stays on the device
    requestBackgroundSync();
    if (after > 0) {
      const wait = BACKOFF_MS[Math.min(attempt.current, BACKOFF_MS.length - 1)];
      attempt.current++;
      timer.current = window.setTimeout(() => { void run(); }, wait);
    }
  }, [recount, userId]);

  React.useEffect(() => {
    setOnline(navigator.onLine);
    const el = document.querySelector(`[${OFFLINE_SNAPSHOT_MARKER}]`);
    setSnapshotAt(el?.getAttribute("data-snapshot-at") ?? null);
    void clearOfflinePages(userId); // copies of another user on this device
    // After the page's own effects: an open sheet registers itself first and keeps its record.
    const first = window.setTimeout(() => { void run(); }, 400);
    // A device copy means the network failed or hung: offline until the browser says it is back.
    const onOnline = () => { setOnline(true); setSnapshotAt(null); attempt.current = 0; void run(); };
    const onOffline = () => { setOnline(false); setPhase("idle"); };
    const onVisible = () => { if (document.visibilityState === "visible") void run(); };
    const onQueue = () => { void recount(); };
    const onWorker = (e: MessageEvent) => { if (e.data && e.data.type === OFFLINE_QUEUE_EVENT) notifyQueueChanged(); };
    window.addEventListener("online", onOnline);
    window.addEventListener("offline", onOffline);
    document.addEventListener("visibilitychange", onVisible);
    window.addEventListener(OFFLINE_QUEUE_EVENT, onQueue);
    navigator.serviceWorker?.addEventListener("message", onWorker);
    return () => {
      window.removeEventListener("online", onOnline);
      window.removeEventListener("offline", onOffline);
      document.removeEventListener("visibilitychange", onVisible);
      window.removeEventListener(OFFLINE_QUEUE_EVENT, onQueue);
      navigator.serviceWorker?.removeEventListener("message", onWorker);
      window.clearTimeout(first);
      if (timer.current) window.clearTimeout(timer.current);
    };
  }, [run, recount, userId]);

  React.useEffect(() => {
    if (phase !== "synced") return;
    const h = window.setTimeout(() => setPhase("idle"), 4000);
    return () => window.clearTimeout(h);
  }, [phase]);

  let body: React.ReactNode = null;
  if (!online || snapshotAt) {
    body = (
      <div className="flex items-start gap-3 rounded-[var(--radius-card)] border border-warning/40 bg-warning-soft px-4 py-3 text-sm text-text" data-testid="offline-banner">
        <CloudOff className="mt-0.5 h-5 w-5 shrink-0 text-warning" aria-hidden />
        <div className="min-w-0">
          <p className="font-bold">{t("coachOffline.banner")}</p>
          <p className="text-text-secondary">
            {waiting > 0 ? t("coachOffline.waiting", { count: waiting }) : t("coachOffline.bannerHint")}
            {snapshotAt && <> · {t("coachOffline.copyFrom", { time: f.dateTime(snapshotAt, "short") })}</>}
          </p>
        </div>
      </div>
    );
  } else if (phase === "syncing") {
    body = (
      <div className="flex items-center gap-2 rounded-[var(--radius-card)] border border-border bg-surface px-4 py-2.5 text-sm text-text-secondary">
        <Loader2 className="h-4 w-4 animate-spin" aria-hidden /> {t("coachOffline.syncing", { count: waiting })}
      </div>
    );
  } else if (phase === "synced") {
    body = (
      <div className="flex items-center gap-2 rounded-[var(--radius-card)] border border-success/30 bg-success-soft px-4 py-2.5 text-sm text-text" data-testid="synced-banner">
        <CheckCircle2 className="h-4 w-4 text-success" aria-hidden /> {t("coachOffline.allSynced")}
      </div>
    );
  }
  return (
    <div role="status" aria-live="polite" className={body || rejected ? "mb-4 space-y-2" : undefined}>
      {body}
      {rejected > 0 && (
        <div className="flex items-start gap-2 rounded-[var(--radius-card)] border border-danger/30 bg-danger-soft px-4 py-2.5 text-sm text-text" data-testid="rejected-banner">
          <Ban className="mt-0.5 h-4 w-4 shrink-0 text-danger" aria-hidden />
          <span><span className="font-bold">{t("coachOffline.rejectedChip", { count: rejected })}</span> · {t("coachOffline.rejectedHint")}</span>
        </div>
      )}
    </div>
  );
}
