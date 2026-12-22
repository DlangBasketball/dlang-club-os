"use client";

import * as React from "react";
import { CheckCircle2, CloudUpload, AlertTriangle, Ban } from "lucide-react";
import { Badge } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { readRecord } from "@/lib/attendance/offline/client";
import { OFFLINE_QUEUE_EVENT, queueSummary, type QueueSummary } from "@/lib/attendance/offline/queue";

/** "Synced" stays visible this long after the last mark was confirmed. */
const SYNCED_FOR_MS = 15 * 60 * 1000;

/** Presentational chip: waiting / needs review / rejected / synced (nothing when there is nothing to say). */
export function SyncChipView({ summary, now = Date.now() }: { summary: QueueSummary; now?: number }) {
  const t = useT();
  if (summary.waiting > 0) {
    return <Badge tone="warning" data-testid="sync-chip"><CloudUpload className="h-3.5 w-3.5" aria-hidden />{t("coachOffline.waiting", { count: summary.waiting })}</Badge>;
  }
  if (summary.review > 0) {
    return <Badge tone="warning" data-testid="sync-chip"><AlertTriangle className="h-3.5 w-3.5" aria-hidden />{t("coachOffline.review", { count: summary.review })}</Badge>;
  }
  if (summary.rejected && now - summary.rejected.at < 7 * 86400000) {
    return <Badge tone="danger" data-testid="sync-chip"><Ban className="h-3.5 w-3.5" aria-hidden />{t("coachOffline.rejectedChip", { count: summary.rejected.count })}</Badge>;
  }
  if (summary.syncedAt && now - summary.syncedAt < SYNCED_FOR_MS) {
    return <Badge tone="success" data-testid="sync-chip"><CheckCircle2 className="h-3.5 w-3.5" aria-hidden />{t("coachOffline.synced")}</Badge>;
  }
  return null;
}

/** Queue state of one sheet on this device, kept up to date. */
export function SyncChip({ userId, eventId }: { userId: string; eventId: string }) {
  const [summary, setSummary] = React.useState<QueueSummary | null>(null);
  React.useEffect(() => {
    let live = true;
    const load = () => { void readRecord(userId, eventId).then((r) => { if (live) setSummary(queueSummary(r)); }); };
    load();
    window.addEventListener(OFFLINE_QUEUE_EVENT, load);
    return () => { live = false; window.removeEventListener(OFFLINE_QUEUE_EVENT, load); };
  }, [userId, eventId]);
  if (!summary) return null;
  return <span role="status" aria-live="polite"><SyncChipView summary={summary} /></span>;
}
