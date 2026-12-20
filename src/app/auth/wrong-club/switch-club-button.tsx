"use client";

import * as React from "react";
import { Button } from "@/components/ui";
import { switchOrg } from "@/lib/actions/org-switch";

/** Switch the session to this host's club (server checks the membership). */
export function SwitchClubButton({ orgId, label }: { orgId: string; label: string }) {
  const [busy, setBusy] = React.useState(false);
  const [error, setError] = React.useState<string | null>(null);
  return (
    <div className="space-y-2">
      <Button loading={busy} disabled={busy} onClick={async () => {
        setBusy(true); setError(null);
        const res = await switchOrg({ orgId });
        if (!res.ok) { setBusy(false); setError(res.error); return; }
        window.location.assign(res.data?.href ?? "/");
      }}>{label}</Button>
      {error && <p role="alert" className="text-sm text-danger">{error}</p>}
    </div>
  );
}
