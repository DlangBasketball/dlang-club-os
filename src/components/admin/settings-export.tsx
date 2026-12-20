"use client";
import * as React from "react";
import { Download } from "lucide-react";
import { Card, CardHeader, CardTitle, CardBody, Button } from "@/components/ui";
import { exportClubData } from "@/lib/actions/settings";
import { useT } from "@/lib/i18n/client";

export function ExportTool() {
  const t = useT();
  const [busy, setBusy] = React.useState(false);
  const [err, setErr] = React.useState<string | null>(null);
  async function go() {
    setBusy(true); setErr(null);
    const res = await exportClubData();
    setBusy(false);
    if (!res.ok) { setErr(res.error); return; }
    const blob = new Blob([res.json], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url; a.download = `dlang-export-${new Date().toISOString().slice(0, 10)}.json`;
    a.click(); URL.revokeObjectURL(url);
  }
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsExport.title")}</CardTitle></CardHeader>
      <CardBody className="space-y-3">
        <p className="text-sm text-ink-3">{t("settingsExport.hint")}</p>
        <div className="flex items-center gap-3"><Button onClick={go} disabled={busy}><Download className="h-4 w-4" /> {busy ? t("settingsExport.preparing") : t("settingsExport.export")}</Button>{err && <span className="text-sm text-danger">{err}</span>}</div>
      </CardBody>
    </Card>
  );
}
