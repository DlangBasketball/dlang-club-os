"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Button, Card, CardBody, CardHeader, CardTitle } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { setParentSignupsPaused } from "@/lib/actions/team-requests";

/** Admin switch: pause new parent sign-ups (staff can still enrol and place children). */
export function SignupPauseSetting({ paused }: { paused: boolean }) {
  const t = useT();
  const router = useRouter();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  async function toggle() {
    setBusy(true); setMsg(null);
    const res = await setParentSignupsPaused(!paused);
    setBusy(false);
    setMsg(res.ok ? { ok: true, text: res.message ?? "" } : { ok: false, text: res.error });
    if (res.ok) router.refresh();
  }
  return (
    <Card className={paused ? "max-w-2xl border-warning/50" : "max-w-2xl"}>
      <CardHeader><CardTitle>{t("teamRequests.pause.title")}</CardTitle></CardHeader>
      <CardBody className="space-y-3">
        <p className="text-sm text-text">{t(paused ? "teamRequests.pause.stateOn" : "teamRequests.pause.stateOff")}</p>
        <p className="text-xs text-text-muted">{t("teamRequests.pause.hint")}</p>
        <div className="flex flex-wrap items-center gap-3">
          <Button variant={paused ? "primary" : "danger"} onClick={() => void toggle()} loading={busy} disabled={busy}>
            {t(paused ? "teamRequests.pause.resume" : "teamRequests.pause.pause")}
          </Button>
          {msg && <span role={msg.ok ? "status" : "alert"} className={msg.ok ? "text-sm text-success" : "text-sm text-danger"}>{msg.text}</span>}
        </div>
      </CardBody>
    </Card>
  );
}
